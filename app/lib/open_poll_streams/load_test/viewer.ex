# One simulated viewer: joins a poll page over a websocket and records the updates it gets.
if Code.ensure_loaded?(Mint.WebSocket) do
  defmodule OpenPollStreams.LoadTest.Viewer do
    @moduledoc """
    One simulated viewer of a poll: it does what a browser does for the voter
    page `/p/:id`, and records when each totals update arrives.

    The steps are read from the JavaScript clients shipped in `deps/`:
    `phoenix_live_view/assets/js/phoenix_live_view/view.ts` (the channel topic,
    the join payload, `connectParams`, `onJoin`, the `diff` handler),
    `live_socket.ts` (the socket parameters) and `rendered.js`, and
    `phoenix/assets/js/phoenix/` (`socket.js` for the URL, `vsn` and heartbeat,
    `serializer.js` for the V2 array format, `constants.js` for the event names):

      1. `GET /p/:id` over HTTP, keeping the session cookie;
      2. `join_params/1` reads the page's `data-phx-session`, `data-phx-static`
         and main view `id`, and the CSRF token of the `csrf-token` meta tag;
      3. a websocket upgrade to `/live/websocket?_csrf_token=...&vsn=2.0.0`
         with the cookie (the endpoint's `connect_info` reads the session from
         it) and an `Origin` (the endpoint checks it);
      4. the join on topic `lv:<id>`, event `phx_join`, payload from
         `join_payload/2`, in the V2 serializer's array
         `[join_ref, ref, topic, event, payload]`;
      5. every 30 seconds a `heartbeat` push on topic `phoenix`;
      6. every `diff` push is a totals update (this poll's page is only ever
         changed by the totals and by closing).

    A sampled viewer also keeps the page (`Rendered`) and reads the total the
    page shows after each update, so the run can measure the lag and compare
    the final total with the stored count. Other viewers only count updates.

    The process talks to the task that started it with plain messages:
    `{:viewer_joined, id, pid}` or `{:viewer_failed, id, reason}`, and, when asked
    with `{:report, from, tag}`, `{:viewer_result, tag, result}`, after which it
    closes its socket and ends.

    Compiled only where `mint_web_socket` is a dependency (dev and test), so
    the production release holds no load-test code that needs it. The pure
    modules `Guard`, `Report` and `Rendered` have no such need and always
    compile.
    """

    alias OpenPollStreams.LoadTest.{Http, Rendered}

    # The Phoenix JavaScript client's default (socket.js heartbeatIntervalMs).
    @heartbeat_ms 30_000
    @join_timeout_ms 30_000
    @join_ref "1"

    ## Pure functions of the protocol

    @doc """
    Reads the values the LiveView client needs to join from a voter page: the
    session and static tokens and the id of the main view, and the CSRF token.
    `:error` when the page lacks any of them (a 404 page, for one).
    """
    @spec join_params(String.t()) ::
            {:ok, %{session: String.t(), static: String.t(), id: String.t(), csrf: String.t()}}
            | :error
    def join_params(html) when is_binary(html) do
      with [main] <- Regex.run(~r/<[a-zA-Z][^>]*\sdata-phx-main(?=[\s=\/>])[^>]*>/s, html),
           {:ok, session} <- attribute(main, "data-phx-session"),
           {:ok, static} <- attribute(main, "data-phx-static"),
           {:ok, id} <- attribute(main, "id"),
           [meta] <- Regex.run(~r/<meta\s[^>]*\bname="csrf-token"[^>]*>/s, html),
           {:ok, csrf} <- attribute(meta, "content") do
        {:ok, %{session: session, static: static, id: id, csrf: csrf}}
      else
        _ -> :error
      end
    end

    defp attribute(tag, name) do
      case Regex.run(~r/\s#{Regex.escape(name)}="([^"]*)"/s, tag) do
        [_, value] -> {:ok, unescape(value)}
        _ -> :error
      end
    end

    @entities %{
      "amp" => "&",
      "quot" => "\"",
      "lt" => "<",
      "gt" => ">",
      "#39" => "'",
      "#x27" => "'"
    }
    defp unescape(value) do
      Regex.replace(~r/&(amp|quot|lt|gt|#39|#x27);/, value, fn _, entity ->
        Map.fetch!(@entities, entity)
      end)
    end

    @doc """
    The join payload the LiveView client sends (`view.ts`, the `channel(...)`
    params): the page URL, the connect params (`_csrf_token` from the client's
    socket params, `_mounts` and `_mount_attempts` from `connectParams`), the
    session and static tokens (an empty static is sent as null), and `sticky`.
    `redirect`, `flash` and `_live_referer` are left out, as the client leaves
    them out on a first page load, and `_track_static` is left out because it
    only lets the server ask a browser with stale assets to reload.
    """
    @spec join_payload(map, String.t()) :: map
    def join_payload(%{session: session, static: static, csrf: csrf}, page_url) do
      %{
        "url" => page_url,
        "params" => %{"_csrf_token" => csrf, "_mounts" => 0, "_mount_attempts" => 0},
        "session" => session,
        "static" => if(static == "", do: nil, else: static),
        "sticky" => false
      }
    end

    @doc "The channel topic of the main view: `lv:` and its id."
    @spec topic(%{id: String.t()}) :: String.t()
    def topic(%{id: id}), do: "lv:" <> id

    @doc "A frame in the V2 serializer's format: `[join_ref, ref, topic, event, payload]` as JSON."
    @spec encode(String.t() | nil, String.t() | nil, String.t(), String.t(), term) :: String.t()
    def encode(join_ref, ref, topic, event, payload),
      do: Jason.encode!([join_ref, ref, topic, event, payload])

    @doc "The heartbeat push of the Phoenix socket: topic `phoenix`, event `heartbeat`, no join ref."
    @spec heartbeat(String.t()) :: String.t()
    def heartbeat(ref), do: encode(nil, ref, "phoenix", "heartbeat", %{})

    @doc "Reads a V2 text frame."
    @spec decode(String.t()) ::
            {:ok, %{join_ref: term, ref: term, topic: term, event: term, payload: term}} | :error
    def decode(text) do
      case Jason.decode(text) do
        {:ok, [join_ref, ref, topic, event, payload]} ->
          {:ok, %{join_ref: join_ref, ref: ref, topic: topic, event: event, payload: payload}}

        _ ->
          :error
      end
    end

    @doc "The number on the page's `Total answers: N` line, or `nil` if the page shows none."
    @spec total_answers(iodata) :: non_neg_integer | nil
    def total_answers(text) do
      case Regex.run(~r/Total answers:\s*(\d+)/, IO.iodata_to_binary(text)) do
        [_, number] -> String.to_integer(number)
        nil -> nil
      end
    end

    ## The viewer process

    @doc """
    Starts a viewer. `opts` holds `:id`, `:url` (what to connect to, like
    `http://app:4000`), `:poll_id`, `:public_host` (the Host and Origin the
    app sees behind its web server), `:runner` (the pid to report to), `:t0`
    (the run's start, in monotonic milliseconds), `:sampled?`, `:allow_hosted?`
    and, optionally, `:heartbeat_ms` (30 seconds, the JavaScript client's
    default).
    """
    @spec start(map) :: pid
    def start(opts), do: spawn(fn -> run(opts) end)

    defp heartbeat_ms(opts), do: Map.get(opts, :heartbeat_ms, @heartbeat_ms)

    defp run(opts) do
      case join(opts) do
        {:ok, state} ->
          send(opts.runner, {:viewer_joined, opts.id, self()})
          Process.send_after(self(), :heartbeat, heartbeat_ms(opts))
          loop(state)

        {:error, reason} ->
          send(opts.runner, {:viewer_failed, opts.id, reason})
      end
    rescue
      exception ->
        send(opts.runner, {:viewer_failed, opts.id, "crashed: " <> Exception.message(exception)})
    catch
      kind, reason ->
        send(opts.runner, {:viewer_failed, opts.id, "crashed: #{kind} #{inspect(reason)}"})
    end

    defp join(opts) do
      path = "/p/" <> opts.poll_id

      with {:ok, conn} <- connect(opts),
           {:ok, conn, page} <- get_page(conn, path, opts),
           {:ok, params} <- page_params(page),
           {:ok, conn, ref, websocket} <- upgrade(conn, params, opts),
           {:ok, conn} <- Mint.HTTP.set_mode(conn, :active) |> tag_error(:set_mode) do
        state = %{
          opts: opts,
          conn: conn,
          ref: ref,
          websocket: websocket,
          topic: topic(params),
          next_ref: 2,
          tree: nil,
          updates: [],
          timeline: [],
          dropped: nil,
          heartbeats_sent: 0,
          heartbeats_acked: 0
        }

        page_url = "https://#{opts.public_host}#{path}"

        join =
          encode(@join_ref, @join_ref, state.topic, "phx_join", join_payload(params, page_url))

        state
        |> send_text(join)
        |> await_join(System.monotonic_time(:millisecond) + @join_timeout_ms)
      end
    end

    defp connect(opts) do
      case Http.connect(opts.url, allow_hosted: opts.allow_hosted?) do
        {:ok, conn} -> {:ok, conn}
        {:error, reason} -> {:error, "connect failed: #{describe(reason)}"}
      end
    end

    defp get_page(conn, path, opts) do
      headers = [
        {"host", opts.public_host},
        {"x-forwarded-proto", "https"},
        {"accept", "text/html"},
        {"user-agent", "open-poll-streams-loadtest"}
      ]

      case Http.request(conn, "GET", path, headers) do
        {:ok, conn, %{status: 200} = page} -> {:ok, conn, page}
        {:ok, _conn, %{status: status}} -> {:error, "page status #{status}"}
        {:error, _conn, reason} -> {:error, "page request failed: #{describe(reason)}"}
      end
    end

    defp page_params(page) do
      case join_params(page.body) do
        {:ok, params} ->
          {:ok,
           Map.put(
             params,
             :cookie,
             page.headers |> then(&Http.put_cookies(%{}, &1)) |> Http.cookie_header()
           )}

        :error ->
          {:error, "page has no LiveView join values"}
      end
    end

    defp upgrade(conn, params, opts) do
      scheme = if URI.parse(opts.url).scheme == "https", do: :wss, else: :ws

      path =
        "/live/websocket?" <>
          URI.encode_query([{"_csrf_token", params.csrf}, {"vsn", "2.0.0"}], :www_form)

      headers =
        [
          {"host", opts.public_host},
          {"origin", "https://#{opts.public_host}"},
          {"x-forwarded-proto", "https"},
          {"user-agent", "open-poll-streams-loadtest"}
        ] ++ if(params.cookie, do: [{"cookie", params.cookie}], else: [])

      with {:ok, conn, ref} <-
             Mint.WebSocket.upgrade(scheme, conn, path, headers) |> tag_error(:upgrade),
           {:ok, conn, status, response_headers} <-
             await_upgrade(conn, ref, %{status: nil, headers: []}),
           {:ok, conn, websocket} <- new_websocket(conn, ref, status, response_headers) do
        {:ok, conn, ref, websocket}
      end
    end

    defp new_websocket(conn, ref, status, headers) do
      case Mint.WebSocket.new(conn, ref, status, headers) do
        {:ok, conn, websocket} -> {:ok, conn, websocket}
        {:error, _conn, %{status_code: code}} -> {:error, "upgrade status #{code}"}
        {:error, _conn, reason} -> {:error, "upgrade failed: #{describe(reason)}"}
      end
    end

    defp await_upgrade(conn, ref, acc) do
      case Mint.HTTP.recv(conn, 0, @join_timeout_ms) do
        {:ok, conn, responses} ->
          acc =
            Enum.reduce(responses, acc, fn
              {:status, ^ref, status}, acc -> %{acc | status: status}
              {:headers, ^ref, headers}, acc -> %{acc | headers: acc.headers ++ headers}
              {:done, ^ref}, acc -> Map.put(acc, :done, true)
              _other, acc -> acc
            end)

          # A refusal (403, a redirect) is a full HTTP response, and its status is the reason.
          if acc[:done] || acc.status not in [nil, 101],
            do: {:ok, conn, acc.status, acc.headers},
            else: await_upgrade(conn, ref, acc)

        {:error, _conn, reason, _responses} ->
          {:error, "upgrade response failed: #{describe(reason)}"}
      end
    end

    defp tag_error({:error, _conn, reason}, step),
      do: {:error, "#{step} failed: #{describe(reason)}"}

    defp tag_error({:error, reason}, step), do: {:error, "#{step} failed: #{describe(reason)}"}
    defp tag_error(ok, _step), do: ok

    defp describe(%Mint.TransportError{reason: reason}), do: "transport #{inspect(reason)}"
    defp describe(%Mint.HTTPError{reason: reason}), do: "http #{inspect(reason)}"
    defp describe(%{__exception__: true} = error), do: Exception.message(error)
    defp describe(reason), do: inspect(reason)

    ## After the upgrade

    defp await_join(state, deadline) do
      wait = max(deadline - System.monotonic_time(:millisecond), 0)

      receive do
        message ->
          case socket_message(state, message) do
            {:frames, state, frames} ->
              case join_frames(frames, state) do
                {:joined, state} -> {:ok, state}
                {:failed, reason} -> {:error, reason}
                {:cont, state} -> await_join(state, deadline)
              end

            {:closed, reason} ->
              {:error, "closed before join: #{reason}"}

            :ignore ->
              await_join(state, deadline)
          end
      after
        wait -> {:error, "join timeout"}
      end
    end

    # Reads frames until the join reply; frames after it in the same batch are
    # ordinary updates and are counted.
    defp join_frames([], state), do: {:cont, state}

    defp join_frames([next | rest], state) do
      case join_step(next, state) do
        {:cont, state} -> join_frames(rest, state)
        {:joined, state} -> {:joined, Enum.reduce(rest, state, &frame/2)}
        {:failed, reason} -> {:failed, reason}
      end
    end

    defp join_step({:text, text}, state) do
      case decode(text) do
        {:ok,
         %{
           event: "phx_reply",
           ref: @join_ref,
           payload: %{"status" => "ok", "response" => response}
         }} ->
          tree = Rendered.new(Map.fetch!(response, "rendered"))

          if state.opts.sampled?,
            do: {:joined, note_total(%{state | tree: tree}, now(state), tree)},
            else: {:joined, state}

        {:ok,
         %{
           event: "phx_reply",
           ref: @join_ref,
           payload: %{"status" => "error", "response" => response}
         }} ->
          {:failed, "join refused: #{inspect(response["reason"] || response)}"}

        {:ok, %{event: event}} when event in ["phx_error", "phx_close"] ->
          {:failed, "channel #{event} while joining"}

        _other ->
          {:cont, state}
      end
    end

    defp join_step({:close, code, reason}, _state),
      do: {:failed, "websocket closed while joining: #{code} #{reason}"}

    defp join_step(other, state), do: {:cont, answer_ping(state, other)}

    # The main loop of a joined viewer.
    defp loop(state) do
      receive do
        :heartbeat ->
          state = send_text(state, heartbeat(Integer.to_string(state.next_ref)))
          Process.send_after(self(), :heartbeat, heartbeat_ms(state.opts))

          loop(%{
            state
            | next_ref: state.next_ref + 1,
              heartbeats_sent: state.heartbeats_sent + 1
          })

        {:report, from, tag} ->
          finish(state, from, tag)

        # The same result without ending the viewer; the tests use it to wait
        # for a total to arrive.
        {:peek, from, tag} ->
          send(from, {:viewer_peek, tag, result(state)})
          loop(state)

        message ->
          case socket_message(state, message) do
            {:frames, state, frames} -> loop(Enum.reduce(frames, state, &frame/2))
            {:closed, reason} -> loop(%{state | dropped: state.dropped || reason})
            :ignore -> loop(state)
          end
      end
    end

    defp frame({:text, text}, state) do
      case decode(text) do
        {:ok, %{event: "diff", payload: diff}} ->
          now = now(state)
          state = %{state | updates: [now | state.updates]}

          merge_sampled(state, now, diff)

        {:ok, %{event: "phx_reply", topic: "phoenix", payload: %{"status" => "ok"}}} ->
          %{state | heartbeats_acked: state.heartbeats_acked + 1}

        {:ok, %{event: event}}
        when event in ["phx_close", "phx_error", "redirect", "live_redirect"] ->
          %{state | dropped: state.dropped || "channel #{event}"}

        _other ->
          state
      end
    end

    defp frame({:close, code, reason}, state),
      do: %{state | dropped: state.dropped || "websocket closed #{code} #{reason}"}

    defp frame(other, state), do: answer_ping(state, other)

    # A sampled viewer keeps the page. If a diff cannot be merged, that is a
    # finding of the tool, so it is reported as a drop, and the viewer goes on
    # counting updates.
    defp merge_sampled(%{opts: %{sampled?: true}, tree: %{} = tree} = state, now, diff) do
      merged = Rendered.merge(tree, diff)
      note_total(%{state | tree: merged}, now, merged)
    rescue
      exception ->
        %{
          state
          | tree: nil,
            dropped: state.dropped || "page merge failed: " <> Exception.message(exception)
        }
    end

    defp merge_sampled(state, _now, _diff), do: state

    defp answer_ping(state, {:ping, data}), do: send_frame(state, {:pong, data})
    defp answer_ping(state, _other), do: state

    defp note_total(state, now, tree) do
      case tree |> Rendered.to_text() |> total_answers() do
        nil -> state
        total -> %{state | timeline: [{now, total} | state.timeline]}
      end
    end

    defp finish(state, from, tag) do
      send(from, {:viewer_result, tag, result(state)})
      _ = send_frame(state, :close)
      Mint.HTTP.close(state.conn)
      :ok
    end

    defp result(state) do
      timeline = Enum.reverse(state.timeline)

      %{
        id: state.opts.id,
        sampled?: state.opts.sampled?,
        updates: Enum.reverse(state.updates),
        timeline: timeline,
        final_total: final_total(timeline),
        dropped: state.dropped,
        heartbeats: %{sent: state.heartbeats_sent, acked: state.heartbeats_acked}
      }
    end

    defp final_total([]), do: nil
    defp final_total(timeline), do: timeline |> List.last() |> elem(1)

    # What a message from the socket is. Messages that are not the socket's
    # are ignored.
    defp socket_message(state, message) do
      case Mint.WebSocket.stream(state.conn, message) do
        {:ok, conn, responses} ->
          state = %{state | conn: conn}

          case Enum.reduce(responses, {:ok, state, []}, &decode_response/2) do
            {:ok, state, frames} -> {:frames, state, frames}
            {:error, reason} -> {:closed, reason}
          end

        {:error, _conn, reason, _responses} ->
          {:closed, describe(reason)}

        :unknown ->
          :ignore
      end
    end

    defp decode_response({:data, ref, data}, {:ok, %{ref: ref} = state, frames}) do
      case Mint.WebSocket.decode(state.websocket, data) do
        {:ok, websocket, new_frames} ->
          {:ok, %{state | websocket: websocket}, frames ++ new_frames}

        {:error, _websocket, reason} ->
          {:error, "frame decoding failed: #{describe(reason)}"}
      end
    end

    defp decode_response(_other, acc), do: acc

    defp send_text(state, text), do: send_frame(state, {:text, text})

    defp send_frame(state, frame) do
      with {:ok, websocket, data} <- Mint.WebSocket.encode(state.websocket, frame),
           {:ok, conn} <- Mint.WebSocket.stream_request_body(state.conn, state.ref, data) do
        %{state | websocket: websocket, conn: conn}
      else
        _failed -> state
      end
    end

    defp now(state), do: System.monotonic_time(:millisecond) - state.opts.t0
  end
end
