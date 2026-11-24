defmodule OpenPollStreamsWeb.LoginRateLimitTest do
  use OpenPollStreamsWeb.ConnCase, async: false

  defp attempt(conn, ip \\ {127, 0, 0, 1}) do
    conn
    |> Map.put(:remote_ip, ip)
    |> post(~p"/admins/log-in", %{
      "admin" => %{"email" => "nobody@example.com", "password" => "wrong password"}
    })
  end

  test "the sixth sign-in POST from one IP in a minute gets 429", %{conn: conn} do
    for _ <- 1..5, do: refute(attempt(conn).status == 429)
    conn = attempt(conn)
    assert response(conn, 429) =~ "Too many"
    assert [retry_after] = get_resp_header(conn, "retry-after")
    assert String.to_integer(retry_after) in 1..60
  end

  test "a different IP is not affected", %{conn: conn} do
    for _ <- 1..6, do: attempt(conn)
    assert attempt(conn).status == 429
    refute attempt(conn, {10, 0, 0, 2}).status == 429
  end

  test "viewing the sign-in page is not limited", %{conn: conn} do
    for _ <- 1..8, do: assert(html_response(get(conn, ~p"/admins/log-in"), 200))
  end
end
