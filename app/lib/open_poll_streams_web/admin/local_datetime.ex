# Reads the value of a datetime-local form field as a UTC time.
defmodule OpenPollStreamsWeb.Admin.LocalDatetime do
  @moduledoc """
  Reads the value of an HTML `datetime-local` input as a UTC `DateTime`.

  A browser submits `YYYY-MM-DDTHH:MM` (seconds only when the step asks for
  them), with no zone. The admin forms say "UTC" in the label, so the text is
  read as UTC. Anything else, including a value that carries a zone, is
  refused rather than guessed at.
  """

  @pattern ~r/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2})?\z/

  @doc """
  `{:ok, nil}` for a blank or missing value, `{:ok, datetime}` for a valid one,
  `:error` otherwise.
  """
  @spec to_utc(term) :: {:ok, DateTime.t() | nil} | :error
  def to_utc(nil), do: {:ok, nil}

  def to_utc(text) when is_binary(text) do
    text = String.trim(text)

    cond do
      text == "" -> {:ok, nil}
      text =~ @pattern -> parse(text)
      true -> :error
    end
  end

  def to_utc(_other), do: :error

  defp parse(text) do
    text = if String.length(text) == 16, do: text <> ":00", else: text

    case NaiveDateTime.from_iso8601(text) do
      {:ok, naive} -> {:ok, DateTime.from_naive!(naive, "Etc/UTC")}
      {:error, _} -> :error
    end
  end
end
