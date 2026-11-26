# Counts the answers of each changed poll once a tick, keeps the totals and broadcasts them.
defmodule OpenPollStreams.Tally do
  @moduledoc """
  Counts answers at most once per interval per poll, caches the totals and
  broadcasts them.

  Every `{:poll_changed, poll_id}` on `Polls.changes_topic/0` (or a call to
  `mark_changed/1`) puts the poll in a set. Once per `:tally_interval_ms` the
  process recounts each poll in the set exactly once, writes the totals to an
  ETS table and broadcasts `{:totals, poll_id, totals}` on `totals_topic/1`. A
  poll that did not change is neither recounted nor re-broadcast.

  `current/1` reads the ETS table from the caller's process. On a miss it asks
  this process, which re-checks the table and counts once, so a crowd of
  first viewers causes one count, not one each.

  The table is public so that the tests can drop an entry to start from a cold
  cache. Reads never queue behind this process, and in production only this
  process writes to it.
  """

  use GenServer

  require Logger

  alias OpenPollStreams.Polls

  @table __MODULE__

  @type totals :: %{
          counts: %{integer => non_neg_integer},
          total: non_neg_integer,
          counted_at: DateTime.t()
        }

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "The PubSub topic on which the totals of one poll are broadcast."
  @spec totals_topic(String.t()) :: String.t()
  def totals_topic(poll_id), do: "poll:" <> poll_id <> ":totals"

  @doc """
  The most recently counted totals of a poll, from the cache. A cold cache is
  filled with one count, however many callers ask at once.

  An unknown or malformed id returns empty totals (`counts: %{}`, `total: 0`)
  and is not cached, so arbitrary ids cannot grow the table.
  """
  @spec current(String.t()) :: totals
  def current(poll_id) do
    case Ecto.UUID.cast(poll_id) do
      {:ok, id} -> lookup(id) || fill(id)
      :error -> empty_totals()
    end
  end

  @doc "Marks a poll as changed so the next tick recounts it."
  @spec mark_changed(String.t()) :: :ok
  def mark_changed(poll_id), do: GenServer.cast(__MODULE__, {:changed, poll_id})

  @doc """
  Recounts and broadcasts every changed poll now, without waiting for the tick.
  Test support: the test case calls it before the sandbox connection goes away,
  so a tick never runs after its test.
  """
  @spec flush() :: :ok
  def flush, do: GenServer.call(__MODULE__, :flush)

  defp lookup(id) do
    case :ets.lookup(@table, id) do
      [{^id, totals}] -> totals
      [] -> nil
    end
  end

  defp fill(id) do
    case GenServer.call(__MODULE__, {:fill, id}, 10_000) do
      {:ok, totals} -> totals
      :gone -> empty_totals()
      {:error, {:exit, reason}} -> exit(reason)
      {:error, exception} -> raise exception
    end
  end

  defp empty_totals, do: %{counts: %{}, total: 0, counted_at: DateTime.utc_now()}

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Polls.changes_topic())
    schedule_tick()
    {:ok, %{changed: MapSet.new()}}
  end

  @impl true
  def handle_call({:fill, id}, _from, state) do
    # Another caller may have filled the entry while this call waited.
    reply =
      case lookup(id) do
        nil -> count_and_store(id)
        totals -> {:ok, totals}
      end

    {:reply, reply, state}
  end

  def handle_call(:flush, _from, state), do: {:reply, :ok, recount_changed(state)}

  @impl true
  def handle_cast({:changed, poll_id}, state), do: {:noreply, mark(state, poll_id)}

  @impl true
  def handle_info({:poll_changed, poll_id}, state), do: {:noreply, mark(state, poll_id)}

  def handle_info(:tick, state) do
    state = recount_changed(state)
    schedule_tick()
    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  # A poll whose count failed stays marked, so it is retried on the next tick.
  defp recount_changed(%{changed: changed} = state) do
    %{state | changed: changed |> Enum.reject(&recount/1) |> MapSet.new()}
  end

  defp mark(state, poll_id) do
    case Ecto.UUID.cast(poll_id) do
      {:ok, id} -> %{state | changed: MapSet.put(state.changed, id)}
      :error -> state
    end
  end

  # Returns true when the poll is done (counted, or gone), false to retry.
  defp recount(id) do
    case count_and_store(id) do
      {:ok, totals} ->
        Phoenix.PubSub.broadcast(
          OpenPollStreams.PubSub,
          totals_topic(id),
          {:totals, id, totals}
        )

        true

      :gone ->
        true

      {:error, reason} ->
        Logger.error("tally: counting poll #{id} failed: #{inspect(error_kind(reason))}")
        false
    end
  end

  defp count_and_store(id) do
    case Polls.count_answers(id) do
      counts when map_size(counts) == 0 ->
        # Unknown poll (a poll always has options): nothing to cache.
        :ets.delete(@table, id)
        :gone

      counts ->
        totals = %{
          counts: counts,
          total: counts |> Map.values() |> Enum.sum(),
          counted_at: DateTime.utc_now()
        }

        :ets.insert(@table, {id, totals})
        {:ok, totals}
    end
  rescue
    exception -> {:error, exception}
  catch
    :exit, reason -> {:error, {:exit, reason}}
  end

  # Only the kind of failure is logged, never its message or parameters.
  defp error_kind(%{__struct__: module}), do: module
  defp error_kind({:exit, _reason}), do: :exit

  defp schedule_tick do
    Process.send_after(
      self(),
      :tick,
      Application.fetch_env!(:open_poll_streams, :tally_interval_ms)
    )
  end
end
