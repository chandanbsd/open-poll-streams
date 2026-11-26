# Tests of the voter page under each results setting.
defmodule OpenPollStreamsWeb.PollLive.ShowTest do
  # async: false: answers, closing and the Tally share the test's sandbox
  # connection only in shared mode.
  use OpenPollStreamsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import OpenPollStreams.AccountsFixtures
  import OpenPollStreams.PollsFixtures

  alias OpenPollStreams.{Polls, Tally}
  alias OpenPollStreamsWeb.PollLive.Show

  setup do
    %{admin: admin_fixture()}
  end

  defp option_ids(poll), do: Enum.map(poll.options, & &1.id)

  defp broadcast_totals(poll, counts) do
    totals = %{
      counts: counts,
      total: counts |> Map.values() |> Enum.sum(),
      counted_at: DateTime.utc_now()
    }

    Phoenix.PubSub.broadcast(
      OpenPollStreams.PubSub,
      Tally.totals_topic(poll.id),
      {:totals, poll.id, totals}
    )
  end

  defp assigns_of(view), do: :sys.get_state(view.pid).socket.assigns

  defp answer(conn, poll, option_id) do
    conn = post(conn, ~p"/p/#{poll.id}/answer", %{"option_id" => to_string(option_id)})
    assert redirected_to(conn) == ~p"/p/#{poll.id}"
    recycle(conn)
  end

  describe "percent/2" do
    test "is whole numbers, 0 for an empty poll, never above 100" do
      assert Show.percent(0, 0) == 0
      assert Show.percent(1, 3) == 33
      assert Show.percent(2, 3) == 67
      assert Show.percent(5, 5) == 100
      assert Show.percent(0, 7) == 0
      assert Show.percent(9, 4) == 100
    end
  end

  describe "the page" do
    test "shows the question, a radio form and the open status", %{conn: conn, admin: admin} do
      poll = poll_fixture(admin)
      {:ok, view, html} = live(conn, ~p"/p/#{poll.id}")

      assert html =~ "Which day suits you?"
      assert html =~ "Open"
      assert has_element?(view, "form#answer-form[action='/p/#{poll.id}/answer'][method=post]")

      for option <- poll.options do
        assert has_element?(
                 view,
                 "form#answer-form input[type=radio][name=option_id][value='#{option.id}']"
               )

        assert html =~ option.label
      end

      assert has_element?(view, "form#answer-form button[type=submit]", "Submit")
    end

    test "shows the close time in UTC", %{conn: conn, admin: admin} do
      closes_at = DateTime.add(DateTime.utc_now(), 3600, :second)
      poll = poll_fixture(admin, %{closes_at: closes_at})
      {:ok, _view, html} = live(conn, ~p"/p/#{poll.id}")

      assert html =~ "Open"
      assert html =~ "UTC"
    end

    test "shows no admin sign-in, settings or log-out links", %{conn: conn, admin: admin} do
      poll = poll_fixture(admin)
      {:ok, view, html} = live(conn, ~p"/p/#{poll.id}")

      for rendered <- [html, render(view)] do
        refute rendered =~ "/admins/log-in"
        refute rendered =~ "/admins/settings"
        refute rendered =~ "/admins/log-out"
      end

      html = conn |> get(~p"/p/#{poll.id}") |> html_response(200)
      refute html =~ "/admins/"
    end

    test "escapes markup in the question and the options", %{conn: conn, admin: admin} do
      poll =
        poll_fixture(admin, %{
          question: "<script>alert(1)</script>",
          option_labels: ["<script>alert(2)</script>", "<b>bold</b>"]
        })

      html = conn |> get(~p"/p/#{poll.id}") |> html_response(200)
      assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
      assert html =~ "&lt;script&gt;alert(2)&lt;/script&gt;"
      assert html =~ "&lt;b&gt;bold&lt;/b&gt;"
      refute html =~ "<script>alert"
      refute html =~ "<b>bold"

      {:ok, view, _html} = live(conn, ~p"/p/#{poll.id}")
      rendered = render(view)
      assert rendered =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
      refute rendered =~ "<script>alert"
    end

    test "an unknown or malformed link gives 404", %{conn: conn} do
      assert_error_sent 404, fn -> get(conn, ~p"/p/not-a-uuid") end
      assert_error_sent 404, fn -> get(conn, ~p"/p/#{Ecto.UUID.generate()}") end
    end

    test "an unknown poll never reaches the Tally", %{conn: conn} do
      unknown = Ecto.UUID.generate()
      uuid = Ecto.UUID.dump!(unknown)
      test_pid = self()
      handler_id = {__MODULE__, make_ref()}

      :telemetry.attach(
        handler_id,
        [:open_poll_streams, :repo, :query],
        fn _event, _measurements, metadata, _config ->
          if metadata.source == "answers" and uuid in List.flatten(metadata.params),
            do: send(test_pid, :answers_counted)
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      assert_error_sent 404, fn -> get(conn, ~p"/p/#{unknown}") end
      assert_error_sent 404, fn -> live(conn, ~p"/p/#{unknown}") end
      refute_receive :answers_counted, 100
    end

    test "a poll closed before the page loads shows closed, no form and the final results",
         %{conn: conn, admin: admin} do
      poll = poll_fixture(admin, %{results_visibility: :admins_until_closed})
      [a, _] = option_ids(poll)
      {:ok, _} = Polls.record_answer(poll.id, a)
      {:ok, _} = Polls.close_poll(poll.id, DateTime.utc_now())

      {:ok, view, html} = live(conn, ~p"/p/#{poll.id}")

      assert html =~ "Closed"
      refute has_element?(view, "form#answer-form")
      assert html =~ "100%"
    end
  end

  describe "everyone_live" do
    test "a joining viewer gets the totals and a broadcast updates them", %{
      conn: conn,
      admin: admin
    } do
      poll = poll_fixture(admin, %{results_visibility: :everyone_live})
      [a, b] = option_ids(poll)

      {:ok, view, html} = live(conn, ~p"/p/#{poll.id}")
      refute html =~ "50%"
      assert %{total: 0} = assigns_of(view).totals

      broadcast_totals(poll, %{a => 1, b => 3})
      html = render(view)
      assert html =~ "25%"
      assert html =~ "75%"
      assert assigns_of(view).totals.total == 4
    end

    test "an uppercase link still receives the broadcasts of the canonical id", %{
      conn: conn,
      admin: admin
    } do
      poll = poll_fixture(admin, %{results_visibility: :everyone_live})
      [a, b] = option_ids(poll)

      {:ok, view, _html} = live(conn, ~p"/p/#{String.upcase(poll.id)}")
      broadcast_totals(poll, %{a => 1, b => 3})

      assert render(view) =~ "75%"
    end
  end

  describe "after_answering" do
    test "no totals before answering, even after a totals broadcast", %{
      conn: conn,
      admin: admin
    } do
      poll = poll_fixture(admin, %{results_visibility: :after_answering})
      [a, b] = option_ids(poll)

      {:ok, view, html} = live(conn, ~p"/p/#{poll.id}")
      assert html =~ "Submit"
      assert html =~ "Results are not shown"

      broadcast_totals(poll, %{a => 1, b => 1})
      rendered = render(view)
      assert rendered =~ "Submit"
      refute rendered =~ "50%"

      # Never held, so never sent.
      assert assigns_of(view).totals == nil
      assert assigns_of(view).can_see? == false
    end

    test "after the answer POST the page shows totals", %{conn: conn, admin: admin} do
      poll = poll_fixture(admin, %{results_visibility: :after_answering})
      [a, _b] = option_ids(poll)

      conn = answer(conn, poll, a)
      {:ok, view, html} = live(conn, ~p"/p/#{poll.id}")

      assert html =~ "Your answer was recorded."
      assert html =~ "100%"
      assert assigns_of(view).can_see? == true
      assert assigns_of(view).totals.total == 1
    end

    test "a voter without the cookie sees no results", %{conn: conn, admin: admin} do
      poll = poll_fixture(admin, %{results_visibility: :after_answering})
      [a, _b] = option_ids(poll)

      _ = post(conn, ~p"/p/#{poll.id}/answer", %{"option_id" => to_string(a)})

      {:ok, view, html} = live(build_conn(), ~p"/p/#{poll.id}")
      assert html =~ "Results are not shown"
      assert assigns_of(view).totals == nil
    end

    test "a poll that closes shows the final results to someone who has not answered", %{
      conn: conn,
      admin: admin
    } do
      poll = poll_fixture(admin, %{results_visibility: :after_answering})
      [a, _b] = option_ids(poll)
      {:ok, _} = Polls.record_answer(poll.id, a)

      {:ok, view, _html} = live(conn, ~p"/p/#{poll.id}")
      assert assigns_of(view).totals == nil

      {:ok, _} = Polls.close_poll(poll.id, DateTime.utc_now())
      html = render(view)

      assert html =~ "Closed"
      assert html =~ "100%"
      assert assigns_of(view).totals.total == 1
    end
  end

  describe "admins_until_closed" do
    test "no totals while open, even after answering and a broadcast; final after close", %{
      conn: conn,
      admin: admin
    } do
      poll = poll_fixture(admin, %{results_visibility: :admins_until_closed})
      [a, b] = option_ids(poll)

      conn = answer(conn, poll, a)
      {:ok, view, html} = live(conn, ~p"/p/#{poll.id}")
      assert html =~ "Results are not shown"
      assert assigns_of(view).totals == nil

      broadcast_totals(poll, %{a => 5, b => 5})
      refute render(view) =~ "50%"
      assert assigns_of(view).totals == nil

      {:ok, _} = Polls.close_poll(poll.id, DateTime.utc_now())
      html = render(view)
      assert html =~ "100%"
      assert html =~ "Closed"
      assert assigns_of(view).totals.total == 1

      # After the close the totals topic is followed.
      broadcast_totals(poll, %{a => 1, b => 1})
      assert render(view) =~ "50%"
    end
  end

  describe "a poll closed while watched" do
    test "shows closed and no form", %{conn: conn, admin: admin} do
      poll = poll_fixture(admin, %{results_visibility: :everyone_live})
      {:ok, view, _html} = live(conn, ~p"/p/#{poll.id}")
      assert has_element?(view, "form#answer-form")

      {:ok, _} = Polls.close_poll(poll.id, DateTime.utc_now())

      html = render(view)
      assert html =~ "Closed"
      refute has_element?(view, "form#answer-form")
    end

    test "a {:poll_closed, id} message for a vanished poll does not crash", %{
      conn: conn,
      admin: admin
    } do
      poll = poll_fixture(admin)
      {:ok, view, _html} = live(conn, ~p"/p/#{poll.id}")

      OpenPollStreams.Repo.delete!(poll)
      OpenPollStreams.PollCache.invalidate(poll.id)
      send(view.pid, {:poll_closed, poll.id})

      assert render(view) =~ "Which day suits you?"
      assert Process.alive?(view.pid)
    end
  end
end
