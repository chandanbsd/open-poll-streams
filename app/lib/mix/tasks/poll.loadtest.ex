if Code.ensure_loaded?(Mint.WebSocket) do
  defmodule Mix.Tasks.Poll.Loadtest do
    @shortdoc "Local load test: many viewers of one poll while answers arrive"

    @moduledoc """
    Holds `--viewers` simulated viewers on the voter page of one poll, posts
    answers to it at `--answers-per-second` for `--duration` seconds, and
    prints how late the totals reached the viewers, how many connected, how many
    updates a viewer got in a second, and the totals the viewers ended on.

        mix poll.loadtest --url http://app:4000 --poll POLL_ID \\
          --viewers 1000 --answers-per-second 20 --duration 60

    Options:

      * `--url` (required): where to connect. Only `localhost`, `127.0.0.1`
        and `app` (the compose service name) are accepted, checked first of
        everything. A hosted URL is refused unless the Software Engineer has set
        `LOADTEST_ALLOW_HOSTED` (standard `load-testing.md`; never set by this
        repository's scripts).
      * `--poll`: the id of an open poll whose results are visible to everyone
        (`everyone_live`).
      * `--viewers`, `--answers-per-second`, `--duration`: as named.
      * `--public-host` (default `localhost`): the host the app is served under
        behind its web server. It is sent as `Host` and as the `Origin`
        (`https://HOST`), with `X-Forwarded-Proto: https`, the way Caddy sends
        them, so `force_ssl` and the websocket origin check see what they see in
        production. Use the release's `PHX_HOST`.
      * `--sample` (default 20): viewers that also read the page, to measure lag
        and the final total.
      * `--ramp` (default 100): viewers started per second.
      * `--settle` (default 3): seconds to wait after the last answer for the
        last totals to arrive.

    The task does not start the application: it asks Mix only for the
    configuration (`app.config`), and starts only the HTTP client's
    applications. The application's Repo would otherwise look for a dev
    database that the loadtest compose service does not have.

    Compiled only where `mint_web_socket` is a dependency (dev and test).
    """

    use Mix.Task

    alias OpenPollStreams.LoadTest.{Answerer, Guard, Report, Viewer}

    @requirements ["app.config"]

    @switches [
      url: :string,
      poll: :string,
      viewers: :integer,
      answers_per_second: :float,
      duration: :integer,
      public_host: :string,
      sample: :integer,
      ramp: :integer,
      settle: :integer
    ]

    @answers_per_worker 25
    @join_grace_ms 60_000

    @impl Mix.Task
    def run(args) do
      {opts, _rest, invalid} = OptionParser.parse(args, strict: @switches)

      # The guard comes first: before the other options are checked, and long
      # before anything touches the network.
      allow_hosted? = guard!(opts[:url])

      config = config!(opts, invalid, allow_hosted?)
      {:ok, _started} = Application.ensure_all_started(:mint)
      execute(config)
    end

    ## Options

    defp guard!(nil), do: Mix.raise("--url is required, for example --url http://app:4000")

    defp guard!(url) do
      case Guard.check(url, System.get_env("LOADTEST_ALLOW_HOSTED")) do
        :local ->
          false

        :hosted_allowed ->
          Mix.shell().error(
            "WARNING: aiming at a hosted target, allowed by LOADTEST_ALLOW_HOSTED"
          )

          true

        {:error, :not_a_url} ->
          Mix.raise("--url #{inspect(url)} is not an http or https URL with a host")

        {:error, :hosted_without_go} ->
          Mix.raise("""
          --url #{inspect(url)} is a hosted target. The load test runs only against this machine
          (localhost, 127.0.0.1 or app). A load test on a hosted server waits for the Software
          Engineer's go (standard load-testing.md): it can cost money, and only they set
          LOADTEST_ALLOW_HOSTED. Nothing was sent.
          """)
      end
    end

    defp config!(opts, invalid, allow_hosted?) do
      if invalid != [] do
        Mix.raise("unknown or malformed option: " <> Enum.map_join(invalid, ", ", &elem(&1, 0)))
      end

      poll =
        case Ecto.UUID.cast(opts[:poll] || "") do
          {:ok, id} -> id
          :error -> Mix.raise("--poll must be the UUID of a poll")
        end

      public_host = opts[:public_host] || "localhost"

      unless String.match?(public_host, ~r/\A[A-Za-z0-9.-]+\z/),
        do: Mix.raise("--public-host must be a plain host name")

      %{
        url: opts[:url],
        allow_hosted?: allow_hosted?,
        poll_id: poll,
        public_host: public_host,
        viewers: positive!(opts, :viewers, "--viewers", nil),
        rate: non_negative!(opts[:answers_per_second], "--answers-per-second"),
        duration: positive!(opts, :duration, "--duration", nil),
        sample: positive!(opts, :sample, "--sample", 20),
        ramp: positive!(opts, :ramp, "--ramp", 100),
        settle: positive!(opts, :settle, "--settle", 3)
      }
    end

    defp positive!(opts, key, name, default) do
      case Keyword.get(opts, key, default) do
        value when is_integer(value) and value >= 1 -> value
        _ -> Mix.raise("#{name} must be a whole number of at least 1")
      end
    end

    defp non_negative!(value, _name) when is_number(value) and value >= 0, do: value
    defp non_negative!(_value, name), do: Mix.raise("#{name} must be a number, 0 or more")

    ## The run

    defp execute(config) do
      t0 = System.monotonic_time(:millisecond)
      shell = Mix.shell()

      shell.info("""
      == load test
      target: #{config.url} as host #{config.public_host} (X-Forwarded-Proto https)
      poll: #{config.poll_id}
      viewers: #{config.viewers} (#{config.sample} sampled), ramp #{config.ramp}/s
      answers: #{config.rate}/s for #{config.duration}s, then #{config.settle}s to settle
      open_poll_streams application running in this process: #{List.keymember?(Application.started_applications(), :open_poll_streams, 0)}
      open files allowed (ulimit -n): #{open_file_limit()}, Erlang port limit: #{:erlang.system_info(:port_limit)}
      """)

      viewers = start_viewers(config, t0)
      {connected, join_failures} = await_joins(config, viewers)
      shell.info("viewers joined: #{length(connected)}, failed: #{map_size_total(join_failures)}")

      log = :ets.new(:loadtest_answers, [:public, :set, write_concurrency: true])
      answers_started = run_answers(config, log, t0)

      shell.info("answers done, settling #{config.settle}s")
      Process.sleep(config.settle * 1000)

      {results, lost} = collect(connected)
      shell.info("")

      Enum.each(
        summarize(config, log, results, lost, join_failures, answers_started),
        &shell.info/1
      )

      # A run that measured nothing must not look like a pass.
      cond do
        connected == [] ->
          Mix.raise("no viewer joined, so the run measured nothing")

        config.rate > 0 and answers_started == 0 ->
          Mix.raise("no answer worker started, so the run posted no answers")

        true ->
          :ok
      end
    end

    defp open_file_limit do
      case System.cmd("sh", ["-c", "ulimit -n"], stderr_to_stdout: true) do
        {limit, 0} -> String.trim(limit)
        _ -> "unknown"
      end
    rescue
      _ -> "unknown"
    end

    # Starts the viewers, `ramp` a second, and returns how many.
    defp start_viewers(config, t0) do
      step = max(div(config.ramp, 10), 1)
      sample_every = max(div(config.viewers, config.sample), 1)

      1..config.viewers
      |> Enum.chunk_every(step)
      |> Enum.each(fn ids ->
        for id <- ids do
          Viewer.start(%{
            id: id,
            url: config.url,
            poll_id: config.poll_id,
            public_host: config.public_host,
            runner: self(),
            t0: t0,
            sampled?:
              rem(id - 1, sample_every) == 0 and div(id - 1, sample_every) < config.sample,
            allow_hosted?: config.allow_hosted?
          })
        end

        Process.sleep(div(1000 * step, config.ramp))
      end)

      config.viewers
    end

    # Waits until every viewer has said it joined or failed, or the grace
    # period is over. A viewer that said nothing counts as a failure.
    defp await_joins(config, viewers) do
      now = System.monotonic_time(:millisecond)
      deadline = now + @join_grace_ms + div(viewers * 1000, config.ramp)
      {joined, failures, pending} = collect_joins(viewers, deadline, [], %{}, now)

      timed_out = if pending > 0, do: %{"no answer within the join period" => pending}, else: %{}
      {joined, Map.merge(failures, timed_out)}
    end

    defp collect_joins(0, _deadline, joined, failures, _last_print), do: {joined, failures, 0}

    defp collect_joins(pending, deadline, joined, failures, last_print) do
      now = System.monotonic_time(:millisecond)

      cond do
        now >= deadline ->
          {joined, failures, pending}

        now - last_print >= 5000 ->
          Mix.shell().info(
            "  joined #{length(joined)}, failed #{map_size_total(failures)}, waiting #{pending}"
          )

          collect_joins(pending, deadline, joined, failures, now)

        true ->
          receive do
            {:viewer_joined, _id, pid} ->
              collect_joins(pending - 1, deadline, [pid | joined], failures, last_print)

            {:viewer_failed, _id, reason} ->
              collect_joins(
                pending - 1,
                deadline,
                joined,
                Map.update(failures, reason, 1, &(&1 + 1)),
                last_print
              )
          after
            100 -> collect_joins(pending, deadline, joined, failures, last_print)
          end
      end
    end

    defp update_gaps(results) do
      gaps = Enum.flat_map(results, &Report.gaps(&1.updates))

      %{
        count: length(gaps),
        min: Enum.min(gaps, fn -> nil end),
        max: Enum.max(gaps, fn -> nil end),
        short: Enum.count(gaps, &(&1 < 500))
      }
    end

    defp map_size_total(reasons), do: reasons |> Map.values() |> Enum.sum()

    # Starts the answer workers and returns how many started. Without answers
    # (a rate of 0) the run just waits for the duration.
    defp run_answers(%{rate: rate, duration: duration}, _log, _t0) when rate == 0 do
      Process.sleep(duration * 1000)
      0
    end

    defp run_answers(config, log, t0) do
      workers = ceil(config.rate / @answers_per_worker)
      counter = :atomics.new(1, signed: false)

      pids =
        for _ <- 1..workers do
          Answerer.start(%{
            url: config.url,
            poll_id: config.poll_id,
            public_host: config.public_host,
            rate: config.rate / workers,
            t0: t0,
            counter: counter,
            log: log,
            runner: self(),
            allow_hosted?: config.allow_hosted?
          })
        end

      ready = await_workers(pids, :answerer_ready)
      stop_at = System.monotonic_time(:millisecond) + config.duration * 1000
      Enum.each(ready, &send(&1, {:go, stop_at}))

      Mix.shell().info("answering with #{length(ready)} of #{workers} worker(s)")
      await_workers(ready, :answerer_done, 30_000 + config.duration * 1000)
      length(ready)
    end

    # Waits for `{tag, pid}` from every worker in `pids`; a worker that failed
    # to start is reported and dropped.
    defp await_workers(pids, tag, timeout \\ 60_000) do
      deadline = System.monotonic_time(:millisecond) + timeout
      do_await(MapSet.new(pids), tag, deadline, [])
    end

    defp do_await(waiting, tag, deadline, seen) do
      wait = max(deadline - System.monotonic_time(:millisecond), 0)

      if MapSet.size(waiting) == 0 do
        seen
      else
        receive do
          {^tag, pid} ->
            do_await(MapSet.delete(waiting, pid), tag, deadline, [pid | seen])

          {:answerer_failed, pid, reason} ->
            Mix.shell().error("answerer failed: #{reason}")
            do_await(MapSet.delete(waiting, pid), tag, deadline, seen)
        after
          wait -> seen
        end
      end
    end

    # Asks every joined viewer for its result and waits for them.
    defp collect(pids) do
      tag = make_ref()
      Enum.each(pids, &send(&1, {:report, self(), tag}))
      do_collect(length(pids), tag, System.monotonic_time(:millisecond) + 60_000, [], %{})
    end

    defp do_collect(0, _tag, _deadline, results, lost), do: {results, lost}

    defp do_collect(pending, tag, deadline, results, lost) do
      wait = max(deadline - System.monotonic_time(:millisecond), 0)

      receive do
        {:viewer_result, ^tag, result} ->
          do_collect(pending - 1, tag, deadline, [result | results], lost)

        {:viewer_failed, _id, reason} ->
          do_collect(pending - 1, tag, deadline, results, Map.update(lost, reason, 1, &(&1 + 1)))
      after
        wait -> {results, Map.put(lost, "no report within 60 s", pending)}
      end
    end

    ## The report

    defp summarize(config, log, results, lost, join_failures, workers) do
      entries = :ets.tab2list(log)
      answers = for {n, ms} when is_integer(n) <- entries, do: {n, ms}
      failures = for {{:failure, reason}, count} <- entries, into: %{}, do: {reason, count}

      sampled = Enum.filter(results, & &1.sampled?)
      per_viewer_lags = Enum.map(sampled, &Report.lags(answers, &1.timeline))
      all_lags = Enum.flat_map(per_viewer_lags, & &1.lags)
      missing = per_viewer_lags |> Enum.map(& &1.missing) |> Enum.sum()

      update_counts = results |> Enum.map(&length(&1.updates)) |> Enum.sort()

      summary = %{
        viewers: config.viewers,
        connected: length(results) + map_size_total(lost),
        join_failures: join_failures,
        dropped:
          results
          |> Enum.flat_map(&List.wrap(&1.dropped))
          |> Enum.frequencies()
          |> Map.merge(lost),
        answers_ok: length(answers),
        answers_failed: map_size_total(failures),
        answer_failures: failures,
        sampled: length(sampled),
        lag_ms: Report.percentiles(all_lags, [50, 95, 99]),
        lag_missing: missing,
        max_updates_in_one_second:
          results |> Enum.map(&Report.max_in_one_second(&1.updates)) |> Enum.max(fn -> 0 end),
        update_gaps: update_gaps(results),
        heartbeats: %{
          sent: results |> Enum.map(& &1.heartbeats.sent) |> Enum.sum(),
          acked: results |> Enum.map(& &1.heartbeats.acked) |> Enum.sum()
        },
        updates_per_viewer: %{
          min: List.first(update_counts),
          median: Enum.at(update_counts, div(length(update_counts), 2)),
          max: List.last(update_counts)
        },
        final_totals:
          sampled |> Enum.map(& &1.final_total) |> Enum.reject(&is_nil/1) |> Enum.frequencies()
      }

      Report.format(summary) ++
        [
          "answer workers: #{workers}, achieved #{Float.round(length(answers) / config.duration, 1)} answers/s " <>
            "(asked for #{config.rate}/s)",
          "note: viewers, answers and the app share one machine, so these numbers are a floor on trouble, not a release gate"
        ]
    end
  end
end
