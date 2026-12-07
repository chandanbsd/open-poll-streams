# Tests of saving and counting answers, refusals and concurrency.
defmodule OpenPollStreams.PollsAnswersTest do
  # async: false: the concurrency test shares one sandbox connection across tasks.
  use OpenPollStreams.DataCase, async: false

  import OpenPollStreams.AccountsFixtures
  import OpenPollStreams.PollsFixtures

  alias OpenPollStreams.Polls
  alias OpenPollStreams.Polls.Answer

  @now ~U[2030-01-01 12:00:00.000000Z]

  setup do
    admin = admin_fixture()
    poll = poll_fixture(admin, %{}, @now)
    [a, b] = Enum.map(poll.options, & &1.id)
    %{admin: admin, poll: poll, a: a, b: b}
  end

  test "records an answer and counts it per option, with zeros", %{poll: poll, a: a, b: b} do
    assert Polls.count_answers(poll.id) == %{a => 0, b => 0}

    assert {:ok, %Answer{poll_id: poll_id, option_id: ^a, inserted_at: %DateTime{}}} =
             Polls.record_answer(poll.id, a, @now)

    assert poll_id == poll.id
    assert {:ok, _} = Polls.record_answer(poll.id, Integer.to_string(a), @now)
    assert Polls.count_answers(poll.id) == %{a => 2, b => 0}
  end

  test "refuses an answer to a poll closed by hand, and one past its close time", %{
    admin: admin,
    poll: poll,
    a: a,
    b: b
  } do
    {:ok, _} = Polls.close_poll(poll.id, @now)
    assert {:error, :poll_closed} = Polls.record_answer(poll.id, a, @now)

    closes_at = DateTime.add(@now, 60, :second)
    timed = poll_fixture(admin, %{closes_at: closes_at}, @now)
    [t1, _] = Enum.map(timed.options, & &1.id)
    assert {:ok, _} = Polls.record_answer(timed.id, t1, DateTime.add(@now, 59, :second))
    assert {:error, :poll_closed} = Polls.record_answer(timed.id, t1, closes_at)

    assert {:error, :poll_closed} =
             Polls.record_answer(timed.id, t1, DateTime.add(closes_at, 1, :second))

    assert Polls.count_answers(poll.id) == %{a => 0, b => 0}
    assert Polls.count_answers(timed.id)[t1] == 1
  end

  test "refuses an option that belongs to another poll", %{admin: admin, poll: poll, a: a, b: b} do
    other = poll_fixture(admin, %{}, @now)
    [foreign | _] = Enum.map(other.options, & &1.id)

    assert {:error, :invalid_option} = Polls.record_answer(poll.id, foreign, @now)
    assert Polls.count_answers(poll.id) == %{a => 0, b => 0}
    assert Polls.count_answers(other.id)[foreign] == 0
  end

  test "refuses a garbage or missing option id and an unknown poll", %{poll: poll, a: a, b: b} do
    for bad <- [
          nil,
          "",
          "abc",
          "1.5",
          "-1",
          " 1",
          "1 ",
          "+1",
          "1e3",
          1.5,
          -1,
          :x,
          %{},
          [1],
          99_999_999_999_999_999_999,
          "99999999999999999999",
          2_147_483_648
        ] do
      assert {:error, :invalid_option} = Polls.record_answer(poll.id, bad, @now), inspect(bad)
    end

    assert {:error, :not_found} = Polls.record_answer(Ecto.UUID.generate(), a, @now)
    assert {:error, :not_found} = Polls.record_answer("nope", a, @now)
    assert {:error, :not_found} = Polls.record_answer(nil, a, @now)
    assert Polls.count_answers(poll.id) == %{a => 0, b => 0}
    assert Polls.count_answers("nope") == %{}
    assert Polls.count_answers(Ecto.UUID.generate()) == %{}
  end

  test "two identical submissions create two answers", %{poll: poll, a: a} do
    {:ok, one} = Polls.record_answer(poll.id, a, @now)
    {:ok, two} = Polls.record_answer(poll.id, a, @now)
    refute one.id == two.id
    assert Polls.count_answers(poll.id)[a] == 2
  end

  # Smoke test only: the shared sandbox runs the tasks on one connection, so
  # this proves no crash and no lost count, not isolation against a close.
  test "smoke: 50 concurrent answers are all saved and counted without crashing", %{
    poll: poll,
    a: a,
    b: b
  } do
    results =
      1..50
      |> Task.async_stream(
        fn i -> Polls.record_answer(poll.id, if(rem(i, 2) == 0, do: a, else: b), @now) end,
        max_concurrency: 50
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.all?(results, &match?({:ok, %Answer{}}, &1))
    assert Polls.count_answers(poll.id) == %{a => 25, b => 25}
  end

  test "refusals classify in order: unknown poll, closed poll, invalid option", %{
    poll: poll,
    a: a
  } do
    assert {:error, :not_found} = Polls.record_answer(Ecto.UUID.generate(), "garbage", @now)
    assert {:error, :invalid_option} = Polls.record_answer(poll.id, "garbage", @now)
    {:ok, _} = Polls.close_poll(poll.id, @now)
    assert {:error, :poll_closed} = Polls.record_answer(poll.id, "garbage", @now)
    assert {:error, :poll_closed} = Polls.record_answer(poll.id, nil, @now)
    assert {:error, :poll_closed} = Polls.record_answer(poll.id, a, @now)
  end

  test "broadcasts {:poll_changed, poll_id} on the changes topic, only on success", %{
    admin: admin,
    poll: poll,
    a: a
  } do
    assert Polls.changes_topic() == "poll_changes"

    other = poll_fixture(admin, %{}, @now)
    [foreign | _] = Enum.map(other.options, & &1.id)
    closed = poll_fixture(admin, %{}, @now)
    [closed_option | _] = Enum.map(closed.options, & &1.id)
    {:ok, _} = Polls.close_poll(closed.id, @now)

    # Subscribe after the setup: closing a poll also broadcasts on this topic.
    Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Polls.changes_topic())

    assert {:error, :poll_closed} = Polls.record_answer(closed.id, closed_option, @now)
    assert {:error, :invalid_option} = Polls.record_answer(poll.id, "x", @now)
    assert {:error, :invalid_option} = Polls.record_answer(poll.id, foreign, @now)
    assert {:error, :invalid_option} = Polls.record_answer(poll.id, 2_000_000_000, @now)
    refute_receive {:poll_changed, _}, 50

    assert {:ok, _} = Polls.record_answer(poll.id, a, @now)
    poll_id = poll.id
    assert_receive {:poll_changed, ^poll_id}
    refute_receive {:poll_changed, _}, 50
  end
end
