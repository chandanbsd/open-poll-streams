defmodule OpenPollStreams.CloseTimerTest do
  # async: false: the timer re-reads the poll in its own process, so it has to
  # share the test's sandbox connection.
  use OpenPollStreams.DataCase, async: false

  import OpenPollStreams.AccountsFixtures
  import OpenPollStreams.PollsFixtures

  alias OpenPollStreams.CloseTimer
  alias OpenPollStreams.Polls

  setup do
    %{admin: admin_fixture()}
  end

  defp subscribe(poll_id) do
    Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Polls.status_topic(poll_id))
    Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Polls.changes_topic())
  end

  # A poll that closes `ms` from now. It is created with an explicit earlier
  # `now` so that validation (closes_at must be in the future) passes.
  defp poll_closing_in(admin, ms) do
    closes_at = DateTime.add(DateTime.utc_now(), ms, :millisecond)
    poll_fixture(admin, %{closes_at: closes_at}, DateTime.add(closes_at, -1, :hour))
  end

  defp timers(server), do: :sys.get_state(server).timers

  test "a poll with closes_at 100 ms ahead broadcasts when the time arrives", %{admin: admin} do
    poll = poll_closing_in(admin, 100)
    subscribe(poll.id)
    id = poll.id

    refute_receive {:poll_closed, ^id}, 20
    assert_receive {:poll_closed, ^id}, 1000
    assert_receive {:poll_changed, ^id}, 1000
    # The timer does not write closedness: the clock decides.
    assert Polls.get_poll(id).closed_at == nil
    refute Polls.open?(Polls.get_poll(id), DateTime.utc_now())
  end

  test "a poll closed by hand before its close time does not broadcast twice", %{admin: admin} do
    poll = poll_closing_in(admin, 150)
    subscribe(poll.id)
    id = poll.id

    assert {:ok, _} = Polls.close_poll(id, DateTime.utc_now())
    assert_receive {:poll_closed, ^id}, 1000
    assert_receive {:poll_changed, ^id}, 1000

    # Let the original close time pass; the timer was cancelled or skips it.
    refute_receive {:poll_closed, ^id}, 400
    refute_receive {:poll_changed, ^id}, 10
  end

  test "the timer skips a poll closed by hand even if its timer was not cancelled", %{
    admin: admin
  } do
    poll = poll_closing_in(admin, 150)
    {:ok, _} = Polls.close_poll(poll.id, DateTime.utc_now())
    subscribe(poll.id)
    id = poll.id

    CloseTimer.schedule(id, poll.closes_at)

    refute_receive {:poll_closed, ^id}, 400
  end

  test "a poll with no close time schedules nothing", %{admin: admin} do
    name = :"close_timer_#{System.unique_integer([:positive])}"
    start_supervised!({CloseTimer, name: name, rescan: false})
    poll = poll_fixture(admin)

    assert poll.closes_at == nil
    assert timers(name) == %{}
  end

  test "a newly started timer schedules the pending closes already in the database", %{
    admin: admin
  } do
    poll = poll_closing_in(admin, 150)
    _no_time = poll_fixture(admin)
    subscribe(poll.id)
    id = poll.id

    name = :"close_timer_#{System.unique_integer([:positive])}"
    start_supervised!({CloseTimer, name: name, rescan: true})

    # Only the new instance knows this poll once the global timer is cancelled.
    CloseTimer.cancel(id)
    _ = :sys.get_state(CloseTimer)

    assert_receive {:poll_closed, ^id}, 1000
  end

  test "the rescan is off unless asked for", %{admin: admin} do
    _poll = poll_closing_in(admin, 5_000)
    name = :"close_timer_#{System.unique_integer([:positive])}"
    start_supervised!({CloseTimer, name: name, rescan: false})

    assert timers(name) == %{}
  end

  test "a close time further out than the safe maximum is scheduled in chunks", %{admin: admin} do
    previous = Application.get_env(:open_poll_streams, :close_timer_max_delay_ms)
    Application.put_env(:open_poll_streams, :close_timer_max_delay_ms, 50)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:open_poll_streams, :close_timer_max_delay_ms, previous),
        else: Application.delete_env(:open_poll_streams, :close_timer_max_delay_ms)
    end)

    name = :"close_timer_#{System.unique_integer([:positive])}"
    start_supervised!({CloseTimer, name: name, rescan: false})
    poll = poll_closing_in(admin, 300)
    subscribe(poll.id)
    id = poll.id
    CloseTimer.cancel(id)

    CloseTimer.schedule(id, poll.closes_at, name)
    # The first timer is a re-check no longer than the maximum, not the real one.
    %{^id => {timer, _token}} = timers(name)
    assert Process.read_timer(timer) <= 50

    refute_receive {:poll_closed, ^id}, 200
    assert_receive {:poll_closed, ^id}, 1000
    assert_receive {:poll_changed, ^id}, 1000
    refute_receive {:poll_closed, ^id}, 100
  end

  test "a close time months away does not crash the timer", %{admin: admin} do
    name = :"close_timer_#{System.unique_integer([:positive])}"
    pid = start_supervised!({CloseTimer, name: name, rescan: false})
    poll = poll_fixture(admin)
    far = DateTime.add(DateTime.utc_now(), 200 * 86_400, :second)

    CloseTimer.schedule(poll.id, far, name)

    id = poll.id
    assert %{^id => {timer, _token}} = timers(name)
    assert Process.read_timer(timer) <= 86_400_000
    assert Process.alive?(pid)
  end

  test "a close time already past fires immediately", %{admin: admin} do
    poll = poll_fixture(admin)
    subscribe(poll.id)
    id = poll.id

    CloseTimer.schedule(id, DateTime.add(DateTime.utc_now(), -5, :second))

    assert_receive {:poll_closed, ^id}, 1000
  end

  test "cancel/1 stops a scheduled wake-up", %{admin: admin} do
    poll = poll_closing_in(admin, 150)
    subscribe(poll.id)
    id = poll.id

    CloseTimer.cancel(id)

    refute_receive {:poll_closed, ^id}, 400
  end
end
