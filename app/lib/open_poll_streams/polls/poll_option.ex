# The option schema: a label and its position.
defmodule OpenPollStreams.Polls.PollOption do
  use Ecto.Schema

  alias OpenPollStreams.Polls.Poll

  @type t :: %__MODULE__{}

  schema "poll_options" do
    field :label, :string
    field :position, :integer

    belongs_to :poll, Poll, type: :binary_id

    timestamps(type: :utc_datetime)
  end
end
