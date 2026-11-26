# A fixed-window hit counter in memory, used by the sign-in limit.
defmodule OpenPollStreams.RateLimiter do
  @moduledoc """
  A fixed-window hit counter kept in ETS.

  The window for a key starts at its first hit. The table is public so that
  callers count without going through a single process; the supervised process
  only owns the table and sweeps expired keys once a minute.
  """

  use GenServer

  @table __MODULE__
  @sweep_interval_ms 60_000

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Counts a hit for `key`. Returns `:ok` while the key has made at most `limit`
  hits in its current window, otherwise `{:error, :rate_limited, retry_after_ms}`.
  """
  @spec hit(term, pos_integer, pos_integer, integer) ::
          :ok | {:error, :rate_limited, non_neg_integer}
  def hit(key, limit, window_ms, now_ms \\ System.monotonic_time(:millisecond)) do
    expires_at = now_ms + window_ms

    if :ets.insert_new(@table, {key, 1, expires_at}) do
      :ok
    else
      count_existing(key, limit, window_ms, now_ms)
    end
  end

  @doc "Forgets the hits for one key."
  @spec reset(term) :: :ok
  def reset(key) do
    :ets.delete(@table, key)
    :ok
  end

  @doc "Forgets every key. Used only by test support."
  @spec reset_all() :: :ok
  def reset_all do
    :ets.delete_all_objects(@table)
    :ok
  end

  @doc "Deletes every key whose window has ended."
  @spec sweep(integer) :: :ok
  def sweep(now_ms \\ System.monotonic_time(:millisecond)) do
    :ets.select_delete(@table, [{{:_, :_, :"$1"}, [{:"=<", :"$1", now_ms}], [true]}])
    :ok
  end

  defp count_existing(key, limit, window_ms, now_ms) do
    case :ets.lookup(@table, key) do
      [] ->
        hit(key, limit, window_ms, now_ms)

      [{_, _, expires_at} = entry] when expires_at <= now_ms ->
        :ets.delete_object(@table, entry)
        hit(key, limit, window_ms, now_ms)

      [{_, _, expires_at}] ->
        increment(key, limit, window_ms, now_ms, expires_at)
    end
  end

  defp increment(key, limit, window_ms, now_ms, expires_at) do
    if :ets.update_counter(@table, key, {2, 1}) <= limit do
      :ok
    else
      {:error, :rate_limited, expires_at - now_ms}
    end
  rescue
    # The key was swept between the lookup and the update; start over.
    ArgumentError -> hit(key, limit, window_ms, now_ms)
  end

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, :set, write_concurrency: true])
    schedule_sweep()
    {:ok, nil}
  end

  @impl true
  def handle_info(:sweep, state) do
    sweep()
    schedule_sweep()
    {:noreply, state}
  end

  defp schedule_sweep, do: Process.send_after(self(), :sweep, @sweep_interval_ms)
end
