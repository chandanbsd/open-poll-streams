# Tests of the load test's answer generator.
defmodule OpenPollStreams.LoadTest.AnswererTest do
  use OpenPollStreamsWeb.ConnCase, async: false

  import OpenPollStreams.AccountsFixtures
  import OpenPollStreams.PollsFixtures

  alias OpenPollStreams.LoadTest.Answerer
  alias OpenPollStreams.Polls

  describe "form_values/1" do
    test "reads the form's CSRF token and the option ids from a real voter page", %{conn: conn} do
      poll = poll_fixture(admin_fixture())
      html = conn |> get(~p"/p/#{poll.id}") |> html_response(200)

      assert {:ok, %{csrf: csrf, options: options}} = Answerer.form_values(html)
      assert csrf != ""
      assert options == Enum.map(poll.options, &to_string(&1.id))
    end

    test "is :error for a closed poll, which shows no form", %{conn: conn} do
      poll = poll_fixture(admin_fixture())
      {:ok, _closed} = Polls.close_poll(poll.id, DateTime.utc_now())
      html = conn |> get(~p"/p/#{poll.id}") |> html_response(200)

      assert Answerer.form_values(html) == :error
    end

    test "is :error for a page without the form, and for the token alone" do
      assert Answerer.form_values("") == :error
      assert Answerer.form_values("<h1>Not Found</h1>") == :error

      assert Answerer.form_values(~s(<input type="hidden" name="_csrf_token" value="T">)) ==
               :error
    end

    test "is :error when there is a form with options but no token" do
      assert Answerer.form_values(~s(<input type="radio" name="option_id" value="1">)) == :error
    end

    test "reads the options in page order, whatever the attribute order" do
      html = """
      <input value="TOKEN" type="hidden" name="_csrf_token">
      <input type="radio" name="option_id" value="12" required>
      <input value="7" name="option_id" type="radio">
      """

      assert Answerer.form_values(html) == {:ok, %{csrf: "TOKEN", options: ["12", "7"]}}
    end
  end
end
