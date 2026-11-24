defmodule OpenPollStreams.TallyTest do
  # async: false: the Tally process runs the counts, so it has to share the
  # test's sandbox connection.
  use OpenPollStreams.DataCase, async: false

  import OpenPollStreams.AccountsFixtures
  import OpenPollStreams.PollsFixtures

  alias OpenPollStreams.Polls
  alias OpenPollStreams.Tally

  setup do
    admin = admin_fixture()
    poll = poll_fixture(admin)
    [a, b] = Enum.map(poll.options, & &1.id)
    %{admin: admin, poll: poll, a: a, b: b}
  end

  # Counts Repo queries that mention `poll_id` among their parameters, from any
  # process (the count runs in the Tally process, not in the test).
  defp count_queries_for(poll_id) do
    test_pid = self()
    handler_id = {__MODULE__, make_ref()}
    uuid = Ecto.UUID.dump!(poll_id)

    :telemetry.attach(
      handler_id,
      [:open_poll_streams, :repo, :query],
      fn _event, _measurements, metadata, _config ->
        if uuid in List.flatten(metadata.params), do: send(test_pid, {:query, poll_id})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)
  end

  # Makes the ticks slower for one test; the interval is read at each reschedule.
  defp slow_ticks(ms) do
    previous = Application.fetch_env!(:open_poll_streams, :tally_interval_ms)
    Application.put_env(:open_poll_streams, :tally_interval_ms, ms)

    on_exit(fn ->
      Application.put_env(:open_poll_streams, :tally_interval_ms, previous)
    end)
  end

  defp drain_queries(poll_id, acc \\ 0) do
    receive do
      {:query, ^poll_id} -> drain_queries(poll_id, acc + 1)
    after
      50 -> acc
    end
  end

  test "many answers in one tick give one broadcast with the final totals", %{
    poll: poll,
    a: a,
    b: b
  } do
    Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Tally.totals_topic(poll.id))
    poll_id = poll.id
    slow_ticks(500)

    # Settle on a tick, so the answers below all fall inside the next 500 ms.
    Tally.mark_changed(poll.id)
    assert_receive {:totals, ^poll_id, %{total: 0}}, 1000

    for i <- 1..50,
        do: {:ok, _} = Polls.record_answer(poll.id, if(rem(i, 5) == 0, do: b, else: a))

    assert_receive {:totals, ^poll_id, %{total: 50, counts: counts, counted_at: %DateTime{}}},
                   2000

    assert counts == %{a => 40, b => 10}
    # Nothing more until the next change.
    refute_receive {:totals, _, _}, 150
  end

  test "a poll with no new answers is not recounted or re-broadcast", %{poll: poll, a: a} do
    Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Tally.totals_topic(poll.id))
    count_queries_for(poll.id)
    poll_id = poll.id

    {:ok, _} = Polls.record_answer(poll.id, a)
    assert_receive {:totals, ^poll_id, %{total: 1}}, 1000
    # Forget the queries of the answer itself and of this first count.
    drain_queries(poll.id)

    # Several more ticks pass with no change: no query and no broadcast.
    refute_receive {:totals, _, _}, 200
    assert drain_queries(poll.id) == 0

    {:ok, _} = Polls.record_answer(poll.id, a)
    assert_receive {:totals, ^poll_id, %{total: 2}}, 1000
  end

  test "mark_changed/1 makes the next tick count the poll", %{poll: poll} do
    Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Tally.totals_topic(poll.id))
    poll_id = poll.id

    assert :ok = Tally.mark_changed(poll.id)
    assert_receive {:totals, ^poll_id, %{total: 0}}, 1000
  end

  test "current/1 on a cold cache counts once, then serves from the cache", %{
    poll: poll,
    a: a,
    b: b
  } do
    {:ok, _} = Polls.record_answer(poll.id, a)
    # Let the tick for that answer finish so only current/1 is measured below.
    Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Tally.totals_topic(poll.id))
    assert_receive {:totals, _, %{total: 1}}, 1000
    :ets.delete(Tally, poll.id)

    count_queries_for(poll.id)

    assert %{counts: counts, total: 1, counted_at: %DateTime{}} = first = Tally.current(poll.id)
    assert counts == %{a => 1, b => 0}
    assert drain_queries(poll.id) == 2

    assert Tally.current(poll.id) == first
    assert drain_queries(poll.id) == 0
  end

  test "simultaneous first viewers cause one count, not one each", %{poll: poll} do
    count_queries_for(poll.id)

    results =
      1..100
      |> Task.async_stream(fn _ -> Tally.current(poll.id) end, max_concurrency: 100)
      |> Enum.map(fn {:ok, result} -> result end)

    assert length(Enum.uniq(results)) == 1
    # One count is two queries (answers grouped, options listed).
    assert drain_queries(poll.id) == 2
  end

  test "current/1 for an unknown or malformed id returns empty totals and caches nothing" do
    unknown = Ecto.UUID.generate()

    for id <- [unknown, "not-a-uuid"] do
      assert %{counts: counts, total: 0, counted_at: %DateTime{}} = Tally.current(id)
      assert counts == %{}
    end

    assert :ets.lookup(Tally, unknown) == []
    assert :ets.lookup(Tally, "not-a-uuid") == []
  end

  test "totals are broadcast only to the totals topic of that poll", %{
    admin: admin,
    poll: poll,
    a: a
  } do
    other = poll_fixture(admin)
    Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Tally.totals_topic(other.id))
    Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Tally.totals_topic(poll.id))
    poll_id = poll.id
    other_id = other.id

    {:ok, _} = Polls.record_answer(poll.id, a)
    assert_receive {:totals, ^poll_id, %{total: 1}}, 1000
    refute_receive {:totals, ^other_id, _}, 150
  end

  test "totals_topic/1 names the poll's topic" do
    assert Tally.totals_topic("abc") == "poll:abc:totals"
  end
end
