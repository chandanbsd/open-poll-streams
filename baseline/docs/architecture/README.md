# Architecture
covers: how the system is built, its components, data model, trust boundaries and key flows

## What the system is

`open-poll-streams` is a single-tenant, real-time polling web application written in Elixir and Phoenix. Administrators seeded via release CLI commands sign in to post polls with 2 to 20 options, configure when results become visible, share the poll's link, and close polls at any time; anonymous visitors answer over standard HTML forms without logging in and watch results update at most about once per second over Phoenix LiveView WebSockets.

| Concern | Choice in code | Decision record |
|---|---|---|
| Language, runtime & web framework | Elixir `~> 1.17` (`1.20.5`), OTP `29.1.3`, Phoenix `~> 1.8.17`, Phoenix LiveView `~> 1.2.0`, Bandit `~> 1.5` | No ADR in `baseline/adr/`. |
| Database & data access | PostgreSQL `19.0`, Ecto `~> 3.13`, `postgrex`, `citext` extension for case-insensitive admin emails | No ADR in `baseline/adr/`. |
| UI styling & assets | Tailwind CSS `4.3.3`, daisyUI `v5.5.20`, Heroicons `v2.2.0`, esbuild `0.25.4` | No ADR in `baseline/adr/`. |
| Passwords & sessions | `bcrypt_elixir ~> 3.0`, signed session cookies, `admins_tokens` database sessions (14-day validity) | No ADR in `baseline/adr/`. |
| Server container topology | Rootless Podman Quadlet pod (`Network=pasta`), Caddy `2.11.9` + Phoenix release + PostgreSQL `19.0`, TCP 80/443 only (`admin off`, HTTP/1.1 & HTTP/2 only) | [One pod with pasta networking](../../adr/one-pod-with-pasta-networking.md) |
| Container configuration | Separate `db.env`, `app.env`, and `web.env` environment files per unit | [One env file per container](../../adr/one-env-file-per-container.md) |
| Artifact image builds | Manual `workflow_dispatch` workflow pushing to GHCR | [Image builds run by hand](../../adr/image-builds-run-by-hand.md) |
| Deployment & rollback | Manual `workflow_dispatch` gated on GitHub `production` environment running `deploy.sh` over SSH with pinned `DEPLOY_HOST_KEY` | [Deploy by an SSH command with a pinned host key](../../adr/deploy-by-ssh-command-with-a-pinned-host-key.md) |

## Big picture

```mermaid
flowchart LR
    V["Anonymous Visitor<br/>Browser"] -->|"HTTPS / WebSocket (443/tcp)"| S["open-poll-streams Server<br/>Podman Pod"]
    A["Administrator<br/>Browser"] -->|"HTTPS / WebSocket (443/tcp)"| S
    O["Operator"] -->|"SSH (22/tcp)<br/>create_admins / reset_admin_password / restore.sh"| S
    GH["GitHub Actions<br/>ci.yml, image.yml, deploy.yml"] -->|"Push image"| R["GHCR<br/>ghcr.io/chandanbsd/open-poll-streams"]
    GH -->|"SSH + pinned host key"| S
    S -->|"podman pull"| R
    S -->|"BACKUP_COPY_COMMAND"| B["Off-server backup target"]
```

Inside the production host (`deploy/server/`), a single rootless Podman pod (`open-poll-streams.pod`) shares one loopback interface across three containers, while two persistent Caddy volumes, one PostgreSQL volume, and a nightly backup timer (`pg-backup.timer`) sit on the host:

```mermaid
flowchart TB
    EXT["Internet TCP 80 / 443"] -->|"pasta preserves client IP"| WEB
    subgraph POD["open-poll-streams.pod (Network=pasta, 127.0.0.1 shared)"]
        WEB["open-poll-streams-web<br/>Caddy 2.11.9 (TLS, replaces X-Forwarded-For, h1/h2)"]
        APP["open-poll-streams-app<br/>Phoenix Release on :4000"]
        DB["open-poll-streams-db<br/>PostgreSQL 19.0 on 127.0.0.1:5432"]
        WEB -->|"HTTP / WS 127.0.0.1:4000"| APP
        APP -->|"TCP 127.0.0.1:5432"| DB
    end
    WEB --- CV["Volume: open-poll-streams-caddy<br/>Volume: open-poll-streams-caddy-logs"]
    DB --- DV["Volume: open-poll-streams-db"]
```

## Components

The application follows Phoenix's boundary split: `OpenPollStreamsWeb` handles HTTP plugs, sessions, cookies, CSRF checks, and LiveView rendering, while `OpenPollStreams` owns Ecto schemas, transactional writes, ETS caches, timers, and PubSub broadcasts. Controllers and LiveViews never run raw `Repo` queries directly; they call `OpenPollStreams.Polls`, `OpenPollStreams.Accounts`, `OpenPollStreams.PollCache`, `OpenPollStreams.Tally`, and `OpenPollStreams.Health`.

```mermaid
flowchart TD
    EP["Endpoint & Router<br/>X-Forwarded-For, Session, CSRF, LoginRateLimit"] --> CTRL["Controllers<br/>Page, Health, PollAnswer, AdminSession"]
    EP --> LV["LiveViews<br/>PollLive.Show, Admin.PollLive.*, AdminLive.*"]
    CTRL --> ACC["Accounts"]
    CTRL --> POLLS["Polls"]
    CTRL --> HLTH["Health"]
    CTRL --> RL["RateLimiter (ETS)"]
    LV --> ACC
    LV --> POLLS
    LV --> PC["PollCache (ETS)"]
    LV --> TLY["Tally (ETS + tick)"]
    LV --> VIS["Polls.Visibility"]
    POLLS --> CT["CloseTimer"]
    POLLS --> PC
    POLLS --> PS["Phoenix.PubSub"]
    TLY --> PS
    CT --> PS
    ACC --> REPO["OpenPollStreams.Repo"]
    POLLS --> REPO
    HLTH --> REPO
    PC --> POLLS
    TLY --> POLLS
    CT --> POLLS
```

| Module | Responsibility |
|---|---|
| `OpenPollStreams.Application` | Starts supervision tree (`one_for_one`): Telemetry, Repo, DNSCluster, PubSub, RateLimiter, Tally, PollCache, CloseTimer, Endpoint. |
| `OpenPollStreams.Repo` | Ecto repository backed by PostgreSQL (`Ecto.Adapters.Postgres`). |
| `OpenPollStreams.Accounts` | Admin lookup, Bcrypt credential check, admin creation, password update with token revocation, and session token verification (`Admin`, `AdminToken`, `Scope`). |
| `OpenPollStreams.Polls` | Poll creation (`Repo.transact`), listing, atomic `close_poll/2`, atomic `record_answer/3`, and `count_answers/1` (`Poll`, `PollOption`, `Answer`, `Visibility`). |
| `OpenPollStreams.PollCache` | Protected ETS cache of immutable poll metadata (`question`, `options`, `results_visibility`, `closes_at`, `closed_at`) filled via `GenServer` calls and invalidated on close. |
| `OpenPollStreams.Tally` | Public ETS cache + `GenServer` subscribing to `"poll_changes"`; recounts changed polls once per `:tally_interval_ms` (`1000` ms default) and broadcasts `"poll:<id>:totals"`. |
| `OpenPollStreams.CloseTimer` | `GenServer` scheduling one-shot `Process.send_after/3` wake-ups (capped at `:close_timer_max_delay_ms`, 24 h) for future `closes_at` timestamps; rescans pending polls on boot when `:close_timer_rescan` is true. |
| `OpenPollStreams.RateLimiter` | Public ETS fixed-window counter with `write_concurrency: true` and 60 s sweep of expired entries. |
| `OpenPollStreams.Health` | Runs `SELECT 1` with a 2,000 ms query timeout and catches exceptions/exits for `/health`. |
| `OpenPollStreams.Release` | Non-Mix release tasks (`migrate/0`, `rollback/2`, `create_admins_from_env/0`, `reset_admin_password_from_env/1`). |
| `OpenPollStreamsWeb.Endpoint` | Bandit HTTP/WebSocket entrypoint; restores `conn.remote_ip` from leftmost valid UTF-8 `x-forwarded-for`, suppresses `/health` logging. |
| `OpenPollStreamsWeb.Router` | Defines `:browser`, `:voter`, `:login_rate_limit`, and `:require_authenticated_admin` pipelines and `live_session` scopes. |
| `OpenPollStreamsWeb.AdminAuth` | Plugs and LiveView `on_mount` hooks for session cookies, 7-day token reissue, 14-day remember-me cookie, and sudo mode (20 min controller / 10 min LiveView hook). |
| `OpenPollStreamsWeb.AnsweredPolls` | Stores up to 50 answered poll UUIDs in the signed Phoenix session cookie (`"answered_polls"`). |
| `OpenPollStreamsWeb.Plugs.LoginRateLimit` | Enforces 5 `POST /admins/log-in` attempts per 60,000 ms per `conn.remote_ip`, returning `429` with `retry-after`. |
| `OpenPollStreamsWeb.PollLive.Show` | Voter LiveView at `/p/:id`; renders answer form while open and enforces `Visibility` before subscribing to totals or assigning `@totals`. |
| `OpenPollStreamsWeb.PollAnswerController` | Handles `POST /p/:id/answer`, calls `Polls.record_answer/3`, updates `AnsweredPolls` cookie, and redirects with flash. |
| `OpenPollStreamsWeb.Admin.PollLive.{Index,New,Show}` | Authenticated admin UI: poll list, new poll form (`LocalDatetime` UTC parsing), voter link sharing, live results, and manual close button. |
| `OpenPollStreamsWeb.AdminLive.{Login,Settings}` & `AdminSessionController` | Admin sign-in, sign-out, and sudo-gated password update. |
| `OpenPollStreamsWeb.ErrorHTML` | Custom `403.html` explaining cookie/CSRF failure with safe UUID-only link back to `/p/:id` when triggered on `POST /p/:id/answer`. |
| `OpenPollStreams.LoadTest.*` & `Mix.Tasks.Poll.Loadtest` | Dev/test load generator (`Guard`, `Report`, `Rendered` always compiled; `Http`, `Viewer`, `Answerer`, and Mix task compiled only when `Mint.WebSocket` is loaded). |

## Key flows

### Answering a poll and pushing live totals

```mermaid
sequenceDiagram
    participant V as Voter Browser
    participant C as PollAnswerController
    participant P as Polls
    participant DB as PostgreSQL
    participant T as Tally
    participant LV as PollLive.Show / Admin.PollLive.Show

    V->>C: POST /p/:id/answer (option_id, _csrf_token, session cookie)
    C->>P: record_answer(id, option_id)
    P->>DB: INSERT INTO answers ... SELECT FROM poll_options JOIN polls (open check)
    DB-->>P: {1, [answer]}
    P->>T: PubSub broadcast "poll_changes" {:poll_changed, poll_id}
    P-->>C: {:ok, answer}
    C-->>V: 302 Redirect /p/:id (updates signed "answered_polls" cookie + flash)
    Note over T: Next :tick (every 1000 ms default)
    T->>DB: count_answers(poll_id) GROUP BY option_id
    DB-->>T: counts map
    T->>T: Write totals to :ets (:Tally)
    T->>LV: PubSub broadcast "poll:<id>:totals" {:totals, poll_id, totals}
    LV-->>V: LiveView diff updates results and total
```

### Viewing a poll and enforcing results visibility

```mermaid
sequenceDiagram
    participant V as Viewer Browser
    participant LV as PollLive.Show
    participant PC as PollCache
    participant VIS as Polls.Visibility
    participant T as Tally

    V->>LV: GET /p/:id then WebSocket phx_join
    LV->>PC: fetch(id) via ETS read or GenServer fill
    PC-->>LV: Poll struct with options
    LV->>LV: Subscribe "poll:<id>:status" (if connected)
    LV->>VIS: can_see_results?(poll, {:voter, answered?}, now)
    alt can_see? is true
        LV->>T: Subscribe "poll:<id>:totals" (if connected)
        LV->>T: Tally.current(poll.id) via ETS read or fill
        LV-->>V: Render form (if open) and #results
    else can_see? is false
        LV-->>V: Render form (if open) and #results-hidden (@totals = nil)
    end
```

### Admin sign-in and per-IP rate limiting

```mermaid
sequenceDiagram
    participant A as Client
    participant W as Caddy (Caddyfile)
    participant E as Endpoint
    participant RL as LoginRateLimit / RateLimiter
    participant SC as AdminSessionController
    participant DB as PostgreSQL

    A->>W: POST /admins/log-in
    W->>E: Forward over 127.0.0.1:4000 with replaced X-Forwarded-For
    E->>E: restore_client_address (leftmost valid UTF-8 X-Forwarded-For -> remote_ip)
    E->>RL: Plug :browser (CSRF check) then :login_rate_limit
    RL->>RL: RateLimiter.hit({:login, ip}, 5, 60_000)
    alt Over 5 POSTs in 60s window
        RL-->>A: 429 Too Many Requests + retry-after header
    else Within limit
        RL->>SC: create(conn, params)
        SC->>DB: Accounts.get_admin_by_email_and_password/2 (Bcrypt)
        alt Valid credentials
            SC->>DB: Insert AdminToken ("session")
            SC-->>A: 302 /admin (or admin_return_to), session + optional remember-me cookie
        else Invalid credentials or params
            SC-->>A: 302 /admins/log-in ("Invalid email or password")
        end
    end
```

### Closing a poll (manual or scheduled)

```mermaid
sequenceDiagram
    participant T as Admin / CloseTimer
    participant P as Polls
    participant DB as PostgreSQL
    participant PC as PollCache
    participant PS as Phoenix.PubSub
    participant LV as Connected LiveViews & Tally

    alt Manual close in Admin.PollLive.Show
        T->>P: close_poll(poll_id, now)
        P->>DB: UPDATE polls SET closed_at = now WHERE id = ^uuid AND closed_at IS NULL
        DB-->>P: {1, [poll]}
        P->>PC: PollCache.invalidate(poll.id) (fallback invalidate_later on timeout)
        P->>PS: broadcast_closed(poll.id)
        P->>T: CloseTimer.cancel(poll.id)
    else Scheduled close in CloseTimer
        T->>P: Polls.get_poll(poll_id)
        P-->>T: %{closed_at: nil}
        T->>PS: Polls.broadcast_closed(poll_id)
    end
    PS-->>LV: "poll:<id>:status" -> {:poll_closed, poll_id}
    PS-->>LV: "poll_changes" -> {:poll_changed, poll_id} (triggers final Tally)
```

## Data

```mermaid
erDiagram
    admins ||--o{ admins_tokens : "has"
    admins ||--o{ polls : "creates (restrict delete)"
    polls ||--o{ poll_options : "contains (cascade delete)"
    polls ||--o{ answers : "receives (cascade delete)"
    poll_options ||--o{ answers : "selected by (cascade delete)"

    admins {
        binary_id id PK
        citext email UK
        string hashed_password
        utc_datetime confirmed_at
        utc_datetime inserted_at
        utc_datetime updated_at
    }
    admins_tokens {
        binary_id id PK
        binary_id admin_id FK
        binary token
        string context
        string sent_to
        utc_datetime authenticated_at
        utc_datetime inserted_at
    }
    polls {
        binary_id id PK
        string question "max 300 codepoints"
        string results_visibility "everyone_live | after_answering | admins_until_closed"
        utc_datetime_usec closes_at "nullable"
        utc_datetime_usec closed_at "nullable"
        binary_id admin_id FK
        utc_datetime_usec inserted_at
        utc_datetime_usec updated_at
    }
    poll_options {
        bigint id PK
        binary_id poll_id FK
        string label "max 120 codepoints"
        integer position "unique with poll_id"
        utc_datetime inserted_at
        utc_datetime updated_at
    }
    answers {
        binary_id id PK
        binary_id poll_id FK
        bigint option_id FK
        utc_datetime_usec inserted_at
    }
```

- **Who writes what:**
  - `admins`: written only by `OpenPollStreams.Accounts` (`create_admin_with_password/1` from `OpenPollStreams.Release.create_admins_from_env/0`, and `update_admin_password/2` from `AdminSessionController` or `OpenPollStreams.Release.reset_admin_password_from_env/1`).
  - `admins_tokens`: written and deleted by `OpenPollStreams.Accounts` (`generate_admin_session_token/1`, `delete_admin_session_token/1`, and transactionally cleared on password change).
  - `polls` and `poll_options`: written in one transaction by `Polls.create_poll/3` from `Admin.PollLive.New`; `polls.closed_at` is updated once by `Polls.close_poll/2`. No poll or option update/edit path exists.
  - `answers`: written only by `Polls.record_answer/3` via an atomic `INSERT ... SELECT` checking both option ownership and openness at `now`. No voter identifier, IP, or cookie is stored in `answers`.

## Interfaces and contracts

- **HTTP & LiveView routes (`app/lib/open_poll_streams_web/router.ex`):**
  - `GET /health` -> `HealthController.show/2` (no session, CSRF, or logging; `200 ok` or `503 unavailable` with `cache-control: no-store`).
  - `GET /` -> `PageController.home/2` (landing page linking to `/admin` if signed in or `/admins/log-in` otherwise).
  - `GET /p/:id` -> `PollLive.Show` (pipeline `[:browser, :voter]`).
  - `POST /p/:id/answer` -> `PollAnswerController.create/2` (pipeline `[:browser, :voter]`).
  - `GET /admins/log-in` -> `AdminLive.Login` (`live_session :current_admin`).
  - `POST /admins/log-in` -> `AdminSessionController.create/2` (pipeline `[:browser, :login_rate_limit]`).
  - `DELETE /admins/log-out` -> `AdminSessionController.delete/2` (pipeline `[:browser]`).
  - `GET /admin`, `GET /admin/polls/new`, `GET /admin/polls/:id`, `GET /admins/settings` -> authenticated LiveViews (`[:browser, :require_authenticated_admin]` and `live_session :require_authenticated_admin`).
  - `POST /admins/update-password` -> `AdminSessionController.update_password/2` (`[:browser, :require_authenticated_admin]`, requires `sudo_mode?`).
  - `GET /dev/dashboard` -> Phoenix LiveDashboard when `:dev_routes` is enabled (`:dev` only).
- **Release CLI scripts (`app/rel/overlays/bin/`):**
  - `bin/server`: sets `PHX_SERVER=true` and starts the release.
  - `bin/migrate`: runs `OpenPollStreams.Release.migrate/0`.
  - `bin/create_admins`: creates confirmed admins for comma-separated `ADMIN_EMAILS` missing from the DB and prints `email: password` once.
  - `bin/reset_admin_password <email>`: resets one admin's password, revokes all their tokens, prints `email: password` once (exits `1` if unknown, `2` on invalid args).
- **PubSub topics (`OpenPollStreams.PubSub`):**
  - `"poll_changes"` -> `{:poll_changed, poll_id}`
  - `"poll:#{poll_id}:totals"` -> `{:totals, poll_id, %{counts: map, total: integer, counted_at: DateTime.t()}}`
  - `"poll:#{poll_id}:status"` -> `{:poll_closed, poll_id}`
  - `"admins_sessions:#{Base.url_encode64(token)}"` -> `"disconnect"`

## State machines

A poll's lifecycle (`Polls.open?/2`) is monotonic; a closed poll cannot reopen, and `CloseTimer` wakes watchers without mutating the database:

```mermaid
stateDiagram-v2
    [*] --> Open: Polls.create_poll/3 (closed_at = nil)
    Open --> ClosedByHand: Polls.close_poll/2 sets closed_at
    Open --> ClosedByTime: UtcNow >= closes_at (Polls.open?/2 false)
    ClosedByHand --> [*]
    ClosedByTime --> [*]
```

## Failure model

- **Database unreachable at `/health`:** `Health.check/0` bounds `SELECT 1` to `@timeout_ms` (2,000 ms) and converts `{:error, _}`, exceptions, and `:exit` into `503 unavailable`. Waiting for a free connection in the Ecto pool is bounded by DBConnection's queue timeout rather than `@timeout_ms`.
- **Answer concurrency vs. close:** `Polls.record_answer/3` runs a single `INSERT ... SELECT` without row locking; as documented in `polls.ex`, a statement already in flight when `close_poll/2` commits may insert one late answer, accepted to avoid serializing a hot poll behind one row lock.
- **`Tally` failures:** If `Polls.count_answers/1` raises or exits during a tick, `Tally` logs only the error kind (`Logger.error/1`) and leaves that `poll_id` in its `changed` `MapSet` so the next tick retries it.
- **`CloseTimer` failures & long waits:** Delays above `:close_timer_max_delay_ms` (86,400,000 ms / 24 h) re-arm in 24 h slices so `Process.send_after/3` never exceeds BEAM's 49.7-day timer limit. If re-reading the poll when `:fire` triggers fails, `CloseTimer` retries up to 5 times at `:close_timer_retry_ms` (1,000 ms) before logging and dropping that wake-up so other timers stay intact. Note: boot-time `:rescan` in `handle_continue(:rescan, state)` does not rescue DB failures; systemd/unit dependencies ensure DB readiness before app start.
- **`PollCache` invalidation races:** `PollCache.invalidate/1` is a `GenServer.call` (30,000 ms default timeout) serialized behind any in-flight `:fill` call so a pre-close read cannot be written into ETS after invalidation; if the call exits/times out, `Polls.close_poll/2` falls back to `PollCache.invalidate_later/1` (cast) and proceeds with broadcasting closure.

## Security

- **Proxy and IP trust boundary:** Caddy (`deploy/server/Caddyfile`) leaves `trusted_proxies` unset so it ignores client-supplied `X-Forwarded-For` headers and replaces the header with the peer IP preserved by `Network=pasta`. `Endpoint.restore_client_address/2` validates UTF-8 on `x-forwarded-for` headers before invoking `Plug.RewriteOn` (preventing a `500` on non-UTF-8 headers) and reads the leftmost address into `conn.remote_ip`.
- **Admin authentication & sign-in throttling:** No public sign-up, confirmation, or password-reset email routes exist. `LoginRateLimit` intercepts `POST /admins/log-in` after CSRF verification (in `:browser`) and limits each IP to 5 POSTs per 60,000 ms window. Password changes require `sudo_mode?` (20 minutes in `AdminSessionController`, 10 minutes in `AdminLive.Settings` `on_mount`) and revoke all `AdminToken` rows plus broadcast `"disconnect"` to live sockets.
- **Voter anonymity & visibility enforcement:** `PollLive.Show` checks `Visibility.can_see_results?/3` server-side: when `can_see?` is `false`, `@totals` remains `nil` and the socket does not subscribe to `"poll:<id>:totals"`. The `"answered_polls"` session cookie (`AnsweredPolls`) holds up to 50 poll UUIDs strictly to unlock `:after_answering` visibility for that browser; it does not enforce one-vote limits.
- **Transport & container isolation:** Production compiles `force_ssl` with `rewrite_on: [:x_forwarded_proto]` excluding `/health`, `localhost`, and `127.0.0.1`, and `runtime.exs` refuses to boot without `DATABASE_URL`, a 64+ byte `SECRET_KEY_BASE`, and `PHX_HOST` (used by LiveView WebSocket `check_origin`). On the server, Caddy's admin API (`2019`) is off, PostgreSQL binds `127.0.0.1`, only ports 80/443 TCP are published on the pod, and secrets stay split across `db.env`, `app.env`, and `web.env`.
- **Load-test target guard:** `OpenPollStreams.LoadTest.Guard` rejects any `--url` host other than `localhost`, `127.0.0.1`, or `app` unless `LOADTEST_ALLOW_HOSTED` equals `"yes-the-software-engineer-said-go"`.

## Quality

- **Automated checks verified on commit `3637a12`:**
  - `deploy/dev/mix.sh test`: 419 ExUnit tests passed (18.3 s: 1.9 s async, 16.4 s sync).
  - `deploy/dev/mix.sh format --check-formatted` and `deploy/dev/mix.sh compile --warnings-as-errors`: passed (exit 0).
  - `bash deploy/server/test-deploy.sh`: 120 passed, 0 failed, 1 skipped on macOS (`flock(1)` not installed on host).
  - `bash deploy/server/test-backup.sh`: passed (exit 0, 1 skipped on macOS for `flock(1)`).
  - `bash deploy/loadtest/test-cpu.sh`: 17 passed (exit 0).
- **Recorded load-test runs (`deploy/loadtest/results/`):**
  - **1,000 viewers (`deploy/loadtest/results/viewers-01000-20261125-034641.txt`, commit `d24db21`, 2 GiB machine, 20 answers/s for 60 s):** 1,000/1,000 joined, 0 dropped, 1,201 answers posted and stored (`MATCH`), 20/20 sampled viewers ended on `1201`, update lag p50 `532` ms / p95 `993` ms / p99 `1023` ms, update pace `PASS` (shortest gap `987` ms, longest `1054` ms, 0 of 1,000 under 900 ms), app CPU `13.5%` of one core, app memory `411.9 MB` peak sampled.
  - **10,000 viewers (`deploy/loadtest/results/viewers-10000-20261125-092301.txt`, commit `d98135e`, 4-CPU / 8 GiB machine, 20 answers/s for 60 s):** 10,000/10,000 joined, 0 dropped, 1,198 answers posted and stored (`MATCH`), 20/20 sampled viewers ended on `1198`, update lag p50 `830` ms / p95 `1289` ms / p99 `1496` ms, app CPU `69.5%` of one core, app memory `2.338 GB` peak sampled, `loadtest` memory `1.707 GB` peak sampled, update pace `FAIL` (shortest gap `710` ms, longest `1703` ms, 1,587 of 10,000 viewers had a gap under `900` ms while every viewer received 51 totals updates).

## Known limits

- **Unlimited repeat answers:** No voter identity or rate limit applies to `POST /p/:id/answer`; every valid submission creates a new row in `answers`.
- **10,000-viewer update pace variance:** In the recorded 10,000-viewer local run (`viewers-10000-20261125-092301.txt`), all 1,198 answers were saved and shown, but 1,587 of 10,000 viewers observed inter-update gaps below 900 ms (down to 710 ms) due to delivery spread across 10,000 WebSocket processes.
- **Full `GROUP BY` tally query:** `Polls.count_answers/1` recounts rows in `answers` on each tick rather than maintaining an incremental counter table.
- **Uncached unknown poll lookups:** `PollCache.fetch/1` does not cache `nil` misses, so repeated requests for non-existent UUIDs serialize through the `PollCache` `GenServer` to PostgreSQL.
- **Static admin index & hand-closed label:** `Admin.PollLive.Index` renders a static snapshot without pagination or live updates; `Admin.PollLive.Show` displays `"Closed · closes <time>"` when a poll with a future `closes_at` is closed manually.
- **Open timed close UI lag:** When `CloseTimer` cannot re-read a poll (or if a page misses `:poll_closed`), a poll past `closes_at` can appear open until reload, though `Polls.record_answer/3` still rejects submissions at the database level.
- **Rounding sum:** `PollLive.Show.percent/2` rounds per option independently, so displayed option percentages can sum to 99% or 101%.
- **Single-purpose 403 page:** `ErrorHTML.render("403.html", ...)` always renders the cookie/CSRF explanation.
- **Rate limiter edge behaviors:** `LoginRateLimit` counts every `POST /admins/log-in` (including successful or empty submissions), groups IPv6 addresses literally per full address string rather than by prefix, and raises if `RateLimiter` ETS table is unavailable.
- **Generator leftovers:** `OpenPollStreams.Mailer` / `:swoosh`, nullable `admins.hashed_password`, unused `admins_tokens.sent_to`, and `"images"` in `OpenPollStreamsWeb.static_paths/0` remain from `mix phx.new` / `phx.gen.auth`.
