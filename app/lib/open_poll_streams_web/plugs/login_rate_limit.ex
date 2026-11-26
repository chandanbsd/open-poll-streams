# Counts sign-in posts for each client address and answers 429 over the limit.
defmodule OpenPollStreamsWeb.Plugs.LoginRateLimit do
  @moduledoc """
  Limits admin sign-in attempts per client IP. Every POST counts, whether or
  not the credentials are right. The limit comes from
  `config :open_poll_streams, :login_rate_limit` and is read on each request.
  """

  import Plug.Conn

  alias OpenPollStreams.RateLimiter

  @defaults [limit: 5, window_ms: 60_000]

  def init(opts), do: opts

  def call(%Plug.Conn{method: "POST"} = conn, _opts) do
    config =
      Keyword.merge(@defaults, Application.get_env(:open_poll_streams, :login_rate_limit, []))

    key = {:login, conn.remote_ip |> :inet.ntoa() |> to_string()}

    case RateLimiter.hit(key, config[:limit], config[:window_ms]) do
      :ok -> conn
      {:error, :rate_limited, retry_after_ms} -> reject(conn, retry_after_ms)
    end
  end

  def call(conn, _opts), do: conn

  defp reject(conn, retry_after_ms) do
    conn
    |> put_resp_header("retry-after", retry_after_ms |> Kernel./(1000) |> ceil() |> to_string())
    |> put_resp_content_type("text/plain")
    |> send_resp(429, "Too many sign-in attempts. Please wait and try again.")
    |> halt()
  end
end
