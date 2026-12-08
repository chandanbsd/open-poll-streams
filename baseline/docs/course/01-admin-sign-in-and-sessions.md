# Administrator sign-in and sessions
covers: provisioning admins via CLI, rate-limited sign-in behind a reverse proxy, signed sessions, and password updates

Follows [Admin sign-in and per-IP rate limiting](../architecture/README.md#admin-sign-in-and-per-ip-rate-limiting).

## The flow

```mermaid
flowchart LR
    CLI["bin/create_admins<br/>Release CLI"] -->|"Bcrypt hash"| DB[("PostgreSQL<br/>admins & admins_tokens")]
    BR["Admin Browser"] -->|"GET /admins/log-in"| LV["AdminLive.Login<br/>LiveView"]
    LV -->|"phx-trigger-action POST /admins/log-in"| EP["Endpoint<br/>restore_client_address"]
    EP -->|"conn.remote_ip"| PL["LoginRateLimit Plug<br/>ETS RateLimiter"]
    PL -->|"<= 5 POSTs / 60s"| SC["AdminSessionController.create/2"]
    SC -->|"verify Bcrypt + issue token"| DB
    SC -->|"302 /admin + cookies"| AA["AdminAuth<br/>on_mount & Plugs"]
```

Administrators cannot self-register; an operator provisions accounts via the release CLI, and browser sign-ins flow through `Endpoint` IP restoration and an ETS rate limiter before creating a database-backed session token. Once signed in, `AdminAuth` enforces authentication on every `/admin` LiveView and sudo mode before password changes.

## Walkthrough

### 1. Provisioning administrators without mix

In `app/rel/overlays/bin/create_admins` and `app/lib/open_poll_streams/release.ex`, the release evaluates `OpenPollStreams.Release.create_admins_from_env/0`, which loads the app without starting the web server and calls `Ecto.Migrator.with_repo/2` to open a short-lived database pool:

```elixir
# app/lib/open_poll_streams/release.ex
def create_admins(emails, on_result \\ fn _ -> :ok end) do
  Enum.map(emails, fn email ->
    entry = {email, create_admin(email)}
    on_result.(entry)
    entry
  end)
end
```

New to Elixir: `\\` sets a default argument, and anonymous functions are called with a dot (`on_result.(entry)`). `Accounts.create_admin_with_password/1` pipes an empty `%Admin{}` struct through three Ecto changesets—`email_changeset/2`, `password_changeset/2` (which hashes the 20-character random password via `Bcrypt.hash_pwd_salt/1`), and `confirm_changeset/1`—before `Repo.insert/1`. In PostgreSQL (`app/priv/repo/migrations/20261124205656_create_admins_auth_tables.exs`), `admins.email` has type `:citext`, so lookups like `Repo.get_by(Admin, email: email)` are case-insensitive.

### 2. Restoring the visitor IP and enforcing the sign-in limit

Behind Caddy (`deploy/server/Caddyfile`), every request arrives at Phoenix over loopback (`127.0.0.1`). `OpenPollStreamsWeb.Endpoint` (`app/lib/open_poll_streams_web/endpoint.ex`) restores `conn.remote_ip` from `x-forwarded-for`, guarding against malformed non-UTF-8 bytes so `Plug.RewriteOn` does not raise a 500:

```elixir
# app/lib/open_poll_streams_web/endpoint.ex
defp restore_client_address(conn, _opts) do
  if conn |> get_req_header("x-forwarded-for") |> Enum.all?(&String.valid?/1) do
    Plug.RewriteOn.call(conn, @rewrite_client_address)
  else
    conn
  end
end
```

In `app/lib/open_poll_streams_web/router.ex`, `POST /admins/log-in` pipes through `[:browser, :login_rate_limit]`. Putting `:browser` first runs `protect_from_forgery` (CSRF) and session parsing before `LoginRateLimit` (`app/lib/open_poll_streams_web/plugs/login_rate_limit.ex`), which reads `:login_rate_limit` (`limit: 5, window_ms: 60_000` in `app/config/config.exs`) and calls `RateLimiter.hit/4`:

```elixir
# app/lib/open_poll_streams/rate_limiter.ex
if :ets.insert_new(@table, {key, 1, expires_at}) do
  :ok
else
  count_existing(key, limit, window_ms, now_ms)
end
```

New to Erlang/OTP: `:ets` (Erlang Term Storage) is an in-memory key-value table outside garbage-collected process heaps. `RateLimiter` creates `:named_table, :public, :set, write_concurrency: true` in `init/1` so every HTTP request handler reads and increments counters via `:ets.update_counter/3` directly without serializing through a single GenServer mailbox. When a request exceeds 5 hits in its fixed 60-second window, `LoginRateLimit` returns `429` with a rounded-up `retry-after` header and halts the Plug pipeline (`halt()`).

### 3. LiveView login handoff to a controller cookie

A LiveView runs over a WebSocket and cannot write HTTP `Set-Cookie` headers directly. `OpenPollStreamsWeb.AdminLive.Login` (`app/lib/open_poll_streams_web/live/admin_live/login.ex`) therefore sets `phx-trigger-action={@trigger_submit}` on its `<.form>`:

```elixir
# app/lib/open_poll_streams_web/live/admin_live/login.ex
def handle_event("submit_password", _params, socket) do
  {:noreply, assign(socket, :trigger_submit, true)}
end
```

When `@trigger_submit` flips to `true`, LiveView's client JS submits the HTML form as a regular `POST /admins/log-in` to `AdminSessionController.create/2` (`app/lib/open_poll_streams_web/controllers/admin_session_controller.ex`). On success, `AdminAuth.log_in_admin/3` inserts a 32-byte token into `admins_tokens` (`context: "session"`), calls `renew_session/2` (clearing the session and cycling the CSRF token against session fixation), writes `:admin_token` and `:live_socket_id` into the signed session cookie, and sets the 14-day `_open_poll_streams_web_admin_remember_me` cookie when `"remember_me" == "true"`.

### 4. Session checks, token reissue, and sudo mode

Every browser request runs `:fetch_current_scope_for_admin` in `:browser`, assigning `@current_scope` (`%Scope{admin: admin}` or `nil` when unauthenticated). If a session token is at least 7 days old (`@session_reissue_age_in_days`), `AdminAuth` transparently generates a new token. Protected LiveViews sit inside `live_session :require_authenticated_admin` with `on_mount: [{OpenPollStreamsWeb.AdminAuth, :require_authenticated}]`.

Changing a password (`app/lib/open_poll_streams_web/live/admin_live/settings.ex`) adds a second hook, `on_mount {OpenPollStreamsWeb.AdminAuth, :require_sudo_mode}`, requiring `authenticated_at` within the last 10 minutes (20 minutes in `AdminSessionController.update_password/2`). Updating the password deletes every `AdminToken` row for that admin inside `Repo.transact/1` and broadcasts `"disconnect"` on `"admins_sessions:#{Base.url_encode64(token)}"` so any open admin LiveViews disconnect immediately.

## Alternatives and why this one

- **Public ETS table (`write_concurrency: true`) vs. GenServer-serialized counter or PostgreSQL table:** `RateLimiter` (`app/lib/open_poll_streams/rate_limiter.ex`) documents that the public ETS table avoids routing every request through one process, while a GenServer periodically sweeps expired windows every 60,000 ms. Storing login counters in PostgreSQL was avoided (`inferred`: keeps brute-force POST traffic from writing database rows on every failed attempt).
- **Fixed-window counter vs. sliding window or token bucket:** `RateLimiter` uses a fixed window starting on each key's first hit (`inferred`: minimal ETS state of `{key, count, expires_at}` and O(1) `:ets.update_counter/3` increment).
- **Leftmost `x-forwarded-for` behind Caddy vs. remote IP alone or `Plug.SSL` rewrite:** `app/lib/open_poll_streams_web/endpoint.ex` explains that behind Caddy all TCP connections arrive from `127.0.0.1`, so `Endpoint` trusts `x-forwarded-for` only because [One pod with pasta networking](../../adr/one-pod-with-pasta-networking.md) ensures Caddy sees real client IPs and `Caddyfile` omits `trusted_proxies` so Caddy replaces rather than appends to the header.
- **CLI-seeded accounts (`bin/create_admins`) with no sign-up route vs. web registration or magic links:** `accounts.ex` and `admin_sign_in_test.exs` enforce single-tenant administrator-only accounts without email delivery (`inferred`: avoids an outbound email provider and prevents self-registration).

## Pitfalls and failure modes

- **Proxy spoofing if another proxy sits in front of Caddy:** `Endpoint` takes the leftmost `X-Forwarded-For` entry. Placing a CDN or extra reverse proxy in front of Caddy without configuring `trusted_proxies` allows clients to spoof `X-Forwarded-For` and bypass or lock out other admins' rate-limit buckets (`app/lib/open_poll_streams_web/endpoint.ex`, verified by `deploy/server/test-proxy.sh`).
- **Valid sign-ins and empty POSTs consume rate-limit quota:** `LoginRateLimit` runs on every `POST /admins/log-in` regardless of whether credentials succeed or parameters are present (`login_rate_limit_test.exs`).
- **IPv6 addresses counted per literal string:** `LoginRateLimit` formats `conn.remote_ip` with `:inet.ntoa/1`, so distinct addresses within one `/64` IPv6 allocation get separate buckets.
- **Direct POST with invalid password to `/admins/update-password`:** `AdminSessionController.update_password/2` pattern-matches `{:ok, {_admin, expired_tokens}} = Accounts.update_admin_password(...)`, assuming LiveView (`AdminLive.Settings`) validated the changeset before triggering submit (`admin_session_controller.ex` line 39).
- **RateLimiter process down:** Because `LoginRateLimit` calls `:ets.insert_new/2` directly on `OpenPollStreams.RateLimiter`, a request arriving if the ETS table is absent raises `ArgumentError` (returning HTTP 500) until the supervisor restarts `RateLimiter`.

## Practice

1. Trace what happens when an attacker sends `X-Forwarded-For: \xff\xfe` to `POST /admins/log-in` behind Caddy.
   Expected answer: Caddy replaces `X-Forwarded-For` with the TCP peer IP (`deploy/server/Caddyfile`); even directly against Phoenix, `Endpoint.restore_client_address/2` skips `Plug.RewriteOn` when `String.valid?/1` is false, keeping `conn.remote_ip` as the peer address rather than raising a 500.
2. In `app/lib/open_poll_streams_web/admin_auth.ex`, find where a stale LiveView session is forced off when an operator runs `bin/reset_admin_password <email>`.
   Expected answer: `Release.reset_admin_password/1` calls `Accounts.update_admin_password/2` which deletes all `AdminToken` rows inside `Repo.transact/1` (`accounts.ex`), preventing new mounts, while controller password updates also call `AdminAuth.disconnect_sessions/1` to broadcast `"disconnect"` on `"admins_sessions:<token>"` (`admin_session_controller.ex`); CLI password reset deletes DB tokens without broadcasting `"disconnect"` because the CLI runs in a separate BEAM node.
3. Change `@session_reissue_age_in_days` mentally or check `admin_auth_test.exs`: after how many days does an active admin's session token rotate without re-entering their password?
   Expected answer: 7 days (`@session_reissue_age_in_days 7` in `admin_auth.ex`), up to the 14-day maximum validity in `AdminToken` (`@session_validity_in_days 14`).
