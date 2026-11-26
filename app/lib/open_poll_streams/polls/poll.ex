# The poll schema and its one changeset, for a new poll.
defmodule OpenPollStreams.Polls.Poll do
  use Ecto.Schema
  import Ecto.Changeset

  alias OpenPollStreams.Accounts.Admin
  alias OpenPollStreams.Polls.PollOption

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "polls" do
    field :question, :string

    field :results_visibility, Ecto.Enum,
      values: [:everyone_live, :after_answering, :admins_until_closed]

    field :closes_at, :utc_datetime_usec
    field :closed_at, :utc_datetime_usec
    field :option_labels, {:array, :string}, virtual: true, default: []

    belongs_to :admin, Admin
    has_many :options, PollOption, preload_order: [asc: :position]

    timestamps(type: :utc_datetime_usec)
  end

  @max_question 300
  @max_label 120

  @doc """
  Changeset for a new poll. There is deliberately no changeset for an
  existing poll: the results setting cannot change after posting.

  `now` is the clock `closes_at` is checked against.
  """
  def changeset(poll, attrs, now) do
    poll
    |> cast(attrs, [:question, :results_visibility, :closes_at])
    # Blank labels must reach validation, so they are not treated as empty here.
    |> cast(attrs, [:option_labels], empty_values: [])
    |> update_change(:question, &String.trim/1)
    |> validate_required([:question, :results_visibility])
    |> validate_length(:question, max: @max_question, count: :codepoints)
    |> validate_no_nul(:question)
    |> validate_closes_at(now)
    |> normalize_option_labels()
    |> validate_option_labels()
  end

  # Postgres cannot store NUL. Lengths are counted in codepoints because that
  # is what the varchar columns count.
  defp validate_no_nul(changeset, field) do
    validate_change(changeset, field, fn _, value ->
      if String.contains?(value, <<0>>),
        do: [{field, "must not contain null characters"}],
        else: []
    end)
  end

  defp validate_closes_at(changeset, now) do
    validate_change(changeset, :closes_at, fn :closes_at, closes_at ->
      if DateTime.compare(closes_at, now) == :gt,
        do: [],
        else: [closes_at: "must be in the future"]
    end)
  end

  # Blank rows before the first and after the last filled label are form
  # padding and are dropped. A blank row between filled ones is an error.
  defp normalize_option_labels(changeset) do
    labels =
      (get_field(changeset, :option_labels) || [])
      |> Enum.map(&String.trim(to_string(&1)))
      |> Enum.drop_while(&(&1 == ""))
      |> Enum.reverse()
      |> Enum.drop_while(&(&1 == ""))
      |> Enum.reverse()

    put_change(changeset, :option_labels, labels)
  end

  # Checked on the field value, not on a change: an empty list is no change
  # from the default but still has too few options.
  defp validate_option_labels(changeset) do
    labels = get_field(changeset, :option_labels)

    cond do
      length(labels) < 2 ->
        add_error(changeset, :option_labels, "should have at least 2 option(s)")

      length(labels) > 20 ->
        add_error(changeset, :option_labels, "should have at most 20 option(s)")

      Enum.any?(labels, &String.contains?(&1, <<0>>)) ->
        add_error(changeset, :option_labels, "labels must not contain null characters")

      Enum.any?(labels, &(&1 == "")) ->
        add_error(changeset, :option_labels, "labels can't be blank")

      Enum.any?(labels, &(length(String.codepoints(&1)) > @max_label)) ->
        add_error(changeset, :option_labels, "labels must be at most #{@max_label} characters")

      length(labels) != length(Enum.uniq_by(labels, &String.downcase/1)) ->
        add_error(
          changeset,
          :option_labels,
          "labels must be different from each other (case is ignored)"
        )

      true ->
        changeset
    end
  end
end
