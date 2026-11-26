# Creating, listing and closing polls, and saving and counting answers: the one place answers are written.
defmodule OpenPollStreams.Polls do
  @moduledoc """
  Polls and their options: create, list, look up and close.
  """

  import Ecto.Query

  require Logger

  alias OpenPollStreams.Accounts.Admin
  alias OpenPollStreams.{CloseTimer, PollCache}
  alias OpenPollStreams.Polls.{Answer, Poll, PollOption}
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
    |> schedule_close()
  end

  # After the commit, so the timer never knows a poll the database does not.
  defp schedule_close({:ok, %Poll{closes_at: %DateTime{} = closes_at} = poll} = result) do
    CloseTimer.schedule(poll.id, closes_at)
    result
  end

  defp schedule_close(result), do: result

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

  After the update has committed it drops the cached poll, tells the watchers
  (`{:poll_closed, id}` on `status_topic/1`, `{:poll_changed, id}` on
  `changes_topic/0`) and cancels the poll's timer. A failed close does none of
  this.
  """
  def close_poll(poll_id, now) do
    with {:ok, uuid} <- Ecto.UUID.cast(poll_id) do
      query = from p in Poll, where: p.id == ^uuid and is_nil(p.closed_at), select: p

      case Repo.update_all(query, set: [closed_at: now]) do
        {1, [poll]} ->
          # The invalidation comes after the commit: a cache fill in flight is
          # served first, so no open copy of the poll outlives it.
          invalidate_cache(poll.id)
          broadcast_closed(poll.id)
          CloseTimer.cancel(poll.id)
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

  # The cache must never stop a close from being announced: if the call times
  # out (a slow fill ahead of it), drop the entry later and carry on.
  defp invalidate_cache(poll_id) do
    PollCache.invalidate(poll_id)
  catch
    :exit, _reason ->
      Logger.error("polls: cache invalidation for closed poll #{poll_id} timed out")
      PollCache.invalidate_later(poll_id)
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

  @changes_topic "poll_changes"
  @max_option_id 2_147_483_647

  @doc "PubSub topic on which `{:poll_closed, poll_id}` is broadcast when a poll closes."
  @spec status_topic(String.t()) :: String.t()
  def status_topic(poll_id), do: "poll:" <> poll_id <> ":status"

  @doc """
  Tells the watchers that a poll is closed: `{:poll_closed, poll_id}` on its
  status topic, then `{:poll_changed, poll_id}` so the Tally pushes final totals.
  """
  def broadcast_closed(poll_id) do
    Phoenix.PubSub.broadcast(
      OpenPollStreams.PubSub,
      status_topic(poll_id),
      {:poll_closed, poll_id}
    )

    Phoenix.PubSub.broadcast(OpenPollStreams.PubSub, @changes_topic, {:poll_changed, poll_id})
  end

  @doc "PubSub topic on which `{:poll_changed, poll_id}` is broadcast after each saved answer."
  def changes_topic, do: @changes_topic

  @doc """
  Saves one answer. The only place answers are written.

  The open check and the insert are one `INSERT ... SELECT`: the row is
  inserted only if the option belongs to the poll and the poll is open at
  `now`. An answer is refused once a close is visible to the answering
  statement. An answer whose statement started before a concurrent
  `close_poll/2` committed may still be saved; that narrow race is accepted
  (no row lock, so one hot poll does not serialise its answers).
  Every submission counts; nothing about the voter is stored.

  Refusals are classified in order: unknown or malformed poll `:not_found`,
  closed poll `:poll_closed`, otherwise `:invalid_option`.
  """
  def record_answer(poll_id, option_id, now \\ DateTime.utc_now()) do
    with {:ok, poll_uuid} <- cast_poll_id(poll_id) do
      case cast_option_id(option_id) do
        {:ok, option_int} -> insert_answer(poll_uuid, option_int, now)
        {:error, :bad_option} -> {:error, refusal_reason(poll_uuid, now)}
      end
    else
      {:error, :bad_poll} -> {:error, :not_found}
    end
  end

  defp insert_answer(poll_uuid, option_int, now) do
    source =
      from o in PollOption,
        join: p in Poll,
        on: p.id == o.poll_id,
        where: o.id == ^option_int and p.id == ^poll_uuid and is_nil(p.closed_at),
        where: is_nil(p.closes_at) or p.closes_at > ^now,
        select: %{
          id: type(fragment("gen_random_uuid()"), :binary_id),
          poll_id: p.id,
          option_id: o.id,
          inserted_at: type(^now, :utc_datetime_usec)
        }

    # One statement, no lock: see the race note in the docs of record_answer/3.
    case Repo.insert_all(Answer, source, returning: true) do
      {1, [answer]} ->
        Phoenix.PubSub.broadcast(
          OpenPollStreams.PubSub,
          @changes_topic,
          {:poll_changed, answer.poll_id}
        )

        {:ok, answer}

      {0, _} ->
        {:error, refusal_reason(poll_uuid, now)}
    end
  end

  @doc """
  Answer counts per option: every option of the poll is a key, `0` when
  unanswered. `%{}` for an unknown or malformed poll id.
  """
  def count_answers(poll_id) do
    case cast_poll_id(poll_id) do
      {:ok, uuid} ->
        counts =
          Repo.all(
            from a in Answer,
              where: a.poll_id == ^uuid,
              group_by: a.option_id,
              select: {a.option_id, count(a.id)}
          )
          |> Map.new()

        from(o in PollOption, where: o.poll_id == ^uuid, select: o.id)
        |> Repo.all()
        |> Map.new(&{&1, Map.get(counts, &1, 0)})

      {:error, _} ->
        %{}
    end
  end

  defp refusal_reason(poll_uuid, now) do
    case Repo.get(Poll, poll_uuid) do
      nil -> :not_found
      poll -> if open?(poll, now), do: :invalid_option, else: :poll_closed
    end
  end

  defp cast_poll_id(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> {:error, :bad_poll}
    end
  end

  defp cast_option_id(id) when is_integer(id) and id >= 0 and id <= @max_option_id, do: {:ok, id}

  defp cast_option_id(id) when is_binary(id) do
    with true <- id =~ ~r/\A[0-9]{1,10}\z/,
         int = String.to_integer(id),
         true <- int <= @max_option_id do
      {:ok, int}
    else
      _ -> {:error, :bad_option}
    end
  end

  defp cast_option_id(_), do: {:error, :bad_option}

  defp preload_options(poll_or_polls) do
    Repo.preload(poll_or_polls, options: from(o in PollOption, order_by: o.position))
  end
end
