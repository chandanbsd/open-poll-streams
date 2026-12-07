# Tests of the sign-in limit, including behind the proxy.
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

  describe "behind the reverse proxy" do
    # Every request reaches the app from the proxy's address; the client's
    # address is only in x-forwarded-for.
    defp attempt_via_proxy(conn, client_ip) do
      conn |> put_req_header("x-forwarded-for", client_ip) |> attempt()
    end

    test "the limit counts each forwarded client address on its own", %{conn: conn} do
      for _ <- 1..5, do: refute(attempt_via_proxy(conn, "203.0.113.9").status == 429)

      assert attempt_via_proxy(conn, "203.0.113.9").status == 429
      refute attempt_via_proxy(conn, "203.0.113.10").status == 429
    end

    test "a client who is limited does not limit the proxy's other clients", %{conn: conn} do
      for _ <- 1..6, do: attempt_via_proxy(conn, "203.0.113.9")

      assert attempt_via_proxy(conn, "203.0.113.9").status == 429
      refute attempt_via_proxy(conn, "198.51.100.7").status == 429
    end

    test "a malformed header falls back to the proxy's own address", %{conn: conn} do
      for _ <- 1..5, do: refute(attempt_via_proxy(conn, "not-an-ip").status == 429)

      assert attempt_via_proxy(conn, "not-an-ip").status == 429
      assert attempt(conn).status == 429
    end
  end
end
