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

  test "the answer is recorded even when the response cookie is dropped", %{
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
end
