defmodule OpenPollStreams.PollCache do
  @moduledoc """
  An ETS cache of polls with their options. A poll's question and options never
  change after posting, so a crowd opening one poll costs one database read.

  `fetch/1` reads the table from the caller's process. On a miss it asks this
  process, which re-checks the table and reads once. An unknown or malformed id
  returns `nil` and is not cached. `invalidate/1` drops an entry, for when a
  poll's stored state changes (it is closed by hand).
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

  @spec invalidate(String.t()) :: :ok
  def invalidate(poll_id) do
    with {:ok, id} <- Ecto.UUID.cast(poll_id), do: :ets.delete(@table, id)
    :ok
  end

  defp lookup(id) do
    case :ets.lookup(@table, id) do
      [{^id, poll}] -> poll
      [] -> nil
    end
  end

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    {:ok, nil}
  end

  @impl true
  def handle_call({:fill, id}, _from, state) do
    # Another caller may have filled the entry while this call waited.
    poll =
      lookup(id) ||
        with %Poll{} = poll <- Polls.get_poll(id) do
          :ets.insert(@table, {id, poll})
          poll
        end

    {:reply, poll, state}
  end
end
