# Tests of the answer post: recorded, refused, tampered and forgery cases.
defmodule OpenPollStreamsWeb.PollAnswerControllerTest do
  # async: false: answers and closing reach the Tally and the cache, which
  # share the test's sandbox connection only in shared mode.
  use OpenPollStreamsWeb.ConnCase, async: false

  import OpenPollStreams.AccountsFixtures
  import OpenPollStreams.PollsFixtures

  alias OpenPollStreams.Polls

  setup do
    admin = admin_fixture()
    poll = poll_fixture(admin, %{results_visibility: :after_answering})
    other = poll_fixture(admin, %{question: "Another question?"})
    [a, _b] = Enum.map(poll.options, & &1.id)
    %{admin: admin, poll: poll, other: other, a: a}
  end

  defp total(poll), do: poll.id |> Polls.count_answers() |> Map.values() |> Enum.sum()

  test "a valid answer is saved, remembered and redirected with a flash", %{
    conn: conn,
    poll: poll,
    a: a
  } do
    conn = post(conn, ~p"/p/#{poll.id}/answer", %{"option_id" => to_string(a)})

    assert redirected_to(conn) == ~p"/p/#{poll.id}"
    assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Your answer was recorded."
    assert Polls.count_answers(poll.id)[a] == 1
    assert get_session(conn, "answered_polls") == [poll.id]
  end

  test "an answer to a closed poll saves nothing and says so", %{
    conn: conn,
    poll: poll,
    a: a
  } do
    {:ok, _} = Polls.close_poll(poll.id, DateTime.utc_now())

    conn = post(conn, ~p"/p/#{poll.id}/answer", %{"option_id" => to_string(a)})

    assert redirected_to(conn) == ~p"/p/#{poll.id}"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) == "This poll has closed."
    assert total(poll) == 0
    assert get_session(conn, "answered_polls") == nil
  end

  test "a tampered answer saves nothing and never crashes", %{
    conn: conn,
    poll: poll,
    other: other
  } do
    [foreign | _] = other.options

    tampered = [
      %{"option_id" => to_string(foreign.id)},
      %{"option_id" => ""},
      %{},
      %{"option_id" => "x"},
      %{"option_id" => "-1"},
      %{"option_id" => "99999999999999999999999999"},
      %{"option_id" => %{"a" => "1"}},
      %{"option_id" => ["1", "2"]}
    ]

    for params <- tampered do
      conn = post(conn, ~p"/p/#{poll.id}/answer", params)

      assert redirected_to(conn) == ~p"/p/#{poll.id}", "params: #{inspect(params)}"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Please choose one of the options.",
             "params: #{inspect(params)}"

      assert get_session(conn, "answered_polls") == nil
    end

    assert total(poll) == 0
    assert total(other) == 0
  end

  test "an unknown or malformed poll gives 404 and saves nothing", %{conn: conn, a: a} do
    assert_error_sent 404, fn ->
      post(conn, ~p"/p/#{Ecto.UUID.generate()}/answer", %{"option_id" => to_string(a)})
    end

    assert_error_sent 404, fn ->
      post(conn, ~p"/p/not-a-uuid/answer", %{"option_id" => to_string(a)})
    end
  end

  # Phoenix.ConnTest skips CSRF protection on every conn it builds (the private key
  # :plug_skip_csrf_protection), so the tests above never exercise it. These two
  # setup helpers turn it back on, and the tests below need no other change.
  defp enforce_csrf(conn), do: put_private(conn, :plug_skip_csrf_protection, false)

  # The token the voter page prints in its answer form, for the session it just set.
  defp form_token(conn) do
    conn
    |> html_response(200)
    |> LazyHTML.from_document()
    |> LazyHTML.query(~s|#answer-form input[name="_csrf_token"]|)
    |> LazyHTML.attribute("value")
    |> List.first()
  end

  # What this proves: the answer is stored whatever happens to the cookie in the
  # RESPONSE (the answered-polls memory), so a browser that drops it still has its
  # answer counted, and then sees no results. It does not prove that a browser that
  # never stores the session cookie can answer: CSRF is skipped here (the next tests).
  test "the answer is recorded even when the browser drops the response's cookie", %{
    conn: conn,
    poll: poll,
    a: a
  } do
    # The response is discarded, so the next request carries no session.
    _ = post(conn, ~p"/p/#{poll.id}/answer", %{"option_id" => to_string(a)})

    assert Polls.count_answers(poll.id)[a] == 1

    html = build_conn() |> get(~p"/p/#{poll.id}") |> html_response(200)
    refute html =~ "100%"
    assert html =~ "Results are not shown"
  end

  describe "with CSRF protection enforced" do
    test "a voter whose browser sends the session cookie and the token is recorded", %{
      conn: conn,
      poll: poll,
      a: a
    } do
      page = get(conn, ~p"/p/#{poll.id}")
      token = form_token(page)
      assert is_binary(token)

      conn =
        page
        |> recycle()
        |> enforce_csrf()
        |> post(~p"/p/#{poll.id}/answer", %{"_csrf_token" => token, "option_id" => to_string(a)})

      assert redirected_to(conn) == ~p"/p/#{poll.id}"
      assert Polls.count_answers(poll.id)[a] == 1
    end

    test "a browser that never stores the session cookie gets a clear 403 and nothing is saved",
         %{conn: conn, poll: poll, a: a} do
      # The page sets the session cookie and prints a token that belongs to it. A browser
      # that blocks cookies drops the cookie and posts the form with the token alone.
      token = conn |> get(~p"/p/#{poll.id}") |> form_token()
      assert is_binary(token)

      {403, headers, body} =
        assert_error_sent 403, fn ->
          build_conn()
          |> enforce_csrf()
          |> post(~p"/p/#{poll.id}/answer", %{
            "_csrf_token" => token,
            "option_id" => to_string(a)
          })
        end

      assert {"content-type", "text/html; charset=utf-8"} in headers
      document = LazyHTML.from_document(body)

      assert LazyHTML.text(LazyHTML.query(document, "#forbidden h1")) =~ "Nothing was saved"
      text = LazyHTML.text(document)
      assert text =~ "did not send the cookie that protects this form"
      assert text =~ "Allow cookies for this site"
      assert text =~ "try again"

      # The link back to this poll, and nothing else to click.
      links = LazyHTML.query(document, "a")
      assert Enum.count(links) == 1

      assert LazyHTML.attribute(LazyHTML.query(document, "a#back-to-poll"), "href") == [
               ~p"/p/#{poll.id}"
             ]

      # No admin navigation, and no answer stored.
      refute body =~ "/admins/"
      refute body =~ "Log in"
      assert total(poll) == 0
    end

    test "a request with no token at all gets the same 403 and nothing is saved", %{
      conn: conn,
      poll: poll,
      a: a
    } do
      {403, _headers, body} =
        assert_error_sent 403, fn ->
          conn |> enforce_csrf() |> post(~p"/p/#{poll.id}/answer", %{"option_id" => to_string(a)})
        end

      assert body =~ "Nothing was saved"
      assert total(poll) == 0
    end

    test "the page links only to a poll id that is a UUID and never shows other input", %{
      conn: conn,
      a: a
    } do
      for id <- ["not-a-uuid", "%3Cb%3Ex%3C%2Fb%3E", "1234567890123456"] do
        {403, _headers, body} =
          assert_error_sent 403, fn ->
            conn
            |> enforce_csrf()
            |> post("/p/#{id}/answer", %{"_csrf_token" => "x", "option_id" => to_string(a)})
          end

        document = LazyHTML.from_document(body)
        assert body =~ "Nothing was saved", "id: #{id}"
        assert Enum.count(LazyHTML.query(document, "a")) == 0, "id: #{id}"
        refute body =~ "<b>", "id: #{id}"
        refute body =~ "1234567890123456", "id: #{id}"
        refute body =~ "not-a-uuid", "id: #{id}"
      end
    end
  end
end
