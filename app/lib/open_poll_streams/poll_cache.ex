# An in-memory cache of polls with their options.
defmodule OpenPollStreams.PollCache do
  @moduledoc """
  An ETS cache of polls with their options. A poll's question and options never
  change after posting, so a crowd opening one poll costs one database read.

  `fetch/1` reads the table from the caller's process. On a miss it asks this
  process, which re-checks the table and reads once. An unknown or malformed id
  returns `nil` and is not cached. `invalidate/1` drops an entry, for when a
  poll's stored state changes (it is closed by hand).

  The table is protected: any process reads it, only this process writes. That
  makes `invalidate/1` a call, so it runs after a fill already in flight and a
  poll read before a close cannot be cached after the invalidation.
  """

  use GenServer

  alias OpenPollStreams.Polls
  alias OpenPollStreams.Polls.Poll

  @table __MODULE__

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @spec fetch(String.t()) :: Poll.t() | nil
  def fetch(poll_id) do
    case Ecto.UUID.cast(poll_id) do
      {:ok, id} -> lookup(id) || GenServer.call(__MODULE__, {:fill, id}, 10_000)
      :error -> nil
    end
  end

  # Longer than a fill (10 s fetch timeout) and Ecto's 15 s default query
  # timeout, so a slow read does not make the caller exit. Tests lower it.
  @invalidate_timeout_ms 30_000

  @spec invalidate(String.t()) :: :ok
  def invalidate(poll_id) do
    case Ecto.UUID.cast(poll_id) do
      {:ok, id} -> GenServer.call(__MODULE__, {:invalidate, id}, invalidate_timeout())
      :error -> :ok
    end
  end

  @doc """
  Drops an entry without waiting: the fallback when `invalidate/1` timed out.
  """
  @spec invalidate_later(String.t()) :: :ok
  def invalidate_later(poll_id) do
    case Ecto.UUID.cast(poll_id) do
      {:ok, id} -> GenServer.cast(__MODULE__, {:invalidate, id})
      :error -> :ok
    end
  end

  defp invalidate_timeout do
    Application.get_env(
      :open_poll_streams,
      :poll_cache_invalidate_timeout_ms,
      @invalidate_timeout_ms
    )
  end

  defp lookup(id) do
    case :ets.lookup(@table, id) do
      [{^id, poll}] -> poll
      [] -> nil
    end
  end

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :protected, :set, read_concurrency: true])
    {:ok, nil}
  end

  @impl true
  def handle_call({:fill, id}, _from, state) do
    # Another caller may have filled the entry while this call waited.
    poll =
      lookup(id) ||
        with %Poll{} = poll <- load(id) do
          :ets.insert(@table, {id, poll})
          poll
        end

    {:reply, poll, state}
  end

  def handle_call({:invalidate, id}, _from, state) do
    :ets.delete(@table, id)
    {:reply, :ok, state}
  end

  @impl true
  def handle_cast({:invalidate, id}, state) do
    :ets.delete(@table, id)
    {:noreply, state}
  end

  # The loader is configurable only so a test can hold a read open.
  defp load(id) do
    loader = Application.get_env(:open_poll_streams, :poll_cache_loader, &Polls.get_poll/1)
    loader.(id)
  end
end
