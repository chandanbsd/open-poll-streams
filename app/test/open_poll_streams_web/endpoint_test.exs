# Tests of the client address behind a proxy and of the health check's logging.
defmodule OpenPollStreamsWeb.EndpointTest do
  # The app runs behind a reverse proxy, so the client address has to come from
  # the forwarded header. These requests go through the whole endpoint; the conn
  # that comes back is the one the router and the controllers saw.
  use OpenPollStreamsWeb.ConnCase, async: true

  defp forwarded(conn, value), do: put_req_header(conn, "x-forwarded-for", value)

  describe "the client address behind the proxy" do
    test "is taken from x-forwarded-for", %{conn: conn} do
      conn = conn |> forwarded("203.0.113.9") |> get(~p"/")

      assert html_response(conn, 200)
      assert conn.remote_ip == {203, 0, 113, 9}
    end

    test "is the first address when the header lists several", %{conn: conn} do
      conn = conn |> forwarded("203.0.113.9, 10.0.0.1") |> get(~p"/")

      assert conn.remote_ip == {203, 0, 113, 9}
    end

    test "can be an IPv6 address", %{conn: conn} do
      conn = conn |> forwarded("2001:db8::1") |> get(~p"/")

      assert conn.remote_ip == {0x2001, 0x0DB8, 0, 0, 0, 0, 0, 1}
    end

    test "is the peer's own address when the header is absent", %{conn: conn} do
      conn = get(conn, ~p"/")

      assert conn.remote_ip == {127, 0, 0, 1}
    end
  end

  describe "a malformed x-forwarded-for" do
    for {name, value} <- [
          {"text", "not-an-ip"},
          {"an empty value", ""},
          {"an address with a port", "203.0.113.9:8080"},
          {"an address out of range", "999.1.1.1"},
          {"a leading comma", ", 203.0.113.9"},
          {"bytes that are not UTF-8", <<0xFF, 0xFE, 0x2E>>}
        ] do
      test "(#{name}) is ignored and the request is served", %{conn: conn} do
        conn = conn |> forwarded(unquote(value)) |> get(~p"/")

        assert html_response(conn, 200)
        assert conn.remote_ip == {127, 0, 0, 1}
      end
    end

    test "(two headers) is ignored, because it is ambiguous", %{conn: conn} do
      conn = %{
        conn
        | req_headers: [{"x-forwarded-for", "203.0.113.9"}, {"x-forwarded-for", "198.51.100.1"}]
      }

      conn = get(conn, ~p"/")

      assert html_response(conn, 200)
      assert conn.remote_ip == {127, 0, 0, 1}
    end
  end
end
