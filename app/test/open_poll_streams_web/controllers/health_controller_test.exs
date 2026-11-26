# Tests of GET /health.
defmodule OpenPollStreamsWeb.HealthControllerTest do
  # async: false: the failure tests point the check at stand-in repos through
  # the application environment, and the logging tests change the logger level.
  # Both are shared by every test.
  use OpenPollStreamsWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  alias OpenPollStreams.HealthRepos

  describe "GET /health when the database answers" do
    test "is 200 with the plain text ok, never cached", %{conn: conn} do
      conn = get(conn, ~p"/health")

      assert response(conn, 200) == "ok"
      assert response_content_type(conn, :text)
      assert get_resp_header(conn, "cache-control") == ["no-store"]
    end

    test "sets no cookie and never touches the session", %{conn: conn} do
      conn = get(conn, ~p"/health")

      assert response(conn, 200) == "ok"
      assert get_resp_header(conn, "set-cookie") == []

      assert_raise ArgumentError, ~r/session not fetched/, fn ->
        get_session(conn, :admin_token)
      end
    end
  end

  describe "GET /health when the check fails" do
    for {how, repo} <- [
          error: HealthRepos.Error,
          raise: HealthRepos.Raising,
          exit: HealthRepos.Exiting
        ] do
      test "is 503 with the plain text unavailable when the query ends in #{how}", %{conn: conn} do
        HealthRepos.put(unquote(repo))

        {conn, log} = with_log(fn -> get(conn, ~p"/health") end)

        assert response(conn, 503) == "unavailable"
        assert response_content_type(conn, :text)
        assert get_resp_header(conn, "cache-control") == ["no-store"]
        assert get_resp_header(conn, "set-cookie") == []

        # The reason goes to the log at warning level and never to the caller.
        assert log =~ "[warning]"
        assert log =~ "health check failed"
        assert log =~ "boom"
      end
    end
  end

  describe "request logging" do
    # The router logs its "Processing with" line at debug level, so debug it is.
    setup do
      level = Logger.level()
      Logger.configure(level: :debug)
      on_exit(fn -> Logger.configure(level: level) end)
    end

    test "other requests are logged, which keeps the next test honest", %{conn: conn} do
      log = capture_log(fn -> get(conn, ~p"/") end)

      assert log =~ "GET /"
    end

    test "requests to /health are not logged", %{conn: conn} do
      log = capture_log(fn -> get(conn, ~p"/health") end)

      refute log =~ ~r/health/i
    end
  end
end
