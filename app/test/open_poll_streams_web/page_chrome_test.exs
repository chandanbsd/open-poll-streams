# Tests that voter pages show no admin menu and no generator header.
defmodule OpenPollStreamsWeb.PageChromeTest do
  # What every page wears around its content: the header, the title and the
  # navigation. The generator's marketing (Phoenix links, its version, its name
  # in the title) must not appear on any page of this application.
  #
  # async: false: posting a poll starts background work (the close timer and the
  # tally) that shares the test's sandbox connection only in shared mode.
  use OpenPollStreamsWeb.ConnCase, async: false

  import OpenPollStreams.AccountsFixtures
  import OpenPollStreams.PollsFixtures

  defp document(conn), do: conn |> html_response(200) |> LazyHTML.from_document()

  defp count(document, selector), do: document |> LazyHTML.query(selector) |> Enum.count()

  defp title(document),
    do: document |> LazyHTML.query("title") |> LazyHTML.text() |> String.trim()

  # The page carries nothing of the generator: no link to its site, its source or
  # its guide, no "Get Started" button and no version number of the framework.
  defp refute_generator_marketing(conn) do
    html = html_response(conn, 200)
    document = LazyHTML.from_document(html)

    refute html =~ "phoenixframework"
    refute html =~ "hexdocs.pm"
    refute html =~ "Get Started"
    refute html =~ "#{Application.spec(:phoenix, :vsn)}"
    # No page of this application links to another site.
    assert count(document, ~s|a[href^="http"]|) == 0
    assert count(document, ~s|a[href^="//"]|) == 0
    # The generator's logo is gone with its header.
    assert count(document, ~s|img[src*="logo"]|) == 0
  end

  describe "the landing page" do
    test "has exactly one link to the administrator sign in", %{conn: conn} do
      document = conn |> get(~p"/") |> document()

      assert count(document, ~s|a[href="/admins/log-in"]|) == 1
      assert count(document, "#landing a#admin-sign-in") == 1
    end

    test "has no marketing and no Phoenix Framework in the title", %{conn: conn} do
      conn = get(conn, ~p"/")

      refute_generator_marketing(conn)
      refute title(document(conn)) =~ "Phoenix Framework"
      assert title(document(conn)) == "OpenPollStreams"
    end
  end

  describe "the login page" do
    test "has no marketing and no Phoenix Framework in the title", %{conn: conn} do
      conn = get(conn, ~p"/admins/log-in")

      refute_generator_marketing(conn)
      refute title(document(conn)) =~ "Phoenix Framework"
    end

    test "has no navigation of its own for a visitor who is not signed in", %{conn: conn} do
      document = conn |> get(~p"/admins/log-in") |> document()

      # The one sign-in form is the page's content: no second "Log in" entry.
      assert count(document, ~s|a[href="/admins/log-in"]|) == 0
      assert count(document, "#login_form_password") == 1
    end
  end

  describe "an admin page" do
    setup :register_and_log_in_admin

    test "has no marketing and no Phoenix Framework in the title", %{conn: conn} do
      conn = get(conn, ~p"/admin")

      refute_generator_marketing(conn)
      refute title(document(conn)) =~ "Phoenix Framework"
    end

    test "names the application in a header that links to the admin page", %{conn: conn} do
      document = conn |> get(~p"/admin") |> document()

      assert count(document, ~s|#app-header a[href="/admin"]|) == 1
      assert document |> LazyHTML.query("#app-header") |> LazyHTML.text() =~ "OpenPollStreams"
    end

    test "keeps the signed-in admin's own navigation", %{conn: conn, admin: admin} do
      document = conn |> get(~p"/admin") |> document()

      assert LazyHTML.text(document) =~ admin.email
      assert count(document, ~s|a[href="/admins/settings"]|) == 1
      assert count(document, ~s|a[href="/admins/log-out"]|) == 1
    end
  end

  describe "a voter page" do
    test "has no admin navigation, no marketing and no Phoenix Framework in the title", %{
      conn: conn
    } do
      poll = poll_fixture(admin_fixture())
      conn = get(conn, ~p"/p/#{poll.id}")
      document = document(conn)

      refute_generator_marketing(conn)
      refute title(document) =~ "Phoenix Framework"
      assert count(document, "#app-header") == 0
      assert count(document, ~s|a[href^="/admin"]|) == 0
      assert count(document, ~s|a[href="/admins/log-in"]|) == 0
    end
  end
end
