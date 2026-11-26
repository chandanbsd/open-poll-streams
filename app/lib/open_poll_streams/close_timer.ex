# Wakes the watchers of a poll when its close time arrives.
defmodule OpenPollStreams.CloseTimer do
  @moduledoc """
  Wakes the watchers of a poll when its close time arrives.

  The timer never writes closedness: whether a poll is closed is decided by the
  clock in `Polls.open?/2`. When a poll's time arrives the timer re-reads the
  poll, and unless it is gone or was already closed by hand, broadcasts
  `{:poll_closed, poll_id}` on `Polls.status_topic/1` and
  `{:poll_changed, poll_id}` on `Polls.changes_topic/0` so the viewers refresh
  and the Tally pushes the final totals.

  `Process.send_after/3` cannot wait longer than about 49.7 days, and a close
  time can be further out. A wait longer than `:close_timer_max_delay_ms`
  (24 hours by default) is cut into re-checks of that length.

  On start the timer schedules every pending close in the database, unless
  `:close_timer_rescan` is off (it is off in tests, where the process has no
  sandbox connection of its own).
  """

  use GenServer

  require Logger

  alias OpenPollStreams.Polls

  @default_max_delay_ms 86_400_000
  @default_retry_ms 1_000
  @max_retries 5

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc "Wake the watchers of `poll_id` at `closes_at`. Replaces an earlier schedule."
  @spec schedule(String.t(), DateTime.t(), GenServer.server()) :: :ok
  def schedule(poll_id, %DateTime{} = closes_at, server \\ __MODULE__) do
    GenServer.cast(server, {:schedule, poll_id, closes_at})
  end

  @doc "Forget the schedule of `poll_id` (it was closed by hand)."
  @spec cancel(String.t(), GenServer.server()) :: :ok
  def cancel(poll_id, server \\ __MODULE__), do: GenServer.cast(server, {:cancel, poll_id})

  @impl true
  def init(opts) do
    rescan? =
      Keyword.get_lazy(opts, :rescan, fn ->
        Application.get_env(:open_poll_streams, :close_timer_rescan, false)
      end)

    if rescan?,
      do: {:ok, %{timers: %{}, retries: %{}}, {:continue, :rescan}},
      else: {:ok, %{timers: %{}, retries: %{}}}
  end

  @impl true
  def handle_continue(:rescan, state) do
    state =
      DateTime.utc_now()
      |> Polls.list_pending_closes()
      |> Enum.reduce(state, fn {poll_id, closes_at}, acc -> arm(acc, poll_id, closes_at) end)

    {:noreply, state}
  end

  @impl true
  def handle_cast({:schedule, poll_id, closes_at}, state),
    do: {:noreply, state |> forget_retries(poll_id) |> arm(poll_id, closes_at)}

  def handle_cast({:cancel, poll_id}, state),
    do: {:noreply, state |> forget_retries(poll_id) |> disarm(poll_id)}

  @impl true
  def handle_info({:fire, poll_id, closes_at, token}, state) do
    case state.timers do
      %{^poll_id => {_timer, ^token}} ->
        state = disarm(state, poll_id)

        if remaining_ms(closes_at) > 0 do
          {:noreply, arm(state, poll_id, closes_at)}
        else
          {:noreply, wake(state, poll_id, closes_at)}
        end

      _stale ->
        {:noreply, state}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp forget_retries(state, poll_id),
    do: %{state | retries: Map.delete(state.retries, poll_id)}

  defp arm(state, poll_id, closes_at, delay \\ nil) do
    state = disarm(state, poll_id)
    token = make_ref()
    delay = delay || min(remaining_ms(closes_at), max_delay_ms())
    timer = Process.send_after(self(), {:fire, poll_id, closes_at, token}, delay)
    %{state | timers: Map.put(state.timers, poll_id, {timer, token})}
  end

  defp disarm(state, poll_id) do
    case Map.pop(state.timers, poll_id) do
      {{timer, _token}, timers} ->
        Process.cancel_timer(timer)
        %{state | timers: timers}

      {nil, _timers} ->
        state
    end
  end

  # Milliseconds until `closes_at`, rounded up so the timer never fires before
  # the clock says the poll is closed; 0 when it is already past.
  defp remaining_ms(closes_at) do
    microseconds = DateTime.diff(closes_at, DateTime.utc_now(), :microsecond)
    max(div(microseconds + 999, 1000), 0)
  end

  defp max_delay_ms do
    Application.get_env(:open_poll_streams, :close_timer_max_delay_ms, @default_max_delay_ms)
  end

  # Closed by hand (or deleted) in the meantime: the hand close already told
  # the watchers. A failure here must not crash the process, which would drop
  # every other armed timer: the poll is tried again after a short back-off.
  defp wake(state, poll_id, closes_at) do
    case poll_reader().(poll_id) do
      %{closed_at: nil} -> Polls.broadcast_closed(poll_id)
      _closed_or_gone -> :ok
    end

    %{state | retries: Map.delete(state.retries, poll_id)}
  rescue
    exception -> retry(state, poll_id, closes_at, exception.__struct__)
  catch
    :exit, _reason -> retry(state, poll_id, closes_at, :exit)
  end

  defp retry(state, poll_id, closes_at, kind) do
    attempts = Map.get(state.retries, poll_id, 0) + 1

    if attempts > @max_retries do
      Logger.error("close timer: giving up on poll #{poll_id} after #{@max_retries} retries")
      %{state | retries: Map.delete(state.retries, poll_id)}
    else
      Logger.error("close timer: waking poll #{poll_id} failed (#{inspect(kind)}), will retry")
      state = arm(state, poll_id, closes_at, retry_ms())
      %{state | retries: Map.put(state.retries, poll_id, attempts)}
    end
  end

  defp retry_ms,
    do: Application.get_env(:open_poll_streams, :close_timer_retry_ms, @default_retry_ms)

  # The re-read is configurable only so a test can make it fail.
  defp poll_reader,
    do: Application.get_env(:open_poll_streams, :close_timer_poll_reader, &Polls.get_poll/1)
end
