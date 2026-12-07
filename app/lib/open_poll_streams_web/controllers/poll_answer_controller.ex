# Saves one answer from the plain HTML form.
defmodule OpenPollStreamsWeb.PollAnswerController do
  use OpenPollStreamsWeb, :controller

  alias OpenPollStreams.Polls
  alias OpenPollStreams.Polls.Poll
  alias OpenPollStreamsWeb.AnsweredPolls

  @doc """
  Saves one answer from the plain HTML form. Every refusal goes back to the
  poll page with a message; only an unknown poll is a 404.
  """
  def create(conn, %{"id" => id} = params) do
    case Polls.record_answer(id, params["option_id"]) do
      {:ok, answer} ->
        conn
        |> AnsweredPolls.add(answer.poll_id)
        |> put_flash(:info, "Your answer was recorded.")
        |> redirect(to: ~p"/p/#{answer.poll_id}")

      {:error, :poll_closed} ->
        conn
        |> put_flash(:error, "This poll has closed.")
        |> redirect(to: ~p"/p/#{id}")

      {:error, :invalid_option} ->
        conn
        |> put_flash(:error, "Please choose one of the options.")
        |> redirect(to: ~p"/p/#{id}")

      {:error, :not_found} ->
        raise Ecto.NoResultsError, queryable: Poll
    end
  end
end
