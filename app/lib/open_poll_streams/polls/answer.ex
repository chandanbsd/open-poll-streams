# The answer schema: poll, option and time, nothing about the voter.
defmodule OpenPollStreams.Polls.Answer do
  @moduledoc """
  One submitted answer. Holds the poll, the chosen option and the time, and
  nothing that identifies the voter.
  """
  use Ecto.Schema

  alias OpenPollStreams.Polls.{Poll, PollOption}

  @primary_key {:id, :binary_id, autogenerate: true}
  @type t :: %__MODULE__{}

  schema "answers" do
    belongs_to :poll, Poll, type: :binary_id
    belongs_to :option, PollOption

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
