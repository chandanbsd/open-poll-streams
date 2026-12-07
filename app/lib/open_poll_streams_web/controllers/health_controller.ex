# Answers GET /health: 200 ok when the database answers, 503 unavailable when it does not.
defmodule OpenPollStreamsWeb.HealthController do
  @moduledoc """
  The health check address for the web server and CI: `GET /health` is 200
  `ok` when the database answers and 503 `unavailable` when it does not.

  The body never says why. The reason goes to the log instead.
  """

  use OpenPollStreamsWeb, :controller

  require Logger

  alias OpenPollStreams.Health

  def show(conn, _params) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    case Health.check() do
      :ok ->
        text(conn, "ok")

      {:error, reason} ->
        Logger.warning("health check failed: #{inspect(reason)}")

        conn
        |> put_status(:service_unavailable)
        |> text("unavailable")
    end
  end
end
