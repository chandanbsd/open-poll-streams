defmodule OpenPollStreams.PollsClosingTest do
  # async: false: closing a poll wakes the Tally, which counts in its own
  # process and so needs the test's shared sandbox connection.
  use OpenPollStreams.DataCase, async: false

  import OpenPollStreams.AccountsFixtures
  import OpenPollStreams.PollsFixtures

  alias OpenPollStreams.PollCache
  alias OpenPollStreams.Polls

  @now ~U[2030-01-01 12:00:00.000000Z]

  setup do
    %{admin: admin_fixture()}
  end

  test "close_poll sets closed_at once; a second call returns {:error, :already_closed}", %{
    admin: admin
  } do
    poll = poll_fixture(admin, %{}, @now)
    assert {:ok, closed} = Polls.close_poll(poll.id, @now)
    assert closed.closed_at == @now
    assert length(closed.options) == 2
    assert {:error, :already_closed} = Polls.close_poll(poll.id, DateTime.add(@now, 5, :second))
    assert Polls.get_poll(poll.id).closed_at == @now
  end

  test "list_pending_closes returns only open polls with a future close time", %{admin: admin} do
    later = DateTime.add(@now, 60, :second)
    pending = poll_fixture(admin, %{closes_at: later}, @now)
    _no_time = poll_fixture(admin, %{}, @now)
    closed = poll_fixture(admin, %{closes_at: later}, @now)
    {:ok, _} = Polls.close_poll(closed.id, @now)
    expired = poll_fixture(admin, %{closes_at: DateTime.add(@now, 10, :second)}, @now)

    assert Polls.list_pending_closes(@now) |> Enum.sort() ==
             Enum.sort([{pending.id, later}, {expired.id, expired.closes_at}])

    assert Polls.list_pending_closes(DateTime.add(@now, 10, :second)) == [{pending.id, later}]
  end

  test "status_topic/1 names the poll's status topic" do
    assert Polls.status_topic("abc") == "poll:abc:status"
  end

  test "close_poll broadcasts {:poll_closed, id} and {:poll_changed, id}", %{admin: admin} do
    poll = poll_fixture(admin)
    Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Polls.status_topic(poll.id))
    Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Polls.changes_topic())

    assert {:ok, _} = Polls.close_poll(poll.id, DateTime.utc_now())

    id = poll.id
    assert_receive {:poll_closed, ^id}
    assert_receive {:poll_changed, ^id}
  end

  test "close_poll broadcasts nothing when it fails", %{admin: admin} do
    poll = poll_fixture(admin)
    {:ok, _} = Polls.close_poll(poll.id, DateTime.utc_now())
    unknown = Ecto.UUID.generate()

    Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Polls.status_topic(poll.id))
    Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Polls.status_topic(unknown))
    Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Polls.changes_topic())

    assert {:error, :already_closed} = Polls.close_poll(poll.id, DateTime.utc_now())
    assert {:error, :not_found} = Polls.close_poll(unknown, DateTime.utc_now())
    assert {:error, :not_found} = Polls.close_poll("nope", DateTime.utc_now())

    refute_receive {:poll_closed, _}, 100
    refute_receive {:poll_changed, _}, 10
  end

  test "close_poll invalidates the cached poll", %{admin: admin} do
    poll = poll_fixture(admin)
    assert %{closed_at: nil} = PollCache.fetch(poll.id)

    assert {:ok, _} = Polls.close_poll(poll.id, DateTime.utc_now())

    assert %{closed_at: %DateTime{}} = PollCache.fetch(poll.id)
  end

  test "close_poll makes the Tally push the final totals", %{admin: admin} do
    poll = poll_fixture(admin)
    Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, OpenPollStreams.Tally.totals_topic(poll.id))

    assert {:ok, _} = Polls.close_poll(poll.id, DateTime.utc_now())

    id = poll.id
    assert_receive {:totals, ^id, %{total: 0}}, 1000
  end
end
