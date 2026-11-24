# open-poll-streams Phase 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build phase 1 of open-poll-streams: seeded administrators post single-choice polls, anonymous visitors answer them, results update live, all running in Podman containers with a GitHub Actions pipeline to a Vultr server.

**Architecture:** One Phoenix app (`app/`) with a `Polls` context that is the only place answers are saved. A `Tally` process counts changed polls at most once a second, caches the totals in ETS and broadcasts them over Phoenix PubSub to the LiveViews that are allowed to see results. Deployment files live in `deploy/` and workflows in `.github/workflows/`.

**Tech Stack:** Elixir, Phoenix, Phoenix LiveView, Ecto, PostgreSQL, Podman (with Quadlet on the server), Caddy, GitHub Actions on GitHub-hosted runners, GitHub Container Registry.

**Spec:** `docs/superpowers/specs/2026-11-23-open-poll-streams-phase-1-design.md` (approved 2026-11-23). Read it first.

## Global Constraints

- Versions: Elixir 1.17 or later and Erlang/OTP 25 or later; Phoenix 1.8.x and LiveView 1.2.x (the docs read were 1.8.17 and 1.2.15). Use the newest Elixir and OTP pair the official docs support and the newest PostgreSQL major version with an official container image. Record exact versions and the evidence in `deploy/dev/versions.env` and as a ruling.
- Everything is built, run and tested in Podman containers, with rootless Podman as the engine. Images are built from `Containerfile`s. Orchestration is Docker Compose files run through `podman compose` (docker-compose is the provider). The database keeps its data in a named volume. Nothing is installed on the host.
- Follow the official Elixir, Phoenix, LiveView and Ecto documentation (standard `elixir-and-phoenix-practices.md`). Use names the generators create as generated; where a step names a generated function, read the generated code, use its real name, and record the difference as a ruling.
- Commits use conventional prefixes, hold one kind each, and never carry an attribution line: no co-author trailer and no "generated with" line.
- Write no descriptive documents: no README, architecture, feature, course, deployment or reference pages. Generated READMEs stay as generated. Each stack folder's own `AGENTS.md` is a thinking file and is written in Task 1.
- Never modify `baseline-framework`. Never read other project folders. Log any baseline gap you find in the Notion gap log.
- Pushing branches for review needs no permission. Opening PRs, merging and deploying wait for the Software Engineer's yes. No load test against a hosted server without the manual gate.
- Poll rules (spec 5.2): an answer picks exactly one option; a poll has at least two options; the results setting is required, has no default, is one of `everyone_live`, `after_answering`, `admins_until_closed`, and cannot change after posting; admins always see results; a poll closes by hand or at its optional close time and is never reopened; whether a poll is closed is decided by comparing `closed_at` and `closes_at` with the clock whenever it is read or answered; a late answer is refused; no voter identity is stored; every submission counts, double submits included (D1); close times are entered and shown in UTC; there is no public list of polls; a poll's link is `/p/<uuid>`; no email is sent and there is no sign-up.
- Live updates: count and push at most once a second per poll; totals are never sent to a browser that may not see them; a joining viewer gets the cached totals, not a fresh count.
- Design target: 10,000 simultaneous viewers on one poll (assumption D2).
- Limits chosen by this plan: question 1 to 300 characters; option label 1 to 120 characters; 2 to 20 options, labels distinct ignoring case; 5 admin sign-in attempts per minute per IP; the answered-polls cookie keeps the last 50 poll ids; the tally interval is 1000 ms; Caddy access logs keep at most 7 days.

## Review Focus

The spec is silent on these inputs, and a person using the software could hit each of them. Each line names the task whose tests pin it.

1. **An unknown or malformed poll link** (`/p/not-a-uuid`, or a valid UUID with no poll) gives a 404 page, never a 500. Pinned in Task 5 and Task 10.
2. **Markup or script in a question or an option** is shown as plain text on the voter and admin pages. Pinned in Task 10 and Task 11.
3. **A tampered answer form** (an option from another poll, a missing or garbage `option_id`) is refused, saves nothing and does not crash. Pinned in Task 6 and Task 10.
4. **A close time in the past, equal to now, or not a date** is rejected with a message, so no poll is born closed. Pinned in Task 5 and Task 11.
5. **A voter whose browser drops cookies** still has the answer recorded, and under "only after answering" simply sees no results. Pinned in Task 10.

## File Structure

| Path | Responsibility |
|---|---|
| `deploy/dev/` | Local work: `compose.yaml` (database and a `mix` tool service), `versions.env`, `mix.sh` (a one-line wrapper), `check.sh` |
| `deploy/local/` | Run the release image locally: `compose.yaml` (database, app, load test), `smoke.sh` |
| `deploy/server/` | Quadlet units, `Caddyfile`, `backup.sh`, backup timer, `deploy.sh`, `app.env.example` |
| `deploy/loadtest/results/` | Raw output of load test runs |
| `.github/workflows/` | `ci.yml`, `image.yml`, `deploy.yml` |
| `app/lib/open_poll_streams/accounts*` | Generated admin authentication, password only |
| `app/lib/open_poll_streams/release.ex` | Generated release commands plus `create_admins` |
| `app/lib/open_poll_streams/polls.ex`, `polls/` | `Poll`, `PollOption`, `Answer`, the context, `Visibility` |
| `app/lib/open_poll_streams/tally.ex`, `close_timer.ex`, `rate_limiter.ex`, `health.ex` | Background processes and helpers |
| `app/lib/open_poll_streams_web/` | Voter LiveView, answer controller, admin LiveViews, plugs, health controller |
| `app/lib/mix/tasks/poll.loadtest.ex`, `app/lib/open_poll_streams/load_test/` | The local load test |

---

### Task 1: The dev compose file, the Phoenix project and the stack folders

**Files:**
- Create: `deploy/dev/compose.yaml`, `deploy/dev/versions.env`, `deploy/dev/mix.sh`, `deploy/dev/check.sh`, `app/` (generated), `app/AGENTS.md`, `deploy/AGENTS.md`
- Modify: `baseline.yml`, `app/config/dev.exs`, `app/config/test.exs`

**Interfaces:**
- Produces: `deploy/dev/compose.yaml` with a `db` service (the official PostgreSQL image, a healthcheck, and the named volume `db-data`, so data survives `down` and only `down -v` deletes it) and a `mix` service (profile `tools`, the Elixir image, entrypoint `mix`, `app/` mounted at `/work`, named volumes `hex-cache` and `mix-cache`, `DB_HOST=db`, started only after `db` is healthy). `deploy/dev/versions.env` supplies the image versions through `--env-file`. `deploy/dev/mix.sh <mix args>` is a one-line wrapper for `podman compose --env-file deploy/dev/versions.env -f deploy/dev/compose.yaml run --rm mix <mix args>`. `deploy/dev/check.sh` exits 0 only if the database comes up and both mix and the database answer. Dev and test config read the database host from `DB_HOST` (default `localhost`).

- [ ] **Step 1: Write the failing check** `deploy/dev/check.sh`: runs `podman compose --env-file deploy/dev/versions.env -f deploy/dev/compose.yaml up -d --wait db`, then `deploy/dev/mix.sh --version` and requires the output to contain `Elixir`, then the same compose command with `exec -T db psql -U postgres -tAc 'select 1'` and requires `1`; prints `ok: elixir` and `ok: db`.
- [ ] **Step 2: Run it.** `bash deploy/dev/check.sh`. Expected: FAIL, `deploy/dev/compose.yaml` not found.
- [ ] **Step 3: Implement.**
  - Pick versions: `podman search --list-tags --limit 500 docker.io/hexpm/elixir` and the official Phoenix installation guide; write `ELIXIR_VERSION`, `OTP_VERSION`, `DEBIAN_VERSION`, `POSTGRES_VERSION` into `versions.env` with a comment naming the evidence. The compose file reads them and uses image `docker.io/hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION}` for `mix`.
  - Write `compose.yaml` and the `mix.sh` wrapper as described under Interfaces.
  - Generate: `mkdir app`, then `deploy/dev/mix.sh archive.install hex phx_new --force`, then `deploy/dev/mix.sh phx.new . --app open_poll_streams --module OpenPollStreams --database postgres --no-mailer` (the `mix` service mounts `app/` at `/work`, so `.` is `app/`), then `deploy/dev/mix.sh phx.gen.release`. If Task 2's generator fails with `--no-mailer`, regenerate without that flag, keep the local mailer adapter that sends nothing, and record a ruling.
  - Dev and test config read `DB_HOST`. Set `baseline.yml` to `stack_folders: [app, deploy, .github]` and drop its "empty at bootstrap" comment.
  - Write `app/AGENTS.md` and `deploy/AGENTS.md` with the headings `Commands` and `Layout`: the commands are the `podman compose` commands and the `deploy/dev` scripts, and `deploy/AGENTS.md` also covers `.github/workflows/`.
- [ ] **Step 4: Verify.** `bash deploy/dev/check.sh` prints `ok: elixir` and `ok: db`. `deploy/dev/mix.sh test` passes (the generated tests). Then prove the volume: create a table with `exec -T db psql`, run `down`, run `up -d --wait db`, and find the table still there.
- [ ] **Step 5: Commit** in three commits: `chore(dev): add the dev compose file for local work` (deploy/dev), `chore(app): generate the Phoenix project and release files and list the stack folders` (app, baseline.yml, config edits), `docs: add AGENTS.md for the app and deploy folders` (the two AGENTS.md files).

### Task 2: Admin sign-in with a password, with no sign-up

**Files:**
- Create: `app/test/open_poll_streams_web/admin_sign_in_test.exs`; generator output under `app/lib/open_poll_streams/accounts/`, `app/lib/open_poll_streams_web/`
- Modify: `app/lib/open_poll_streams_web/router.ex`, the generated login page and layouts

**Interfaces:**
- Produces: `OpenPollStreams.Accounts.create_admin_with_password(attrs :: %{email: String.t(), password: String.t()}) :: {:ok, Admin.t()} | {:error, Ecto.Changeset.t()}` (creates an already confirmed admin); the generated `get_admin_by_email_and_password/2`; the generated on-mount hook that requires an authenticated admin, used by Task 11 (name it as generated and note it in the commit).

- [ ] **Step 1: Write the failing tests** in `admin_sign_in_test.exs` (route names as the generator creates them; `/admins/log-in` expected):

```elixir
test "there is no sign-up page", %{conn: conn} do
  assert get(conn, "/admins/register") |> response(404)
end

test "a seeded admin signs in with the password" do
  {:ok, admin} = Accounts.create_admin_with_password(%{email: "a@example.com", password: "a-long-password-1"})
  conn = post(conn, "/admins/log-in", %{"admin" => %{"email" => "a@example.com", "password" => "a-long-password-1"}})
  assert redirected_to(conn) == "/admin"
  assert admin.confirmed_at
end

test "a wrong password and an unknown email give the same message"
test "no emailed-link sign-in route exists"
```

- [ ] **Step 2: Run.** `deploy/dev/mix.sh test test/open_poll_streams_web/admin_sign_in_test.exs`. Expected: FAIL, `Accounts` is undefined.
- [ ] **Step 3: Implement.** Run `deploy/dev/mix.sh phx.gen.auth Accounts Admin admins` and commit the output untouched. Then implement `create_admin_with_password/1` (sets `confirmed_at`), remove the registration page and route, the emailed-link sign-in and the account-confirmation flow, and the sign-up links in layouts. Keep the generator's default password hashing library unless its page gives a reason to change it, and record a ruling either way. If the generated login page cannot take a password for an admin that was never confirmed by email, add a small password form in the generated code's style and record a ruling.
- [ ] **Step 4: Run** the new tests, then `deploy/dev/mix.sh test`. Expected: all pass.
- [ ] **Step 5: Commit:** `feat(accounts): generate admin authentication` (generator output untouched), then `feat(accounts): password-only admin sign-in and no sign-up`.

### Task 3: The command that creates administrators

**Files:**
- Modify: `app/lib/open_poll_streams/release.ex`
- Create: `app/rel/overlays/bin/create_admins`, `app/test/open_poll_streams/release_test.exs`

**Interfaces:**
- Consumes: `Accounts.create_admin_with_password/1`, `Accounts.get_admin_by_email_and_password/2` (Task 2).
- Produces: `OpenPollStreams.Release.create_admins(emails :: [String.t()]) :: [{String.t(), {:ok, String.t()} | {:error, :already_exists | :invalid}}]` (the `{:ok, password}` is a 20-character one-time password); `OpenPollStreams.Release.create_admins_from_env() :: :ok` (reads `ADMIN_EMAILS`, comma separated, prints `email: password` once per new admin).

- [ ] **Step 1: Write the failing tests:**

```elixir
test "creates a confirmed admin per email and returns a 20-character one-time password" do
  [{"a@example.com", {:ok, pw}}] = Release.create_admins(["a@example.com"])
  assert String.length(pw) == 20
  assert Accounts.get_admin_by_email_and_password("a@example.com", pw)
end
test "an email that already has an admin is skipped" do
  Release.create_admins(["a@example.com"])
  assert [{"a@example.com", {:error, :already_exists}}] = Release.create_admins(["a@example.com"])
end
test "an invalid email creates nothing" do
  assert [{"nope", {:error, :invalid}}] = Release.create_admins(["nope"])
end
test "create_admins_from_env prints each new admin once" # System.put_env + ExUnit.CaptureIO
```

- [ ] **Step 2: Run** `deploy/dev/mix.sh test test/open_poll_streams/release_test.exs`. Expected: FAIL, `create_admins/1` is undefined.
- [ ] **Step 3: Implement** the two functions (password from `:crypto.strong_rand_bytes(15) |> Base.url_encode64()`), and the overlay script modelled on the generated `migrate` script, calling `create_admins_from_env`.
- [ ] **Step 4: Run** the file, then the whole suite. Expected: pass.
- [ ] **Step 5: Commit:** `feat(accounts): add the release command that creates administrators`.

### Task 4: Rate limiting the admin sign-in

**Files:**
- Create: `app/lib/open_poll_streams/rate_limiter.ex`, `app/lib/open_poll_streams_web/plugs/login_rate_limit.ex`, `app/test/open_poll_streams/rate_limiter_test.exs`, `app/test/open_poll_streams_web/login_rate_limit_test.exs`
- Modify: `app/lib/open_poll_streams/application.ex`, `app/lib/open_poll_streams_web/router.ex`

**Interfaces:**
- Produces: `OpenPollStreams.RateLimiter.hit(key :: term, limit :: pos_integer, window_ms :: pos_integer, now_ms :: integer \\ System.monotonic_time(:millisecond)) :: :ok | {:error, :rate_limited, retry_after_ms :: non_neg_integer}`; `RateLimiter.reset(key) :: :ok`. A fixed-window counter in ETS owned by a supervised process.

- [ ] **Step 1: Write the failing tests:**

```elixir
test "allows limit hits in a window and then refuses" do
  for _ <- 1..5, do: assert :ok = RateLimiter.hit({:ip, "1.1.1.1"}, 5, 60_000, 0)
  assert {:error, :rate_limited, _} = RateLimiter.hit({:ip, "1.1.1.1"}, 5, 60_000, 1)
end
test "a new window allows again" do ... hit(key, 5, 60_000, 60_001) -> :ok
test "keys are independent"
test "the sixth sign-in POST from one IP in a minute gets 429"  # login_rate_limit_test
test "a different IP is not affected"
```

- [ ] **Step 2: Run** the two files. Expected: FAIL, `RateLimiter` is undefined.
- [ ] **Step 3: Implement** the limiter and a plug that calls `hit({:login, ip}, 5, 60_000)` on `POST` to the sign-in path only, answering 429 with a plain message, and add both to the application and router. The IP comes from `conn.remote_ip`; Task 13 makes that the real client address behind the proxy.
- [ ] **Step 4: Run** both files and the suite. Expected: pass.
- [ ] **Step 5: Commit:** `feat(accounts): rate limit admin sign-in attempts`.

### Task 5: Polls: schemas, migrations, create, list, get and close

**Files:**
- Create: `app/priv/repo/migrations/<timestamp>_create_polls.exs`, `app/lib/open_poll_streams/polls.ex`, `app/lib/open_poll_streams/polls/poll.ex`, `app/lib/open_poll_streams/polls/poll_option.ex`, `app/test/support/fixtures/polls_fixtures.ex`, `app/test/open_poll_streams/polls_test.exs`

**Interfaces:**
- Consumes: `Accounts.Admin` (Task 2).
- Produces, in `OpenPollStreams.Polls`:
  - `create_poll(admin :: Admin.t(), attrs :: map(), now :: DateTime.t() \\ DateTime.utc_now()) :: {:ok, Poll.t()} | {:error, Ecto.Changeset.t()}`. `attrs` has `question`, `option_labels :: [String.t()]`, `results_visibility`, optional `closes_at`.
  - `change_poll(poll :: Poll.t(), attrs :: map(), now \\ DateTime.utc_now()) :: Ecto.Changeset.t()`
  - `get_poll(id :: String.t()) :: Poll.t() | nil` (options preloaded in `position` order; `nil` for a malformed id)
  - `list_polls() :: [Poll.t()]` (newest first)
  - `close_poll(poll_id :: String.t(), now :: DateTime.t()) :: {:ok, Poll.t()} | {:error, :not_found | :already_closed}`
  - `open?(poll :: Poll.t(), now :: DateTime.t()) :: boolean`
  - `list_pending_closes(now :: DateTime.t()) :: [{poll_id :: String.t(), closes_at :: DateTime.t()}]`
  - `Poll` has a `:binary_id` primary key, `question`, `results_visibility :: :everyone_live | :after_answering | :admins_until_closed` (`Ecto.Enum`), `closes_at`, `closed_at` (`:utc_datetime_usec`), `admin_id`, `options`. `PollOption` has `label`, `position`.

- [ ] **Step 1: Write the failing tests** (`DataCase`):

```elixir
test "create_poll saves the options in order" # option_labels ["Tue","Wed"] -> positions 0, 1
test "a poll needs at least two options"      # {:error, cs}, "should have at least 2 option(s)"
test "more than 20 options are refused"
test "labels must be distinct ignoring case"  # ["Tue","tue"]
test "question over 300 characters or empty is refused"; test "label over 120 characters is refused"
test "results_visibility is required and has no default"
test "closes_at in the past or equal to now is refused"   # review focus 4
test "get_poll returns nil for a malformed id and for an unknown uuid"   # review focus 1
test "open?/2 is false at closed_at, false when closes_at <= now, true otherwise"
test "close_poll sets closed_at once; a second call returns {:error, :already_closed}"
```

- [ ] **Step 2: Run** `deploy/dev/mix.sh test test/open_poll_streams/polls_test.exs`. Expected: FAIL, `Polls` is undefined.
- [ ] **Step 3: Implement** the migration (`polls`, `poll_options` with a unique index on `poll_id, position`), the schemas and the functions. `option_labels` is a virtual field turned into options in the changeset; `get_poll/1` uses `Ecto.UUID.cast/1`.
- [ ] **Step 4: Run** the file and the suite. Expected: pass.
- [ ] **Step 5: Commit:** `feat(polls): add polls with options, create, close and lookup`.

### Task 6: Answers: record, count, and the one place answers are saved

**Files:**
- Create: `app/priv/repo/migrations/<timestamp>_create_answers.exs`, `app/lib/open_poll_streams/polls/answer.ex`
- Modify: `app/lib/open_poll_streams/polls.ex`, `app/test/open_poll_streams/polls_test.exs`

**Interfaces:**
- Consumes: Task 5 functions and fixtures.
- Produces, in `Polls`:
  - `record_answer(poll_id :: String.t(), option_id :: integer | String.t(), now :: DateTime.t() \\ DateTime.utc_now()) :: {:ok, Answer.t()} | {:error, :not_found | :poll_closed | :invalid_option}`
  - `count_answers(poll_id :: String.t()) :: %{integer => non_neg_integer}` (every option of the poll is a key, with 0 when unanswered)
  - `changes_topic() :: String.t()` returning `"poll_changes"`; `record_answer/3` broadcasts `{:poll_changed, poll_id}` on it through `OpenPollStreams.PubSub` after the insert.
  - `Answer` holds `poll_id`, `option_id` and `inserted_at`, nothing about the voter. Index on `(poll_id, option_id)`.

- [ ] **Step 1: Write the failing tests:**

```elixir
test "records an answer and counts it per option, with zeros"
test "refuses an answer to a poll closed by hand, and one past its close time"   # {:error, :poll_closed}
test "refuses an option that belongs to another poll"        # {:error, :invalid_option}, count stays 0
test "refuses a garbage or missing option id and an unknown poll"   # review focus 3
test "two identical submissions create two answers"          # D1
test "50 concurrent answers are all counted"                 # Task.async_stream, shared sandbox
test "broadcasts {:poll_changed, poll_id} on the changes topic"      # subscribe first, assert_receive
```

- [ ] **Step 2: Run** the file. Expected: FAIL, `record_answer/3` is undefined.
- [ ] **Step 3: Implement** the migration, schema and functions. `count_answers/1` is one `GROUP BY` query merged over the poll's options. The answer table has no column that identifies the voter.
- [ ] **Step 4: Run** the file and the suite. Expected: pass.
- [ ] **Step 5: Commit:** `feat(polls): record and count answers in one place`.

### Task 7: Who may see results

**Files:**
- Create: `app/lib/open_poll_streams/polls/visibility.ex`, `app/test/open_poll_streams/polls/visibility_test.exs`

**Interfaces:**
- Produces: `OpenPollStreams.Polls.Visibility.can_see_results?(poll :: Poll.t(), viewer :: :admin | {:voter, answered? :: boolean}, now :: DateTime.t()) :: boolean`, a pure function implementing the table in spec section 5.2.

- [ ] **Step 1: Write the failing test** as a table over all 27 cases (3 settings × open, closed by hand, closed by time × admin, voter who answered, voter who has not):

```elixir
for {setting, state, viewer, expected} <- @table do
  test "#{setting} / #{state} / #{inspect(viewer)} -> #{expected}" do
    assert Visibility.can_see_results?(poll(setting, state), viewer, @now) == expected
  end
end
# @table encodes spec 5.2: admins always true; a closed poll is true for everyone under every setting;
# open: everyone_live true for all; after_answering true only for {:voter, true}; admins_until_closed false for voters.
```

- [ ] **Step 2: Run** the file. Expected: FAIL, `Visibility` is undefined.
- [ ] **Step 3: Implement** the function, using `Polls.open?/2` for the closed test.
- [ ] **Step 4: Run** the file. Expected: 27 tests pass.
- [ ] **Step 5: Commit:** `feat(polls): add the rule for who may see results`.

### Task 8: The tally and the poll cache: count once a second, cache, broadcast

**Files:**
- Create: `app/lib/open_poll_streams/tally.ex`, `app/lib/open_poll_streams/poll_cache.ex`, `app/test/open_poll_streams/tally_test.exs`, `app/test/open_poll_streams/poll_cache_test.exs`
- Modify: `app/lib/open_poll_streams/application.ex`, `app/config/config.exs`, `app/config/test.exs`

**Interfaces:**
- Consumes: `Polls.count_answers/1`, `Polls.changes_topic/0` (Task 6).
- Produces, in `OpenPollStreams.Tally`:
  - `current(poll_id :: String.t()) :: %{counts: %{integer => non_neg_integer}, total: non_neg_integer, counted_at: DateTime.t()}` reads the ETS cache; on a miss it counts once and caches.
  - `totals_topic(poll_id :: String.t()) :: String.t()` returning `"poll:" <> poll_id <> ":totals"`; the message is `{:totals, poll_id, totals}`.
  - `mark_changed(poll_id :: String.t()) :: :ok`. The process also subscribes to the changes topic, so `{:poll_changed, id}` marks a poll changed.
  - Config `:open_poll_streams, :tally_interval_ms` is 1000 (10 in test).
- Also produces `OpenPollStreams.PollCache.fetch(poll_id :: String.t()) :: Poll.t() | nil` (an ETS cache of the poll with its options; `nil` for a malformed id without querying; misses are not cached) and `PollCache.invalidate(poll_id :: String.t()) :: :ok`, so a crowd arriving at one poll does not query the database once per viewer.

- [ ] **Step 1: Write the failing tests** (`async: false`, short interval):

```elixir
test "many answers in one tick give one broadcast with the final totals" do
  subscribe(Tally.totals_topic(poll.id)); for _ <- 1..50, do: Polls.record_answer(poll.id, opt.id)
  assert_receive {:totals, _, %{total: 50}}, 500
  refute_receive {:totals, _, _}, 100        # nothing more until the next change
end
test "a poll with no new answers is not recounted"        # no broadcast on later ticks
test "current/1 on a cold cache counts once, then serves from the cache"   # Repo query telemetry: 1 then 0 queries
test "totals are broadcast only to the totals topic of that poll"
# poll_cache_test.exs:
test "fetch/1 queries the database once per poll, then serves the cache"   # Repo query telemetry
test "fetch/1 returns nil for a malformed id without a query"
test "invalidate/1 makes the next fetch read the database again"
```

- [ ] **Step 2: Run** `deploy/dev/mix.sh test test/open_poll_streams/tally_test.exs`. Expected: FAIL, `Tally` is undefined.
- [ ] **Step 3: Implement** a GenServer that owns a `:named_table, :public, read_concurrency: true` ETS table, keeps a set of changed poll ids, and every interval (`Process.send_after`) recounts each changed poll, writes ETS and broadcasts. Implement `PollCache` the same way (ETS, `read_concurrency: true`). Add both to the supervision tree after PubSub and Repo.
- [ ] **Step 4: Run** the file and the suite. Expected: pass.
- [ ] **Step 5: Commit:** `feat(polls): count changed polls once a second and broadcast the totals`.

### Task 9: Closing: the hand close, the timer, and telling the watchers

**Files:**
- Create: `app/lib/open_poll_streams/close_timer.ex`, `app/test/open_poll_streams/close_timer_test.exs`
- Modify: `app/lib/open_poll_streams/polls.ex`, `app/lib/open_poll_streams/application.ex`, `app/test/open_poll_streams/polls_test.exs`

**Interfaces:**
- Consumes: `Polls.list_pending_closes/1`, `Polls.changes_topic/0`.
- Produces: `Polls.status_topic(poll_id :: String.t()) :: String.t()` returning `"poll:" <> poll_id <> ":status"`; message `{:poll_closed, poll_id}`. `CloseTimer.schedule(poll_id :: String.t(), closes_at :: DateTime.t()) :: :ok`. `close_poll/2` and the timer both broadcast `{:poll_closed, id}` on the status topic and `{:poll_changed, id}` on the changes topic. `create_poll/3` calls `CloseTimer.schedule/2` when `closes_at` is set. `close_poll/2` also calls `PollCache.invalidate/1`.

- [ ] **Step 1: Write the failing tests:**

```elixir
test "close_poll broadcasts {:poll_closed, id} and {:poll_changed, id}"
test "a poll with closes_at 100 ms ahead broadcasts {:poll_closed, id} when the time arrives"  # assert_receive ..., 1000
test "a newly started timer schedules the pending closes already in the database"   # start_supervised with a unique name
test "a poll closed by hand before its close time does not broadcast twice"
test "close_poll invalidates the cached poll"      # PollCache.fetch shows closed_at after the close
```

- [ ] **Step 2: Run** the new file. Expected: FAIL, `CloseTimer` is undefined.
- [ ] **Step 3: Implement** the GenServer (`Process.send_after` per poll; on init it schedules `Polls.list_pending_closes(DateTime.utc_now())`; at fire time it skips a poll that is already closed) and the broadcasts in `close_poll/2`. Closedness is still decided by the clock in `open?/2`, so the timer only wakes watchers.
- [ ] **Step 4: Run** the new file, the polls test and the suite. Expected: pass.
- [ ] **Step 5: Commit:** `feat(polls): wake the watchers when a poll closes`.

### Task 10: The voter page and the answer form

**Files:**
- Create: `app/lib/open_poll_streams_web/live/poll_live/show.ex`, `app/lib/open_poll_streams_web/controllers/poll_answer_controller.ex`, `app/lib/open_poll_streams_web/answered_polls.ex`, `app/test/open_poll_streams_web/live/poll_live_show_test.exs`, `app/test/open_poll_streams_web/controllers/poll_answer_controller_test.exs`, `app/test/open_poll_streams_web/answered_polls_test.exs`
- Modify: `app/lib/open_poll_streams_web/router.ex`

**Interfaces:**
- Consumes: Tasks 5 to 9.
- Produces: routes `live "/p/:id", PollLive.Show` and `post "/p/:id/answer", PollAnswerController, :create` (form field `option_id`); `OpenPollStreamsWeb.AnsweredPolls.add(conn :: Plug.Conn.t(), poll_id :: String.t()) :: Plug.Conn.t()` and `answered?(session :: map, poll_id :: String.t()) :: boolean` (a signed session value holding the last 50 ids). The LiveView assigns `poll`, `totals` and `can_see?`. It always subscribes to `Polls.status_topic/1`, and subscribes to `Tally.totals_topic/1` only while `Visibility.can_see_results?/3` is true, re-checking on `{:poll_closed, id}`. `totals` is `nil` whenever `can_see?` is false.

- [ ] **Step 1: Write the failing tests:**

```elixir
test "everyone_live: a broadcast of totals updates the page"           # counts and percentages appear
test "after_answering: no totals before answering, even after a totals broadcast" do
  assert render(view) =~ "Submit"; refute render(view) =~ "50%"
  assert :sys.get_state(view.pid).socket.assigns.totals == nil     # never held, so never sent
end
test "after_answering: after the answer POST the page shows totals"
test "admins_until_closed: no totals while open, even after answering; totals appear after close_poll"
test "a poll closed while watched shows closed and refuses the form"   # {:poll_closed, id} message
test "an answer POST to a closed poll saves nothing and says the poll is closed"
test "a tampered answer POST saves nothing and does not crash"          # other poll's option, "", "x"; review focus 3
test "an unknown or malformed link gives 404"  # assert_error_sent 404 for /p/not-a-uuid and an unused uuid; focus 1
test "markup in the question and option is escaped"   # "<script>alert(1)</script>" -> "&lt;script&gt;"; focus 2
test "the answer is recorded when the response cookie is dropped, and the next page load does not crash"  # focus 5
test "AnsweredPolls keeps the last 50 ids and answered?/2 reads them"
```

- [ ] **Step 2: Run** the three files. Expected: FAIL, no route matches `/p/:id`.
- [ ] **Step 3: Implement** the controller (`Polls.record_answer/3`, then `AnsweredPolls.add/2`, redirect to `/p/:id` with a flash on success or refusal), the session helper and the LiveView. The LiveView loads the poll with `PollCache.fetch/1`, not `Polls.get_poll/1`, and a viewer who joins gets `Tally.current/1` when allowed, never a fresh count. The controller saves through `Polls.record_answer/3`, which reads the database, so a stale cache can never accept a late answer. Percentages are computed in the view.
- [ ] **Step 4: Run** the three files and the suite. Expected: pass.
- [ ] **Step 5: Commit:** `feat(polls): add the voter page and the answer form`.

### Task 11: The admin pages

**Files:**
- Create: `app/lib/open_poll_streams_web/live/admin/poll_live/{index,new,show}.ex`, `app/test/open_poll_streams_web/live/admin/poll_live_test.exs`
- Modify: `app/lib/open_poll_streams_web/router.ex`

**Interfaces:**
- Consumes: Tasks 2, 5, 8 and 9. Produces routes under the authenticated admin session: `/admin` (`Index`), `/admin/polls/new` (`New`), `/admin/polls/:id` (`Show`). `Show` always subscribes to the totals and status topics, shows the poll's voter link, and has a close button.

- [ ] **Step 1: Write the failing tests:**

```elixir
test "an unauthenticated visit to /admin redirects to sign-in"
test "index lists polls newest first with open or closed"
test "the form has no default results setting and refuses a post without one"
test "the form adds and removes option inputs and labels the close time UTC"
test "a close time in the past is refused with a message"                 # review focus 4
test "markup in a question is shown escaped on index and show"             # review focus 2
test "show always shows live totals, including under admins_until_closed"
test "the close button closes the poll, updates the page, and the voter link then refuses answers"
test "closing twice shows 'already closed' and does not crash"
test "any admin can see and close a poll that another admin posted"
test "there is no edit route for a poll"          # get /admin/polls/:id/edit -> 404
```

- [ ] **Step 2: Run** the file. Expected: FAIL, no route matches `/admin`.
- [ ] **Step 3: Implement** the three LiveViews with `Polls.change_poll/3` driving the form. The close time is a `datetime-local` input read as UTC. Results show the count and the percentage for each option.
- [ ] **Step 4: Run** the file and the suite. Expected: pass.
- [ ] **Step 5: Commit:** `feat(polls): add the admin pages`.

### Task 12: The landing page and the health check

**Files:**
- Create: `app/lib/open_poll_streams/health.ex`, `app/lib/open_poll_streams_web/controllers/health_controller.ex`, `app/test/open_poll_streams/health_test.exs`, `app/test/open_poll_streams_web/controllers/health_controller_test.exs`
- Modify: `app/lib/open_poll_streams_web/router.ex`, the generated home page

**Interfaces:**
- Produces: `OpenPollStreams.Health.check() :: :ok | {:error, term}` (a `SELECT 1` through the repo configured at `Application.get_env(:open_poll_streams, :health_repo, OpenPollStreams.Repo)`); `GET /health` returns 200 `ok`, or 503 when the check fails; `GET /` is a minimal page with the sign-in link and no poll list.

- [ ] **Step 1: Write the failing tests:** `GET /health` is 200 with body `ok`; with `:health_repo` set to a module whose `query/2` returns an error it is 503; `GET /` returns 200, links to the admin sign-in, and links to no poll even when open polls exist.
- [ ] **Step 2: Run** both files. Expected: FAIL.
- [ ] **Step 3: Implement** `Health`, the controller and the route, outside the browser pipeline's session and CSRF needs, and replace the generated home page.
- [ ] **Step 4: Run** both files and the suite. Expected: pass.
- [ ] **Step 5: Commit:** `feat(web): add the landing page and the health check`.

### Task 13: The release image and a local run

**Files:**
- Create: `app/Containerfile` (the generated Dockerfile, renamed), `deploy/local/compose.yaml`, `deploy/local/smoke.sh`
- Modify: `app/lib/open_poll_streams_web/endpoint.ex`, `app/config/runtime.exs`

**Interfaces:**
- Produces: image `open-poll-streams:local`, built from `app/Containerfile`. `deploy/local/compose.yaml` with a `db` service (named volume `local-db-data`), an `app` service (builds the image, `nofile` limit 65536, publishes `127.0.0.1:4000`, takes `DATABASE_URL`, `PHX_HOST=localhost` and `SECRET_KEY_BASE` from the environment at run time, with `SECRET_KEY_BASE` required and never written to a file, and runs `bin/migrate` before `bin/server`) and a `loadtest` service (profile `loadtest`, the Elixir image, entrypoint `mix`, `app/` mounted, `MIX_ENV=dev`, started after `app`). `deploy/local/smoke.sh` exits 0 only if every check passes.

- [ ] **Step 1: Write the failing check** `deploy/local/smoke.sh`: `curl -fsS localhost:4000/health` returns `ok`; `/` returns 200; `/admin` returns a 302 to the sign-in page; a sign-in `POST` with the one-time password printed by `bin/create_admins` (`ADMIN_EMAILS=smoke@example.com`) returns a 302 to `/admin`.
- [ ] **Step 2: Run** `bash deploy/local/smoke.sh`. Expected: FAIL, connection refused.
- [ ] **Step 3: Implement.** `deploy/dev/mix.sh phx.gen.release --docker`, then `git mv app/Dockerfile app/Containerfile` with the content unchanged (record a ruling, since the spec names the generated Dockerfile); `podman compose` builds it. Behind the proxy the client address comes from `Plug.RewriteOn` for `x_forwarded_for`, `x_forwarded_proto` and `x_forwarded_host`, following the official Plug docs; the app container is never published to the network except to the web server container, so the header can be trusted. Write `compose.yaml`; `smoke.sh` exports `SECRET_KEY_BASE="$(openssl rand -base64 48)"`, runs `podman compose -f deploy/local/compose.yaml up -d --build`, waits for `/health`, runs the checks, and ends with `down`, which keeps the volume.
- [ ] **Step 4: Verify.** `bash deploy/local/smoke.sh`. Expected: exit 0. Then bring the stack up with `podman compose -f deploy/local/compose.yaml up -d` (with `SECRET_KEY_BASE` exported) and run `exec app sh -c 'ulimit -n'`, which should print 65536. Rootless Podman may cap it lower, and if it does, report the number actually in force.
- [ ] **Step 5: Commit:** `build(app): add the release Containerfile and the local compose file` (the generated Dockerfile in its own commit first, then the rename and the compose file).

### Task 14: Server files: Quadlet units, web server, backups and deploy script

**Files:**
- Create: `deploy/server/open-poll-streams.network`, `open-poll-streams-db.volume`, `open-poll-streams-db.container`, `open-poll-streams-app.container`, `open-poll-streams-web.container`, `Caddyfile`, `app.env.example`, `backup.sh`, `pg-backup.service`, `pg-backup.timer`, `deploy.sh`, `deploy/server/test-backup.sh`

**Interfaces:**
- Produces: `deploy/server/deploy.sh <image_tag>` (pulls `ghcr.io/chandanbsd/open-poll-streams:<image_tag>`, writes the tag into the app's env file, runs `bin/migrate` in a one-off container, restarts the app unit, calls `/health`, exits non-zero if it fails; rolling back means running it with an earlier tag); `deploy/server/backup.sh` (`pg_dump` to a gzip file in `BACKUP_DIR`, then runs `BACKUP_COPY_COMMAND`, and fails loudly if that variable is unset); `app.env.example` lists `DATABASE_URL`, `SECRET_KEY_BASE`, `PHX_HOST`, `ADMIN_EMAILS`, `SITE_ADDRESS` with no real values. The app and database containers sit on the private network and only the web container publishes ports 80 and 443. The app unit sets a raised open-file limit.

- [ ] **Step 1: Write the failing check** `deploy/server/test-backup.sh`: starts the dev database with `podman compose --env-file deploy/dev/versions.env -f deploy/dev/compose.yaml up -d --wait db`, creates a table with one row through `exec -T db psql`, runs `BACKUP_COPY_COMMAND=true bash deploy/server/backup.sh`, restores the dump into a scratch database, and requires the row back; also runs `bash -n` on every script.
- [ ] **Step 2: Run** `bash deploy/server/test-backup.sh`. Expected: FAIL, `backup.sh` is missing.
- [ ] **Step 3: Implement** the files. `backup.sh` runs `pg_dump` inside the container named by `DB_CONTAINER`, which defaults to the database unit's container; the test passes the compose database container's name. Do not set `AutoUpdate` on any unit: `deploy.sh` is the only way an image changes. Caddy takes its domain from `SITE_ADDRESS`, and its access logs roll over and keep at most 7 days.
- [ ] **Step 4: Verify.** `bash deploy/server/test-backup.sh` passes. Validate the Quadlet files with the generator's dry-run inside the Podman machine (`podman machine ssh`, find the generator with `find / -name 'podman-system-generator' 2>/dev/null`); if it is not there, say the units are unverified until the server exists.
- [ ] **Step 5: Commit:** `build(deploy): add the Quadlet units, web server config, backups and deploy script`.

### Task 15: The GitHub workflows

**Files:**
- Create: `.github/workflows/ci.yml`, `.github/workflows/image.yml`, `.github/workflows/deploy.yml`

**Interfaces:**
- Produces: `ci.yml` (on `pull_request` and `workflow_dispatch`, on `ubuntu-24.04`): first runs `podman compose version` (failing clearly if there is no provider), then `podman compose --env-file deploy/dev/versions.env -f deploy/dev/compose.yaml up -d --wait db`, then `deploy/dev/mix.sh` for `format --check-formatted`, `compile --warnings-as-errors`, `test` and `hex.audit`, so CI and local work use the same compose file. GitHub's runner lists Docker Compose 2.38.2 and no `podman-compose`. If `podman compose` cannot use the runner's Docker Compose, stop and bring the choice back to the Software Engineer instead of switching provider. `image.yml` (on `push` to `main` and `workflow_dispatch`): builds with `podman build -f app/Containerfile`, logs in to `ghcr.io` with `GITHUB_TOKEN` (`permissions: packages: write`), and pushes `ghcr.io/chandanbsd/open-poll-streams:<git sha>` and `:main`. `deploy.yml` (`workflow_dispatch`, input `image_tag`, `environment: production`): connects over SSH with the environment secrets `DEPLOY_HOST`, `DEPLOY_USER` and `DEPLOY_SSH_KEY` and runs `deploy.sh <image_tag>`.

- [ ] **Step 1: Write the failing check:** `podman run --rm -v "$PWD":/repo -w /repo docker.io/rhysd/actionlint:latest` over `.github/workflows`. Expected now: FAIL, no workflow files.
- [ ] **Step 2: Run it** and confirm that failure.
- [ ] **Step 3: Implement** the three workflows exactly as described above.
- [ ] **Step 4: Verify.** The actionlint run exits 0. Run the same four mix commands locally through `deploy/dev/mix.sh` and confirm they pass. The workflows themselves can only be proven on GitHub, once PRs exist and a merge and a server exist; say so in the report.
- [ ] **Step 5: Commit:** `ci: add the check, image and deploy workflows`.

### Task 16: The local load test

**Files:**
- Create: `app/lib/mix/tasks/poll.loadtest.ex`, `app/lib/open_poll_streams/load_test/{viewer,report,guard}.ex`, `app/test/open_poll_streams/load_test/{viewer,report,guard}_test.exs`, `deploy/loadtest/results/` (raw output)
- Modify: `app/mix.exs` (a `mint_web_socket` dependency with `only: [:dev, :test]`)

**Interfaces:**
- Produces: `mix poll.loadtest --url URL --poll ID --viewers N --answers-per-second R --duration SECONDS` prints connected viewers, join failures, update lag percentiles, and captures `podman stats --no-stream` for the app container. `LoadTest.Guard.local?(url :: String.t()) :: boolean` is true only for `localhost`, `127.0.0.1` and `app` (the compose service name); the task refuses any other host unless the environment variable `LOADTEST_ALLOW_HOSTED` equals `yes-the-software-engineer-said-go`. `LoadTest.Viewer.join_params(html :: String.t()) :: {:ok, %{session: String.t(), static: String.t(), id: String.t(), csrf: String.t()}} | :error`. `LoadTest.Report.percentiles(values :: [number], ps :: [number]) :: %{number => number}`.

- [ ] **Step 1: Write the failing tests:**

```elixir
test "Guard.local? accepts localhost, 127.0.0.1 and app and refuses https://example.com"
test "the task refuses a hosted URL without the go variable"
test "Report.percentiles([1,2,3,4,5,6,7,8,9,10], [50,95,99]) == %{50 => 5, 95 => 10, 99 => 10}"
test "Viewer.join_params reads the session, static, id and csrf values from a real voter page"  # page from ConnCase get
```

- [ ] **Step 2: Run** the new files. Expected: FAIL, modules undefined.
- [ ] **Step 3: Implement** the modules. A viewer fetches the voter page, parses `join_params/1`, opens the LiveView websocket with `Mint.WebSocket` using the join message the LiveView JS client sends (read the LiveView JS client source in `deps/phoenix_live_view/assets` for the exact frame), and records when each totals update arrives. The answer generator posts to `/p/:id/answer` at the given rate. Lag is measured as the time from the generator's Nth answer until a sampled viewer first shows total of at least N.
- [ ] **Step 4: Verify.** Run the unit tests. Then against the stack in `deploy/local/compose.yaml`, through its `loadtest` service with `--url http://app:4000`: 10 viewers, then 1,000, then 10,000, saving each run's output in `deploy/loadtest/results/`. Check the Podman machine's memory before the 10,000 run, and stop and ask the Software Engineer before changing it (`podman machine set --memory`). The result is reported and is not a release gate; say that the generator and the app share one machine.
- [ ] **Step 5: Commit:** `test(loadtest): add the local load test with a guard against hosted targets`, and the raw outputs as `chore(loadtest): add the first local results`.

### Task 17: The acceptance sweep

**Files:** none created.

- [ ] **Step 1: Walk spec section 6.** For each of its seven items, run the command or test that proves it and write the command and result into the report: Tasks 11 and 3 (item 1), Task 6 (item 2), Task 10 (item 3), Task 16 (item 4), Task 13 and 15 (item 5), and item 6 as "waiting for the Software Engineer to provide a server".
- [ ] **Step 2: Presence check by hand.** `git diff --name-only main...HEAD` lists every changed dependency manifest, migration and interface file; for each, find the spec section that covers the decision (the spec's Approaches are the record) or a ruling.
- [ ] **Step 3: Run everything once more:** `deploy/dev/mix.sh test`, `deploy/dev/mix.sh format --check-formatted`, `deploy/dev/mix.sh compile --warnings-as-errors`, `bash deploy/dev/check.sh`, `bash deploy/local/smoke.sh`, `bash deploy/server/test-backup.sh`. Expected: all exit 0. Then check that no secret is in the repository or the image: `git grep -nE 'SECRET_KEY_BASE=[A-Za-z0-9+/]{20,}'` prints nothing, and `podman run --rm --entrypoint env open-poll-streams:local` does not list `SECRET_KEY_BASE`.
- [ ] **Step 4: Push** the build branch for review, give the links, and report in the baseline's five parts. The change description says that descriptive docs are deferred to the docs section.
