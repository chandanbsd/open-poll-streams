# Tests of the simulated viewer.
defmodule OpenPollStreams.LoadTest.ViewerTest do
  # async: false: the integration test below serves the endpoint over a real
  # socket, and the LiveView and the Tally use the test's shared sandbox
  # connection.
  use OpenPollStreamsWeb.ConnCase, async: false

  import OpenPollStreams.AccountsFixtures
  import OpenPollStreams.PollsFixtures

  alias OpenPollStreams.LoadTest.Viewer

  defp voter_page(conn) do
    poll = poll_fixture(admin_fixture())
    html = conn |> get(~p"/p/#{poll.id}") |> html_response(200)
    {poll, html}
  end

  describe "join_params/1" do
    test "reads the session, static, id and csrf values from a real voter page", %{conn: conn} do
      {_poll, html} = voter_page(conn)

      assert {:ok, %{session: session, static: static, id: id, csrf: csrf}} =
               Viewer.join_params(html)

      document = LazyHTML.from_document(html)
      main = LazyHTML.query(document, "[data-phx-main]")

      assert LazyHTML.attribute(main, "data-phx-session") == [session]
      assert LazyHTML.attribute(main, "data-phx-static") == [static]
      assert LazyHTML.attribute(main, "id") == [id]

      meta = LazyHTML.query(document, "meta[name='csrf-token']")
      assert LazyHTML.attribute(meta, "content") == [csrf]

      assert String.starts_with?(id, "phx-")
      assert session != "" and csrf != ""
    end

    test "is :error for a page without the LiveView attributes (a 404 page, plain text, empty)" do
      assert Viewer.join_params("<html><body><h1>Not Found</h1></body></html>") == :error
      assert Viewer.join_params("") == :error
      assert Viewer.join_params("plain text") == :error
    end

    test "is :error when any one of the four values is missing" do
      full =
        ~s(<html><head><meta name="csrf-token" content="TOKEN"></head><body>) <>
          ~s(<div id="phx-F1" data-phx-main data-phx-session="SESS" data-phx-static="STAT"></div></body></html>)

      assert {:ok, %{session: "SESS", static: "STAT", id: "phx-F1", csrf: "TOKEN"}} =
               Viewer.join_params(full)

      assert Viewer.join_params(String.replace(full, ~s( data-phx-session="SESS"), "")) == :error
      assert Viewer.join_params(String.replace(full, ~s( id="phx-F1"), "")) == :error

      assert Viewer.join_params(
               String.replace(full, ~s(<meta name="csrf-token" content="TOKEN">), "")
             ) ==
               :error
    end

    test "takes the main view, whatever the attribute order, and unescapes the values" do
      html =
        ~s(<meta content="a&amp;b" name="csrf-token">) <>
          ~s(<div data-phx-static="S&quot;1" data-phx-session="SE" id="phx-X" data-phx-main class="x"></div>)

      assert {:ok, %{session: "SE", static: ~s(S"1), id: "phx-X", csrf: "a&b"}} =
               Viewer.join_params(html)
    end

    test "an empty static value is allowed (the client then sends null)" do
      html =
        ~s(<meta name="csrf-token" content="T">) <>
          ~s(<div id="phx-Y" data-phx-main data-phx-session="SE" data-phx-static=""></div>)

      assert {:ok, %{static: ""}} = Viewer.join_params(html)
    end
  end

  describe "the join frame" do
    test "is the V2 array [join_ref, ref, topic, event, payload] with the client's payload" do
      params = %{session: "SESS", static: "STAT", id: "phx-F1", csrf: "TOKEN"}

      payload = Viewer.join_payload(params, "https://localhost/p/abc")

      assert payload == %{
               "url" => "https://localhost/p/abc",
               "params" => %{"_csrf_token" => "TOKEN", "_mounts" => 0, "_mount_attempts" => 0},
               "session" => "SESS",
               "static" => "STAT",
               "sticky" => false
             }

      assert Viewer.topic(params) == "lv:phx-F1"

      frame = Viewer.encode("1", "1", "lv:phx-F1", "phx_join", payload)
      assert Jason.decode!(frame) == ["1", "1", "lv:phx-F1", "phx_join", payload]
    end

    test "an empty static is sent as null, as the client does" do
      params = %{session: "S", static: "", id: "phx-1", csrf: "T"}
      assert Viewer.join_payload(params, "https://localhost/p/x")["static"] == nil
    end

    test "the heartbeat is a push on the phoenix topic with an empty payload and no join ref" do
      assert Jason.decode!(Viewer.heartbeat("7")) == [nil, "7", "phoenix", "heartbeat", %{}]
    end
  end

  describe "decode/1" do
    test "reads a reply, a diff push and a close" do
      reply =
        ~s(["1","1","lv:phx-F1","phx_reply",{"status":"ok","response":{"rendered":{"s":["a"]}}}])

      assert {:ok,
              %{
                join_ref: "1",
                ref: "1",
                topic: "lv:phx-F1",
                event: "phx_reply",
                payload: %{"status" => "ok"}
              }} = Viewer.decode(reply)

      assert {:ok, %{join_ref: nil, ref: nil, event: "diff", payload: %{"0" => "x"}}} =
               Viewer.decode(~s([null,null,"lv:phx-F1","diff",{"0":"x"}]))

      assert {:ok, %{event: "phx_close"}} =
               Viewer.decode(~s(["1","2","lv:phx-F1","phx_close",{}]))
    end

    test "is :error for anything that is not a five-element array" do
      assert Viewer.decode("not json") == :error
      assert Viewer.decode(~s({"a":1})) == :error
      assert Viewer.decode(~s([1,2,3])) == :error
      assert Viewer.decode("") == :error
    end
  end

  describe "total_answers/1" do
    test "reads the number on the page's total line" do
      assert Viewer.total_answers(~s(<p class="x">Total answers: 17</p>)) == 17
      assert Viewer.total_answers("<p>Total answers: 0</p>") == 0
    end

    test "is nil where the page shows no total (results hidden, or no line)" do
      assert Viewer.total_answers("<p>Results are not shown for this poll yet.</p>") == nil
      assert Viewer.total_answers("") == nil
    end
  end
end
