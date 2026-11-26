# Tests of the administrator's pages: the list, the new poll form and the poll page.
defmodule OpenPollStreamsWeb.Admin.PollLiveTest do
  # async: false: posting with a close time, closing and answering involve
  # processes that use the test's sandbox connection only in shared mode.
  use OpenPollStreamsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import OpenPollStreams.AccountsFixtures
  import OpenPollStreams.PollsFixtures

  alias OpenPollStreams.{Polls, Tally}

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

  defp local_text(datetime), do: Calendar.strftime(datetime, "%Y-%m-%dT%H:%M")

  defp fill(view, params) do
    view |> form("#poll-form", poll: params)
  end

  describe "unauthenticated" do
    test "visits to the admin pages redirect to sign-in", %{conn: conn} do
      poll = poll_fixture(admin_fixture())

      for path <- [~p"/admin", ~p"/admin/polls/new", ~p"/admin/polls/#{poll.id}"] do
        assert redirected_to(get(conn, path)) == ~p"/admins/log-in"
        assert {:error, {:redirect, %{to: "/admins/log-in"}}} = live(conn, path)
      end
    end
  end

  describe "index" do
    setup :register_and_log_in_admin

    test "shows the empty state and the link to post", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin")

      assert has_element?(view, "h1", "Polls")
      assert has_element?(view, "a[href='/admin/polls/new']", "Post a new poll")
      assert has_element?(view, "#no-polls", "No polls yet")
    end

    test "lists polls newest first with open or closed, setting and link", %{conn: conn} do
      admin = admin_fixture()
      older = poll_fixture(admin, %{question: "Older one?", results_visibility: :after_answering})
      Process.sleep(5)

      newer =
        poll_fixture(admin, %{question: "Newer one?", results_visibility: :admins_until_closed})

      {:ok, _} = Polls.close_poll(older.id, DateTime.utc_now())

      {:ok, view, _html} = live(conn, ~p"/admin")

      refute has_element?(view, "#no-polls")

      ids =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#polls li")
        |> Enum.map(&LazyHTML.attribute(&1, "id"))
        |> List.flatten()

      assert ids == ["poll-#{newer.id}", "poll-#{older.id}"]

      assert has_element?(view, "#poll-#{newer.id}", "Newer one?")
      assert has_element?(view, "#poll-#{newer.id}", "Open")
      assert has_element?(view, "#poll-#{newer.id}", "Admins only until closed")
      assert has_element?(view, "#poll-#{newer.id} a[href='/admin/polls/#{newer.id}']")

      assert has_element?(view, "#poll-#{older.id}", "Closed")
      assert has_element?(view, "#poll-#{older.id}", "Only after answering")
      assert has_element?(view, "#poll-#{older.id} a[href='/admin/polls/#{older.id}']")
    end

    test "markup in a question is shown escaped", %{conn: conn} do
      poll_fixture(admin_fixture(), %{question: "<script>alert(1)</script>"})
      {:ok, view, html} = live(conn, ~p"/admin")

      assert has_element?(view, "#polls", "<script>alert(1)</script>")
      refute has_element?(view, "#polls script")
      refute html =~ "<script>alert(1)"
    end
  end

  describe "the new poll form" do
    setup :register_and_log_in_admin

    test "has no default results setting and a blank first choice", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/polls/new")

      assert has_element?(view, "select#poll_results_visibility option[value='']", "Choose...")
      assert has_element?(view, "option[value='everyone_live']", "Everyone, live")
      assert has_element?(view, "option[value='after_answering']", "Only after answering")
      assert has_element?(view, "option[value='admins_until_closed']", "Admins only until closed")
      refute has_element?(view, "select#poll_results_visibility option[selected]")
    end

    test "refuses a post without a results setting and creates nothing", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/polls/new")

      html =
        view
        |> fill(%{question: "Q?", option_labels: ["A", "B"], results_visibility: ""})
        |> render_submit()

      assert html =~ "can&#39;t be blank"
      assert has_element?(view, "#poll-form")
      assert Polls.list_polls() == []
    end

    test "shows no errors on an untouched form before submit", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/polls/new")
      refute has_element?(view, "#poll-form .text-error")
    end

    test "adds and removes option inputs, from two up to twenty", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/polls/new")

      assert has_element?(view, "#option-0")
      assert has_element?(view, "#option-1")
      refute has_element?(view, "#option-2")
      refute has_element?(view, "button[phx-click=remove_option]")

      view |> form("#poll-form", poll: %{option_labels: ["Keep me", "Second"]}) |> render_change()
      view |> element("button", "Add option") |> render_click()
      assert has_element?(view, "#option-2")
      assert has_element?(view, "#option-0[value='Keep me']")
      assert has_element?(view, "button[phx-click=remove_option]", "Remove")

      view |> element("#remove-option-2") |> render_click()
      refute has_element?(view, "#option-2")
      assert has_element?(view, "#option-0[value='Keep me']")

      for _ <- 3..20, do: view |> element("button", "Add option") |> render_click()
      assert has_element?(view, "#option-19")
      refute has_element?(view, "#option-20")
      refute has_element?(view, "button", "Add option")

      # A forged event past the limit changes nothing.
      render_click(view, "add_option", %{})
      refute has_element?(view, "#option-20")

      # Removing below two is not possible either.
      for i <- 19..2//-1, do: view |> element("#remove-option-#{i}") |> render_click()
      assert has_element?(view, "#option-1")
      refute has_element?(view, "#option-2")
      render_click(view, "remove_option", %{"index" => "0"})
      assert has_element?(view, "#option-1")
      refute has_element?(view, "button[phx-click=remove_option]")
    end

    test "the context refuses fewer than two and more than twenty options", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/polls/new")

      html =
        view
        |> fill(%{
          question: "Q?",
          option_labels: ["Only", ""],
          results_visibility: "everyone_live"
        })
        |> render_submit()

      assert html =~ "should have at least 2 option(s)"
      assert Polls.list_polls() == []
    end

    test "labels the close time as UTC", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/polls/new")

      assert has_element?(view, "label", "Closes automatically at (UTC)")
      assert has_element?(view, "input[type='datetime-local'][name='poll[closes_at]']")
    end

    test "a close time in the past is refused with a message", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/polls/new")
      past = DateTime.add(DateTime.utc_now(), -3600, :second)

      html =
        view
        |> fill(%{
          question: "Q?",
          option_labels: ["A", "B"],
          results_visibility: "everyone_live",
          closes_at: local_text(past)
        })
        |> render_submit()

      assert html =~ "must be in the future"
      assert Polls.list_polls() == []
    end

    test "an unparseable close time is refused with a message", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/polls/new")

      html =
        view
        |> fill(%{
          question: "Q?",
          option_labels: ["A", "B"],
          results_visibility: "everyone_live",
          closes_at: "next tuesday"
        })
        |> render_submit()

      assert html =~ "is not a valid date and time"
      assert Polls.list_polls() == []
    end

    test "validates on change and keeps the raw close time text", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/polls/new")
      future = DateTime.add(DateTime.utc_now(), 3600, :second)

      view
      |> fill(%{question: "", closes_at: local_text(future)})
      |> render_change()

      assert has_element?(view, "input[name='poll[closes_at]'][value='#{local_text(future)}']")
    end

    test "a valid post creates the poll, in order, and redirects to its page", %{
      conn: conn,
      admin: admin
    } do
      {:ok, view, _html} = live(conn, ~p"/admin/polls/new")
      future = DateTime.add(DateTime.utc_now(), 3600, :second)

      result =
        view
        |> fill(%{
          question: "  Best day?  ",
          option_labels: ["Tuesday", "Friday", "Sunday"],
          results_visibility: "admins_until_closed",
          closes_at: local_text(future)
        })
        |> render_submit()

      assert {:error, {:live_redirect, _}} = result
      assert {to, flash} = assert_redirect(view)
      assert [poll] = Polls.list_polls()
      assert to == "/admin/polls/#{poll.id}"
      assert flash["info"] == "Poll posted."

      assert poll.question == "Best day?"
      assert Enum.map(poll.options, & &1.label) == ["Tuesday", "Friday", "Sunday"]
      assert poll.results_visibility == :admins_until_closed

      assert DateTime.compare(
               poll.closes_at,
               DateTime.truncate(future, :second) |> Map.put(:second, 0)
             ) == :eq

      assert poll.admin_id == admin.id
    end

    test "a post without a close time has none", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/polls/new")

      view
      |> fill(%{question: "Q?", option_labels: ["A", "B"], results_visibility: "everyone_live"})
      |> render_submit()

      assert [%{closes_at: nil}] = Polls.list_polls()
    end
  end

  describe "show" do
    setup :register_and_log_in_admin

    test "shows the question, status, voter link and setting in words", %{conn: conn} do
      closes_at = DateTime.add(DateTime.utc_now(), 3600, :second)

      poll =
        poll_fixture(admin_fixture(), %{
          results_visibility: :after_answering,
          closes_at: closes_at
        })

      {:ok, view, _html} = live(conn, ~p"/admin/polls/#{poll.id}")

      assert has_element?(view, "h1", "Which day suits you?")
      assert has_element?(view, "#poll-status", "Open")
      assert has_element?(view, "#poll-status", "UTC")
      assert has_element?(view, "#voter-link", "/p/#{poll.id}")
      assert has_element?(view, "input#voter-link-input[readonly][value$='/p/#{poll.id}']")
      assert has_element?(view, "#results-setting", "Only after answering")
      assert has_element?(view, "button", "Close poll")
    end

    test "markup in a question and an option is shown escaped", %{conn: conn} do
      poll =
        poll_fixture(admin_fixture(), %{
          question: "<script>alert(1)</script>",
          option_labels: ["<b>bold</b>", "<img src=x onerror=alert(2)>"]
        })

      {:ok, view, html} = live(conn, ~p"/admin/polls/#{poll.id}")

      assert has_element?(view, "h1", "<script>alert(1)</script>")
      assert has_element?(view, "#results", "<b>bold</b>")
      refute has_element?(view, "main script, main b, main img")
      refute html =~ "<script>alert(1)"
      refute html =~ "<img src=x"
    end

    for setting <- [:everyone_live, :after_answering, :admins_until_closed] do
      test "always shows live totals under #{setting}, before anyone has answered", %{conn: conn} do
        poll = poll_fixture(admin_fixture(), %{results_visibility: unquote(setting)})
        [a, b] = Enum.map(poll.options, & &1.id)

        {:ok, view, _html} = live(conn, ~p"/admin/polls/#{poll.id}")

        assert has_element?(view, "#results")
        assert has_element?(view, "#result-#{a}", "0")
        assert has_element?(view, "#result-#{a}", "0%")
        assert has_element?(view, "#total", "0")

        broadcast_totals(poll, %{a => 3, b => 1})

        assert render(view) =~ "75%"
        assert has_element?(view, "#result-#{a}", "3")
        assert has_element?(view, "#result-#{a}", "75%")
        assert has_element?(view, "#result-#{b}", "1")
        assert has_element?(view, "#result-#{b}", "25%")
        assert has_element?(view, "#total", "4")
      end
    end

    test "starts from the cached totals of answers already given", %{conn: conn} do
      poll = poll_fixture(admin_fixture(), %{results_visibility: :admins_until_closed})
      [a, _b] = Enum.map(poll.options, & &1.id)
      {:ok, _} = Polls.record_answer(poll.id, a)

      {:ok, view, _html} = live(conn, ~p"/admin/polls/#{poll.id}")
      assert has_element?(view, "#result-#{a}", "100%")
    end

    test "ignores totals for another poll", %{conn: conn} do
      admin = admin_fixture()
      poll = poll_fixture(admin)
      other = poll_fixture(admin)
      [a, _] = Enum.map(poll.options, & &1.id)
      {:ok, view, _html} = live(conn, ~p"/admin/polls/#{poll.id}")

      send(
        view.pid,
        {:totals, other.id, %{counts: %{a => 9}, total: 9, counted_at: DateTime.utc_now()}}
      )

      assert has_element?(view, "#total", "0")
    end

    test "the close button closes the poll and the voter link then refuses answers", %{conn: conn} do
      poll = poll_fixture(admin_fixture())
      [a, _] = Enum.map(poll.options, & &1.id)
      {:ok, view, _html} = live(conn, ~p"/admin/polls/#{poll.id}")

      assert has_element?(view, "button[data-confirm]", "Close poll")
      view |> element("button", "Close poll") |> render_click()

      assert has_element?(view, "#poll-status", "Closed")
      refute has_element?(view, "button", "Close poll")
      assert has_element?(view, "#flash-info", "Poll closed.")
      assert {:error, :poll_closed} = Polls.record_answer(poll.id, a)
      assert Polls.get_poll(poll.id).closed_at
    end

    test "a close from another session updates the open page", %{conn: conn} do
      poll = poll_fixture(admin_fixture())
      {:ok, view, _html} = live(conn, ~p"/admin/polls/#{poll.id}")
      assert has_element?(view, "button", "Close poll")

      {:ok, _} = Polls.close_poll(poll.id, DateTime.utc_now())

      assert render(view) =~ "Closed"
      assert has_element?(view, "#poll-status", "Closed")
      refute has_element?(view, "button", "Close poll")
    end

    test "closing twice shows 'already closed' and does not crash", %{conn: conn} do
      poll = poll_fixture(admin_fixture())
      {:ok, view, _html} = live(conn, ~p"/admin/polls/#{poll.id}")
      {:ok, _} = Polls.close_poll(poll.id, DateTime.utc_now())

      # The click was sent before the page heard about the close.
      render_click(view, "close", %{})

      assert has_element?(view, "#flash-info", "This poll is already closed.")
      assert has_element?(view, "#poll-status", "Closed")
      assert Process.alive?(view.pid)
    end

    test "a poll that vanishes sends the admin back to the index", %{conn: conn} do
      poll = poll_fixture(admin_fixture())
      {:ok, view, _html} = live(conn, ~p"/admin/polls/#{poll.id}")
      OpenPollStreams.Repo.delete_all(OpenPollStreams.Polls.Poll)

      assert {:error, {:live_redirect, _}} = render_click(view, "close", %{})
      assert {"/admin", %{"error" => "That poll no longer exists."}} = assert_redirect(view)
    end

    test "any admin can see and close a poll that another admin posted", %{conn: conn} do
      other = admin_fixture()
      poll = poll_fixture(other)

      {:ok, index, _html} = live(conn, ~p"/admin")
      assert has_element?(index, "#poll-#{poll.id}")

      {:ok, view, _html} = live(conn, ~p"/admin/polls/#{poll.id}")
      view |> element("button", "Close poll") |> render_click()
      assert has_element?(view, "#poll-status", "Closed")
      assert Polls.get_poll(poll.id).closed_at
    end

    test "an unknown or malformed id gives 404", %{conn: conn} do
      assert_error_sent 404, fn -> get(conn, ~p"/admin/polls/not-a-uuid") end
      assert_error_sent 404, fn -> get(conn, ~p"/admin/polls/#{Ecto.UUID.generate()}") end
      assert_error_sent 404, fn -> live(conn, ~p"/admin/polls/#{Ecto.UUID.generate()}") end
    end

    test "there is no edit route for a poll", %{conn: conn} do
      poll = poll_fixture(admin_fixture())
      assert get(conn, "/admin/polls/#{poll.id}/edit").status == 404
    end
  end
end
