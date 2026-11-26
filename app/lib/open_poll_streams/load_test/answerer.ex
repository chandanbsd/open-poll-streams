# The load test's answer generator: posts answers at a set rate.
if Code.ensure_loaded?(Mint.WebSocket) do
  defmodule OpenPollStreams.LoadTest.Answerer do
    @moduledoc """
    One worker of the answer generator: it fetches the voter page once, for a
    session cookie, a CSRF token and the option ids, and then posts the answer
    form `/p/:id/answer` at its rate, over one keep-alive connection, rotating
    through the options. Every submission counts (spec decision D1), so the
    worker never stops itself for answering twice.

    A post is a success when the status is 2xx or 3xx (the app answers 302 and
    redirects back to the poll; the worker does not follow it). Each success is
    numbered in the order the responses arrive, from one counter shared by all
    workers, and its time is written to an ETS table: the Nth success was saved
    by then, so a viewer's total should reach N. Every other outcome is counted
    by reason.

    Compiled only where `mint_web_socket` is a dependency (dev and test); see
    `OpenPollStreams.LoadTest.Viewer`.
    """

    alias OpenPollStreams.LoadTest.Http

    @doc """
    Reads the answer form of a voter page: the CSRF token of the form and the
    values of the option radio buttons. `:error` if either is missing (a closed
    poll shows no form).
    """
    @spec form_values(String.t()) :: {:ok, %{csrf: String.t(), options: [String.t()]}} | :error
    def form_values(html) when is_binary(html) do
      options =
        ~r/<input\s[^>]*\bname="option_id"[^>]*>/s
        |> Regex.scan(html)
        |> Enum.flat_map(fn [tag] -> value_of(tag) end)

      csrf =
        case Regex.run(~r/<input\s[^>]*\bname="_csrf_token"[^>]*>/s, html) do
          [tag] -> value_of(tag)
          nil -> []
        end

      case {csrf, options} do
        {[csrf], [_ | _]} -> {:ok, %{csrf: csrf, options: options}}
        _ -> :error
      end
    end

    defp value_of(tag) do
      case Regex.run(~r/\svalue="([^"]*)"/, tag) do
        [_, value] -> [String.replace(value, "&amp;", "&")]
        nil -> []
      end
    end

    @doc """
    Starts a worker. `opts` holds `:url`, `:poll_id`, `:public_host`, `:rate`
    (answers per second for this worker), `:t0` (the run's start, monotonic
    milliseconds), `:counter` (an `:atomics` reference shared by the workers),
    `:log` (a public ETS table: `{n, ms}` for each success,
    `{{:failure, reason}, count}` for the rest), `:runner` and `:allow_hosted?`.

    The worker fetches the page, tells the runner `{:answerer_ready, pid}` and
    waits for `{:go, stop_at}` (monotonic milliseconds), so that all workers
    start together. It ends with `{:answerer_done, pid}`.
    """
    @spec start(map) :: pid
    def start(opts), do: spawn(fn -> run(opts) end)

    defp run(opts) do
      case prepare(opts) do
        {:ok, state} ->
          send(opts.runner, {:answerer_ready, self()})

          receive do
            {:go, stop_at} ->
              state = %{state | opts: Map.put(opts, :stop_at, stop_at)}
              post_loop(Map.put(state, :next_at, System.monotonic_time(:millisecond)), 0)
              send(opts.runner, {:answerer_done, self()})
          end

        {:error, reason} ->
          send(opts.runner, {:answerer_failed, self(), reason})
      end
    rescue
      exception ->
        send(opts.runner, {:answerer_failed, self(), "crashed: " <> Exception.message(exception)})
    end

    defp prepare(opts) do
      path = "/p/" <> opts.poll_id

      with {:ok, conn} <- Http.connect(opts.url, allow_hosted: opts.allow_hosted?),
           {:ok, conn, page} <- fetch_page(conn, path, opts),
           {:ok, form} <- form_or_error(page.body) do
        {:ok,
         %{
           opts: opts,
           conn: conn,
           path: path,
           jar: Http.put_cookies(%{}, page.headers),
           csrf: form.csrf,
           options: form.options
         }}
      else
        {:error, reason} -> {:error, "answerer could not start: #{inspect(reason)}"}
      end
    end

    defp fetch_page(conn, path, opts) do
      case Http.request(conn, "GET", path, base_headers(opts, %{})) do
        {:ok, conn, %{status: 200} = page} -> {:ok, conn, page}
        {:ok, _conn, %{status: status}} -> {:error, "page status #{status}"}
        {:error, _conn, reason} -> {:error, reason}
      end
    end

    defp form_or_error(body) do
      case form_values(body) do
        {:ok, form} -> {:ok, form}
        :error -> {:error, "the page has no answer form (is the poll open?)"}
      end
    end

    defp base_headers(opts, jar) do
      [
        {"host", opts.public_host},
        {"x-forwarded-proto", "https"},
        {"user-agent", "open-poll-streams-loadtest"},
        {"accept", "text/html"}
      ] ++ cookie(jar)
    end

    defp cookie(jar) do
      case Http.cookie_header(jar) do
        nil -> []
        header -> [{"cookie", header}]
      end
    end

    defp post_loop(state, count) do
      opts = state.opts
      now = System.monotonic_time(:millisecond)

      if now >= opts.stop_at do
        :ok
      else
        # Absolute schedule, so the rate does not drift with the response time;
        # a stall is made up for by at most one second of catch-up.
        state = %{state | next_at: max(state.next_at, now - 1000)}
        if state.next_at > now, do: Process.sleep(round(state.next_at - now))

        option = Enum.at(state.options, rem(count, length(state.options)))
        state = post(state, option)
        post_loop(%{state | next_at: state.next_at + 1000 / opts.rate}, count + 1)
      end
    end

    defp post(state, option) do
      opts = state.opts
      body = Http.form_body([{"_csrf_token", state.csrf}, {"option_id", option}])

      headers =
        base_headers(opts, state.jar) ++
          [
            {"content-type", "application/x-www-form-urlencoded"},
            {"origin", "https://#{opts.public_host}"},
            {"referer", "https://#{opts.public_host}#{state.path}"}
          ]

      case Http.request(state.conn, "POST", state.path <> "/answer", headers, body) do
        {:ok, conn, %{status: status, headers: response_headers}} ->
          if status in 200..399,
            do: record_success(opts),
            else: record_failure(opts, "status #{status}")

          %{state | conn: conn, jar: Http.put_cookies(state.jar, response_headers)}

        {:error, _conn, reason} ->
          record_failure(opts, "request failed: #{inspect(reason)}")
          reconnect(state)
      end
    end

    defp record_success(opts) do
      n = :atomics.add_get(opts.counter, 1, 1)
      :ets.insert(opts.log, {n, System.monotonic_time(:millisecond) - opts.t0})
    end

    defp record_failure(opts, reason),
      do: :ets.update_counter(opts.log, {:failure, reason}, 1, {{:failure, reason}, 0})

    # A lost connection is replaced; the session and token stay valid.
    defp reconnect(state) do
      case Http.connect(state.opts.url, allow_hosted: state.opts.allow_hosted?) do
        {:ok, conn} ->
          %{state | conn: conn}

        {:error, reason} ->
          record_failure(state.opts, "reconnect failed: #{inspect(reason)}")
          Process.sleep(200)
          state
      end
    end
  end
end
