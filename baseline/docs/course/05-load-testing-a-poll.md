# Load testing a poll
covers: host-target protection in `Guard`, Mint HTTP/WebSocket simulation, LiveView diff merging, and pace/CPU measurement

Follows [Quality](../architecture/README.md#quality).

## The flow

```mermaid
flowchart LR
    SH["deploy/loadtest/run.sh"] -->|"start local stack + create poll"| APP["Release container<br/>app:4000"]
    SH -->|"sample cgroup cpu.stat & podman stats"| MET["Results file<br/>deploy/loadtest/results/"]
    SH -->|"compose run loadtest"| TASK["mix poll.loadtest"]
    TASK -->|"1. Guard.check/2"| GRD{"localhost, 127.0.0.1, app<br/>or LOADTEST_ALLOW_HOSTED?"}
    GRD -->|"no"| ERR["Abort before network"]
    GRD -->|"yes"| VW["N Viewer processes<br/>Mint.WebSocket -> /live/websocket"]
    TASK -->|"rate / 25 workers"| ANS["Answerer processes<br/>Mint.HTTP POST /p/:id/answer"]
    VW -->|"Report.lags & Report.pace"| MET
```

`deploy/loadtest/run.sh` builds the release stack (`deploy/local/compose.yaml`), seeds a live poll, checks host memory (`>= 500 MiB`), and runs `mix poll.loadtest` inside an isolated `loadtest` container while sampling cgroup `cpu.stat` across the answering window. Inside Mix, `LoadTest.Guard` enforces local-only URLs unless `LOADTEST_ALLOW_HOSTED` is set, `Viewer` processes simulate LiveView WebSocket clients (sampled viewers reconstruct the HTML tree via `Rendered` to extract `Total answers: N`), and `Answerer` workers post form answers over keep-alive HTTP/1.1 connections.

## Walkthrough

### 1. Refusing hosted targets before touching the network

Both `Mix.Tasks.Poll.Loadtest` (`app/lib/mix/tasks/poll.loadtest.ex`) and `OpenPollStreams.LoadTest.Http` (`app/lib/open_poll_streams/load_test/http.ex`) call `LoadTest.Guard.check/2` (`app/lib/open_poll_streams/load_test/guard.ex`) before parsing other flags or opening any TCP socket:

```elixir
# app/lib/open_poll_streams/load_test/guard.ex
def local?(url) when is_binary(url) do
  case URI.parse(url) do
    %URI{scheme: scheme, host: host, authority: authority, userinfo: nil}
    when scheme in ["http", "https"] and is_binary(host) and host != "" ->
      ascii_downcase(host) in @local_hosts and plain_authority?(authority, host)

    _ ->
      false
  end
end
```

Notice `Guard` uses a custom `ascii_downcase/1` comprehension instead of `String.downcase/1` so Unicode look-alike characters can never fold into `"localhost"` or `"app"`, and `plain_authority?/2` verifies ports contain only digits. Per standard [Load test locally](../../standards/load-testing.md), `Guard.check/2` rejects any non-local host unless `LOADTEST_ALLOW_HOSTED` equals `"yes-the-software-engineer-said-go"`.

### 2. Compiling the load client only in dev and test

`mint_web_socket` is listed with `only: [:dev, :test]` in `app/mix.exs`. Wrap-guarding `Http`, `Viewer`, `Answerer`, and `Mix.Tasks.Poll.Loadtest` with `if Code.ensure_loaded?(Mint.WebSocket)` lets `MIX_ENV=prod compile --warnings-as-errors` omit the load-test network client from the production release while keeping `Guard`, `Report`, and `Rendered` always compiled. Moreover, `Mix.Tasks.Poll.Loadtest` sets `@requirements ["app.config"]` and calls `Application.ensure_all_started(:mint)` rather than starting `:open_poll_streams`, because the `loadtest` container has no dev PostgreSQL instance (`app/lib/mix/tasks/poll.loadtest.ex`).

### 3. Simulating LiveView WebSocket viewers and merging diffs

Each `Viewer` (`app/lib/open_poll_streams/load_test/viewer.ex`) mimics Phoenix's JS client in 6 steps: `GET /p/:id` -> parse `data-phx-session`, `data-phx-static`, `id`, and CSRF meta tag -> upgrade to `/live/websocket?_csrf_token=...&vsn=2.0.0` with `Host`, `Origin: https://<public_host>`, `X-Forwarded-Proto: https`, and session cookie -> send V2 JSON frame `[join_ref, ref, "lv:<id>", "phx_join", payload]` -> push `"heartbeat"` on `"phoenix"` every 30 s -> record every `"diff"` arrival timestamp.

Sampled viewers (`--sample 20` by default) also merge each `"diff"` JSON tree using `OpenPollStreams.LoadTest.Rendered` (`app/lib/open_poll_streams/load_test/rendered.ex`), a pure Elixir port of LiveView's `rendered.js`:

```elixir
# app/lib/open_poll_streams/load_test/rendered.ex
def new(%{} = rendered), do: rendered |> strip_top() |> resolve(nil)

def merge(%{} = tree, %{} = diff), do: merge_tree(tree, diff |> strip_top() |> resolve(nil))
```

Extracting `"Total answers: <N>"` from `Rendered.to_text/1` lets `Report.lags/2` measure end-to-end lag from the moment an answer POST received its `302` response (`:ets` `{n, ms}` logged via a shared `:atomics` counter in `Answerer`) until a viewer's rendered HTML showed `total >= n`.

### 4. Pace checking and cgroup CPU measurement

`OpenPollStreams.LoadTest.Report` (`app/lib/open_poll_streams/load_test/report.ex`) checks `"at most about one totals update per second per viewer"` via consecutive inter-arrival gaps (`@pace_floor_ms 900`), failing if any viewer receives two `"diff"` updates less than 900 ms apart.

Meanwhile, `deploy/loadtest/run.sh` rejects `podman stats` CPU percentages (which average from container start) and instead reads `/sys/fs/cgroup/cpu.stat` (`usage_usec`) and `/proc/uptime` when `mix poll.loadtest` prints `"answering with"` and `"answers done"`, verified offline by `deploy/loadtest/test-cpu.sh`:

```bash
# deploy/loadtest/run.sh
cpu_parse() {
  awk '
    $1 == "usage_usec" && $2 ~ /^[0-9]+$/ { usage = $2 }
    NF == 2 && $1 ~ /^[0-9]+(\.[0-9]+)?$/ && $2 ~ /^[0-9]+(\.[0-9]+)?$/ { up = $1 }
    END { if (usage != "" && up != "") print usage, up; else print "none" }'
}
```

## Alternatives and why this one

- **`Mint.WebSocket` in Elixir vs. headless browsers or k6/wrk:** `inferred`: BEAM processes handle 10,000 concurrent stateful LiveView WebSocket joins with ~1.7 GB generator memory on one machine (`viewers-10000-20261125-092301.txt`), and reusing `Guard`/`Rendered` in Elixir lets `ExUnit` unit-test diff merging and local-only URL parsing without external tools.
- **Starting `:mint` with `@requirements ["app.config"]` vs. starting the full `:open_poll_streams` app:** `poll.loadtest.ex` `@moduledoc` explains that starting the full app would start `OpenPollStreams.Repo` and fail looking for a dev database that the `loadtest` compose service omits.
- **Consecutive inter-update gaps `< 900 ms` vs. counting updates per calendar second:** `report.ex` `@doc` explains why: two updates 985 ms apart can land in one calendar second and still be on pace, while two 20 ms apart across a second boundary would hide a burst.
- **Cgroup v2 `cpu.stat` window vs. `podman stats` CPU%:** `deploy/loadtest/run.sh` header explains `podman stats` averages CPU since container boot, falling toward 0 as idle time grows, rather than measuring the answering window.

## Pitfalls and failure modes

- **Open-file (`nofile`) and Erlang port limits:** Each simulated viewer holds a socket. Both `app` and `loadtest` services in `deploy/local/compose.yaml` set `ulimits.nofile: 65536`; `run_test` headers log both `ulimit -n` and `:erlang.system_info(:port_limit)`.
- **Memory limit (`LOADTEST_MEM_LIMIT`):** `deploy/local/compose.yaml` caps `loadtest` at `900m` by default so 1,000 viewers fit in a 2 GiB Podman machine without wedging the VM, while 10,000 viewers consumed `1.707 GB` (`deploy/loadtest/results/viewers-10000-20261125-092301.txt`) and requires `LOADTEST_MEM_LIMIT=2400m` on an 8 GiB machine.
- **Sequential answerer HTTP calls:** Each `Answerer` worker posts synchronously on one keep-alive connection (`@answers_per_worker 25`), so high latency throttles achieved rate and numbers `n` by response arrival order rather than request start (`answerer.ex`).
- **Shared compose project & volume collision:** `deploy/loadtest/run.sh` uses `deploy/local/compose.yaml` (`open-poll-streams-local`), so running it tears down any active `smoke.sh` / `test-proxy.sh` stack, and `LOADTEST_RESET=1` deletes `local-db-data`.
- **Single-machine skew:** Generator, database, and app contend for the same host CPUs, so `poll.loadtest.ex` prints `"these numbers are a floor on trouble, not a release gate"`.

## Practice

1. Why does `Viewer` send `Host: <public_host>`, `Origin: https://<public_host>`, and `X-Forwarded-Proto: https` even when `--url` is `http://app:4000`?
   Expected answer: In production mode (`app/config/prod.exs` and `runtime.exs`), `force_ssl` redirects plain HTTP requests without `x-forwarded-proto: https` (unless `Host` is `localhost`/`127.0.0.1`), and Phoenix's WebSocket `check_origin` checks `Origin` against `PHX_HOST` (`app/lib/mix/tasks/poll.loadtest.ex` lines 25-29).
2. What does `Guard.check("http://LOCALHOST:4000", nil)` return vs. `Guard.check("http://127.0.0.2:4000", nil)`?
   Expected answer: `:local` for `LOCALHOST` (ASCII case-insensitive match against `["localhost", "127.0.0.1", "app"]`) and `{:error, :hosted_without_go}` for `127.0.0.2` because only those three hostnames count as local (`app/lib/open_poll_streams/load_test/guard.ex`).
3. Run `bash deploy/loadtest/test-cpu.sh` or trace `cpu_average "1000000 100.00" "31000000 190.00" 60`: why does it return `"not measured (window 90.0 s, answers ran 60 s)"`?
   Expected answer: `cpu_average` rejects windows shorter than `0.8 * expected` or longer than `expected + 6` seconds because delayed marker output invalidates the window (`deploy/loadtest/run.sh` line 53).
