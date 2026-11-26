# Tests of the load test against a real socket.
defmodule OpenPollStreams.LoadTest.RunTest do
  # The tool against the real endpoint over a real socket: a viewer joins the
  # LiveView through the websocket, an answer worker posts the real form, and
  # the totals the viewer reads must match what is stored. This is the check
  # that the join frame and the diff handling are right, before the stack runs.
  #
  # The endpoint is served by Bandit on a free port for this test only (the test
  # configuration has `server: false`). async: false: the LiveView, the Tally
  # and the answer requests all use the test's shared sandbox connection.
  use OpenPollStreamsWeb.ConnCase, async: false

  import OpenPollStreams.AccountsFixtures
  import OpenPollStreams.PollsFixtures

  alias OpenPollStreams.LoadTest.{Answerer, Report, Viewer}
  alias OpenPollStreams.{Polls, Tally}

  setup do
    poll = poll_fixture(admin_fixture())

    server =
      start_supervised!({Bandit, plug: OpenPollStreamsWeb.Endpoint, ip: :loopback, port: 0})

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

    %{poll: poll, url: "http://localhost:#{port}", t0: System.monotonic_time(:millisecond)}
  end

  defp start_viewer(url, poll, t0, extra \\ %{}) do
    opts =
      Map.merge(
        %{
          id: 1,
          url: url,
          poll_id: poll.id,
          public_host: "localhost",
          runner: self(),
          t0: t0,
          sampled?: true,
          allow_hosted?: false
        },
        extra
      )

    viewer = Viewer.start(opts)
    on_exit(fn -> Process.exit(viewer, :kill) end)
    viewer
  end

  defp start_answerer(url, poll, t0, log) do
    Answerer.start(%{
      url: url,
      poll_id: poll.id,
      public_host: "localhost",
      rate: 50.0,
      t0: t0,
      counter: :atomics.new(1, signed: false),
      log: log,
      runner: self(),
      allow_hosted?: false
    })
  end

  defp stored_total(poll), do: poll.id |> Polls.count_answers() |> Map.values() |> Enum.sum()

  # The viewer's own view of the run so far, without ending it, asked again until
  # `done.(result)` holds. The totals travel through the Tally, the LiveView and
  # the socket, so they arrive a moment after the answers are stored.
  defp peek_until(viewer, done, deadline \\ System.monotonic_time(:millisecond) + 5_000) do
    tag = make_ref()
    send(viewer, {:peek, self(), tag})
    assert_receive {:viewer_peek, ^tag, result}, 5_000

    cond do
      done.(result) ->
        result

      System.monotonic_time(:millisecond) > deadline ->
        flunk("the viewer never showed what was expected, it has: #{inspect(result)}")

      true ->
        Process.sleep(10)
        peek_until(viewer, done, deadline)
    end
  end

  describe "a viewer" do
    test "joins the real LiveView and shows the total after each update", %{
      poll: poll,
      url: url,
      t0: t0
    } do
      viewer = start_viewer(url, poll, t0)
      assert_receive {:viewer_joined, 1, ^viewer}, 10_000

      for _ <- 1..3, do: {:ok, _answer} = Polls.record_answer(poll.id, hd(poll.options).id)
      Tally.flush()

      result = peek_until(viewer, &(&1.final_total == 3))

      assert result.sampled?
      assert result.dropped == nil
      assert length(result.updates) >= 1
      assert {_at, 3} = List.last(result.timeline)
      # The join itself showed the cached total of an empty poll.
      assert {_at, 0} = hd(result.timeline)
    end

    test "an unsampled viewer counts updates and reads no total", %{poll: poll, url: url, t0: t0} do
      viewer = start_viewer(url, poll, t0, %{sampled?: false})
      assert_receive {:viewer_joined, 1, ^viewer}, 10_000

      {:ok, _answer} = Polls.record_answer(poll.id, hd(poll.options).id)
      Tally.flush()

      result = peek_until(viewer, &(length(&1.updates) >= 1))

      assert result.final_total == nil
      assert result.timeline == []
    end

    test "sends heartbeats on the phoenix topic and the server acknowledges them", %{
      poll: poll,
      url: url,
      t0: t0
    } do
      viewer = start_viewer(url, poll, t0, %{heartbeat_ms: 20})
      assert_receive {:viewer_joined, 1, ^viewer}, 10_000

      result = peek_until(viewer, &(&1.heartbeats.acked >= 3))

      assert result.heartbeats.sent >= result.heartbeats.acked
      assert result.dropped == nil
    end

    test "answers its report once, with the sorted updates, and goes away", %{
      poll: poll,
      url: url,
      t0: t0
    } do
      viewer = start_viewer(url, poll, t0)
      assert_receive {:viewer_joined, 1, ^viewer}, 10_000
      ref = Process.monitor(viewer)

      tag = make_ref()
      send(viewer, {:report, self(), tag})

      assert_receive {:viewer_result, ^tag, %{id: 1, updates: updates}}, 5_000
      assert updates == Enum.sort(updates)
      assert_receive {:DOWN, ^ref, :process, ^viewer, :normal}, 5_000
    end

    test "reports why it could not join: an unknown poll", %{url: url, t0: t0} do
      start_viewer(url, %{id: Ecto.UUID.generate()}, t0)

      assert_receive {:viewer_failed, 1, "page status 404"}, 10_000
    end

    @tag :capture_log
    test "reports why it could not join: an origin the endpoint refuses", %{
      poll: poll,
      url: url,
      t0: t0
    } do
      # The endpoint's url host is localhost, and it checks the Origin of a socket.
      start_viewer(url, poll, t0, %{public_host: "not-the-app.example"})

      assert_receive {:viewer_failed, 1, "upgrade status 403"}, 10_000
    end

    test "reports a connection that is refused", %{poll: poll, t0: t0} do
      {:ok, listener} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
      {:ok, port} = :inet.port(listener)
      :gen_tcp.close(listener)

      start_viewer("http://localhost:#{port}", poll, t0)

      assert_receive {:viewer_failed, 1, "connect failed: transport :econnrefused"}, 10_000
    end

    test "refuses a hosted URL itself, before opening a socket", %{poll: poll, t0: t0} do
      start_viewer("https://example.com", poll, t0)

      assert_receive {:viewer_failed, 1, "connect failed: :hosted_refused"}, 10_000
    end
  end

  describe "an answer worker with a viewer" do
    test "every success is stored, and the viewer's final total equals the stored count", %{
      poll: poll,
      url: url,
      t0: t0
    } do
      viewer = start_viewer(url, poll, t0)
      assert_receive {:viewer_joined, 1, ^viewer}, 10_000

      log = :ets.new(:test_answers, [:public, :set])
      worker = start_answerer(url, poll, t0, log)

      assert_receive {:answerer_ready, ^worker}, 10_000
      send(worker, {:go, System.monotonic_time(:millisecond) + 600})
      assert_receive {:answerer_done, ^worker}, 10_000

      answers = for {n, ms} when is_integer(n) <- :ets.tab2list(log), do: {n, ms}
      failures = for {{:failure, reason}, count} <- :ets.tab2list(log), do: {reason, count}
      count = length(answers)

      assert failures == []
      assert count >= 5
      assert answers |> Enum.map(&elem(&1, 0)) |> Enum.sort() == Enum.to_list(1..count)
      assert stored_total(poll) == count

      Tally.flush()
      result = peek_until(viewer, &(&1.final_total == count))

      assert %{lags: lags, missing: 0} = Report.lags(answers, result.timeline)
      assert length(lags) == count
    end

    test "a post to a poll that has closed is redirected and stores nothing", %{
      poll: poll,
      url: url,
      t0: t0
    } do
      log = :ets.new(:test_closed, [:public, :set])
      worker = start_answerer(url, poll, t0, log)
      assert_receive {:answerer_ready, ^worker}, 10_000

      # The worker has read the open page; the poll closes before its first post.
      {:ok, _closed} = Polls.close_poll(poll.id, DateTime.utc_now())
      send(worker, {:go, System.monotonic_time(:millisecond) + 300})
      assert_receive {:answerer_done, ^worker}, 10_000

      # The app answers a refused post with a redirect and a message, so the
      # status looks like a success. The stored count is what tells.
      assert stored_total(poll) == 0
      assert :ets.info(log, :size) > 0
    end

    test "a worker whose poll shows no form says so and ends", %{poll: poll, url: url, t0: t0} do
      {:ok, _closed} = Polls.close_poll(poll.id, DateTime.utc_now())
      worker = start_answerer(url, poll, t0, :ets.new(:test_noform, [:public, :set]))

      assert_receive {:answerer_failed, ^worker, reason}, 10_000
      assert reason =~ "no answer form"
    end
  end

  describe "the whole task" do
    alias Mix.Tasks.Poll.Loadtest

    setup do
      Mix.shell(Mix.Shell.Process)
      on_exit(fn -> Mix.shell(Mix.Shell.IO) end)
      :ok
    end

    defp task_output(acc \\ []) do
      receive do
        {:mix_shell, _level, [line]} -> task_output([line | acc])
      after
        0 -> acc |> Enum.reverse() |> Enum.join("\n")
      end
    end

    defp args(url, poll, extra) do
      ~w(--url #{url} --poll #{poll.id} --viewers 3 --answers-per-second 10 --duration 2 --settle 1) ++
        extra
    end

    test "joins the viewers, posts the answers and reports totals equal to the stored count", %{
      poll: poll,
      url: url
    } do
      Loadtest.run(args(url, poll, []))
      output = task_output()
      stored = stored_total(poll)

      assert stored >= 10
      assert output =~ "viewers requested: 3"
      assert output =~ "connected: 3"
      assert output =~ "join failures: 0"
      assert output =~ "answers posted ok: #{stored}"
      assert output =~ "answers failed (not 2xx/3xx): 0"

      # The test endpoint counts every 10 ms, so updates here are far closer
      # than a second and the pace verdict is FAIL; what is checked is that the
      # report's verdict agrees with its own numbers, whatever the timing.
      [_, verdict] = Regex.run(~r/^update pace: (PASS|FAIL|n\/a)/m, output)

      [_, shortest] =
        Regex.run(~r/shortest gap between a viewer's consecutive updates: (\d+) ms/, output)

      [_, short, viewers] =
        Regex.run(~r/viewers with a gap shorter than 900 ms: (\d+) of (\d+)/, output)

      assert viewers == "3"
      assert String.to_integer(short) <= 3
      assert verdict == if(short == "0", do: "PASS", else: "FAIL")
      assert String.to_integer(shortest) < 900 == (short != "0")
      refute output =~ "any one second"
      assert output =~ "#{stored} (3 viewers)"
      assert output =~ "a floor on trouble"
    end

    test "fails after reporting when no answer worker could start (a poll that shows no form)", %{
      poll: poll,
      url: url
    } do
      {:ok, _closed} = Polls.close_poll(poll.id, DateTime.utc_now())

      error = assert_raise Mix.Error, fn -> Loadtest.run(args(url, poll, [])) end

      assert error.message =~ "no answer worker started"
      assert task_output() =~ "viewers requested: 3"
    end

    test "fails after reporting when no viewer could join", %{poll: poll, url: url} do
      other = %{poll | id: Ecto.UUID.generate()}

      error =
        assert_raise Mix.Error, fn ->
          Loadtest.run(args(url, other, ~w(--answers-per-second 0)))
        end

      assert error.message =~ "no viewer joined"
      assert task_output() =~ "page status 404: 3"
    end
  end
end
