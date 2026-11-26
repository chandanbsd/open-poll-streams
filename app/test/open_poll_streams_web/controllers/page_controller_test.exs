# Tests of the landing page.
defmodule OpenPollStreamsWeb.PageControllerTest do
  # async: false: posting polls starts background work (the close timer and the
  # tally) that shares the test's sandbox connection only in shared mode.
  use OpenPollStreamsWeb.ConnCase, async: false

  import OpenPollStreams.AccountsFixtures
  import OpenPollStreams.PollsFixtures

  defp count(document, selector), do: document |> LazyHTML.query(selector) |> Enum.count()

  # Parses the landing page. Asserting its container here keeps every "this is
  # not on the page" check below from passing on some other page.
  defp page(conn) do
    document = conn |> html_response(200) |> LazyHTML.from_document()
    assert count(document, "main#landing") == 1
    document
  end

  # The landing page is the front door for administrators only. It must show
  # no poll in any form, whoever looks at it (spec 5.2: there is no public list).
  defp refute_polls(document, polls) do
    assert count(document, ~s|[href*="/p/"]|) == 0

    for poll <- polls do
      refute LazyHTML.text(document) =~ poll.question
      assert count(document, ~s|[href*="#{poll.id}"]|) == 0
    end
  end

  describe "GET / for a visitor" do
    test "names the application and links to the administrator sign in", %{conn: conn} do
      document = conn |> get(~p"/") |> page()

      assert LazyHTML.text(LazyHTML.query(document, "#landing h1")) =~ "OpenPollStreams"
      assert count(document, ~s|#landing a#admin-sign-in[href="/admins/log-in"]|) == 1
      assert count(document, "#landing #admin-polls-link") == 0
    end

    test "links to no poll even when open polls exist", %{conn: conn} do
      admin = admin_fixture()
      polls = [poll_fixture(admin), poll_fixture(admin, %{question: "Another question?"})]

      document = conn |> get(~p"/") |> page()

      refute_polls(document, polls)
    end

    test "shows no Phoenix welcome content", %{conn: conn} do
      document = conn |> get(~p"/") |> page()

      assert count(document, ~s|#landing a[href^="http"]|) == 0
      assert count(document, "#landing img, #landing svg") == 0
    end
  end

  describe "GET / for a signed-in administrator" do
    setup :register_and_log_in_admin

    test "links to the admin page instead of the sign in", %{conn: conn} do
      document = conn |> get(~p"/") |> page()

      assert count(document, ~s|#landing a#admin-polls-link[href="/admin"]|) == 1
      assert count(document, "#landing #admin-sign-in") == 0
    end

    test "links to no poll even when open polls exist", %{conn: conn, admin: admin} do
      polls = [poll_fixture(admin), poll_fixture(admin, %{question: "Another question?"})]

      document = conn |> get(~p"/") |> page()

      refute_polls(document, polls)
    end
  end
end
