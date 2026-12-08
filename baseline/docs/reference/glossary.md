# Glossary
covers: the terms the documents use, product and technical

## Terms
| Term | Meaning | Where it appears |
|---|---|---|
| Administrator | Single-tenant staff user created via `bin/create_admins` who signs in at `/admins/log-in` to post, monitor, and close polls. | [Users and access](../features/users-and-access.md) |
| Admins only until closed | Results visibility option (`:admins_until_closed`) hiding totals from all visitors while the poll is open. | [Managing polls](../features/managing-polls.md) |
| Answer | A single vote row in `answers` (`poll_id`, `option_id`, `inserted_at`) with no voter identifier stored. | [Architecture](../architecture/README.md) |
| Anonymous visitor | Anyone opening `/p/:id` without signing in; can submit answers and see allowed results. | [Answering a poll](../features/answering-a-poll.md) |
| `AnsweredPolls` | Helper storing up to 50 answered poll UUIDs in the browser's signed session cookie for `:after_answering` display. | [Answering a poll](../course/03-answering-a-poll.md) |
| `CloseTimer` | Supervised `GenServer` holding `Process.send_after/3` wake-ups (chunked every 24 h) to announce scheduled poll closes. | [Creating and closing polls](../course/02-creating-and-closing-polls.md) |
| `citext` | PostgreSQL case-insensitive text extension used for `admins.email`. | [Administrator sign-in and sessions](../course/01-admin-sign-in-and-sessions.md) |
| Ecto | Elixir database wrapper and query/changeset DSL used to talk to PostgreSQL. | [Architecture](../architecture/README.md) |
| ETS | Erlang Term Storage, in-memory key-value tables backing `PollCache`, `Tally`, and `RateLimiter`. | [Architecture](../architecture/README.md) |
| Everyone, live | Results visibility option (`:everyone_live`) showing live totals to every viewer while open and closed. | [Managing polls](../features/managing-polls.md) |
| `force_ssl` | Compile-time production Endpoint configuration redirecting plain HTTP to HTTPS unless `x-forwarded-proto: https` is set (excluding `/health`, `localhost`, `127.0.0.1`). | [Deployment](../deploy/README.md) |
| GHCR | GitHub Container Registry (`ghcr.io/chandanbsd/open-poll-streams`) storing manually built release images. | [Deployment](../deploy/README.md) |
| `GenServer` | OTP stateful worker process convention used by `PollCache`, `Tally`, `CloseTimer`, and `RateLimiter`. | [Architecture](../architecture/README.md) |
| LiveView | Phoenix framework rendering server-side HTML over HTTP and pushing minimal DOM diffs over a WebSocket (`/live/websocket`). | [Live tallies and results visibility](../course/04-live-tallies-and-visibility.md) |
| `Network=pasta` | Rootless Podman networking mode on `open-poll-streams.pod` that forwards TCP 80/443 while preserving each client's source IP. | [One pod with pasta networking](../../adr/one-pod-with-pasta-networking.md) |
| Only after answering | Results visibility option (`:after_answering`) hiding open poll totals until the visitor's browser cookie records an answer. | [Answering a poll](../features/answering-a-poll.md) |
| `PollCache` | Protected ETS cache storing immutable poll definitions and options, invalidated on manual close. | [Answering a poll](../course/03-answering-a-poll.md) |
| PubSub | `Phoenix.PubSub` message bus carrying `"poll_changes"`, `"poll:<id>:totals"`, `"poll:<id>:status"`, and `"admins_sessions:<token>"`. | [Architecture](../architecture/README.md) |
| Quadlet | Podman systemd generator converting `.pod`, `.container`, and `.volume` files into user systemd units. | [Building and deploying the release](../course/06-building-and-deploying-the-release.md) |
| `RateLimiter` | Public ETS fixed-window counter limiting `POST /admins/log-in` to 5 attempts per 60,000 ms per client IP. | [Administrator sign-in and sessions](../course/01-admin-sign-in-and-sessions.md) |
| Sudo mode | Recent-authentication window (10 min in `AdminLive.Settings`, 20 min in `AdminSessionController`) required before changing an admin password. | [Administrator sign-in and account](../features/admin-sign-in-and-account.md) |
| `Tally` | Supervised `GenServer` + ETS cache recounting changed polls at most once per `:tally_interval_ms` (`1000` ms default) and broadcasting updates. | [Live tallies and results visibility](../course/04-live-tallies-and-visibility.md) |
| Update pace | Load-test check (`Report.pace/1`) requiring consecutive totals updates per viewer to stay at least 900 ms apart. | [Load testing a poll](../course/05-load-testing-a-poll.md) |
