defmodule OpenPollStreams.Polls do
  @moduledoc """
  Polls and their options: create, list, look up and close.
  """

  import Ecto.Query

  alias OpenPollStreams.Accounts.Admin
  alias OpenPollStreams.Polls.{Poll, PollOption}
  alias OpenPollStreams.Repo

  @doc """
  Creates a poll with its options (positions 0, 1, ...) in one transaction.
  """
  def create_poll(%Admin{} = admin, attrs, now \\ DateTime.utc_now()) do
    changeset = Poll.changeset(%Poll{admin_id: admin.id}, attrs, now)

    Repo.transact(fn ->
      with {:ok, poll} <- Repo.insert(changeset) do
        stamp = DateTime.utc_now(:second)

        rows =
          for {label, position} <- Enum.with_index(changeset.changes.option_labels) do
            %{
              poll_id: poll.id,
              label: label,
              position: position,
              inserted_at: stamp,
              updated_at: stamp
            }
          end

        Repo.insert_all(PollOption, rows)
        {:ok, preload_options(poll)}
      end
    end)
  end

  @doc """
  Changeset for a poll form, validated against the clock `now`.
  """
  def change_poll(%Poll{} = poll, attrs \\ %{}, now \\ DateTime.utc_now()) do
    Poll.changeset(poll, attrs, now)
  end

  @doc """
  Returns the poll with options in position order, or `nil` for an unknown
  or malformed id.
  """
  def get_poll(id) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         %Poll{} = poll <- Repo.get(Poll, uuid) do
      preload_options(poll)
    else
      _ -> nil
    end
  end

  @doc "All polls, newest first."
  def list_polls do
    Poll
    |> order_by([p], desc: p.inserted_at, desc: p.id)
    |> Repo.all()
    |> preload_options()
  end

  @doc """
  Closes a poll by hand at `now`. Atomic: only one caller can close a poll.
  """
  def close_poll(poll_id, now) do
    with {:ok, uuid} <- Ecto.UUID.cast(poll_id) do
      query = from p in Poll, where: p.id == ^uuid and is_nil(p.closed_at), select: p

      case Repo.update_all(query, set: [closed_at: now]) do
        {1, [poll]} ->
          {:ok, preload_options(poll)}

        {0, _} ->
          if Repo.exists?(from p in Poll, where: p.id == ^uuid),
            do: {:error, :already_closed},
            else: {:error, :not_found}
      end
    else
      :error -> {:error, :not_found}
    end
  end

  @doc "Whether the poll accepts answers at `now`."
  def open?(%Poll{closed_at: closed_at}, _now) when not is_nil(closed_at), do: false
  def open?(%Poll{closes_at: nil}, _now), do: true
  def open?(%Poll{closes_at: closes_at}, now), do: DateTime.compare(closes_at, now) == :gt

  @doc "`{poll_id, closes_at}` for polls still open that have a future close time."
  def list_pending_closes(now) do
    Repo.all(
      from p in Poll,
        where: is_nil(p.closed_at) and p.closes_at > ^now,
        select: {p.id, p.closes_at}
    )
  end

  defp preload_options(poll_or_polls) do
    Repo.preload(poll_or_polls, options: from(o in PollOption, order_by: o.position))
  end
end
