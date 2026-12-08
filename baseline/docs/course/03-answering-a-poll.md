# Answering a poll
covers: opening `/p/:id` via `PollCache`, submitting an answer over plain POST, and recording it atomically without voter identity

Follows [Answering a poll and pushing live totals](../architecture/README.md#answering-a-poll-and-pushing-live-totals).

## The flow

```mermaid
flowchart LR
    V["Voter Browser"] -->|"GET /p/:id"| LV["PollLive.Show<br/>(Layouts.voter)"]
    LV -->|"PollCache.fetch/1"| PC["PollCache (ETS)"]
    V -->|"POST /p/:id/answer"| CTRL["PollAnswerController.create/2"]
    CTRL -->|"Polls.record_answer/3"| DB[("PostgreSQL<br/>INSERT ... SELECT")]
    DB -->|"{1, [answer]}"| PS["PubSub: poll_changes"]
    CTRL -->|"AnsweredPolls.add/2 + 302"| V
```

Opening a poll reads immutable metadata from `PollCache`'s ETS table (one DB read per poll, shared across all concurrent visitors). Submitting an answer posts a standard CSRF-protected HTML form to `PollAnswerController`, which executes a single conditional `INSERT ... SELECT` in PostgreSQL, records the poll ID in the browser's signed session cookie, and redirects back to `/p/:id`.

## Walkthrough

### 1. Caching immutable poll metadata in `PollCache`

When thousands of visitors open `/p/:id` at once, `PollLive.Show.mount/3` (`app/lib/open_poll_streams_web/live/poll_live/show.ex`) calls `PollCache.fetch(id)` (`app/lib/open_poll_streams/poll_cache.ex`):

```elixir
# app/lib/open_poll_streams/poll_cache.ex
def fetch(poll_id) do
  case Ecto.UUID.cast(poll_id) do
    {:ok, id} -> lookup(id) || GenServer.call(__MODULE__, {:fill, id}, 10_000)
    :error -> nil
  end
end
```

`PollCache` owns a `:protected` ETS table—any process can read from it (`lookup(id)` runs directly in the LiveView process), while only the `PollCache` `GenServer` writes or deletes rows. On a cache miss, concurrent callers serialize through `handle_call({:fill, id}, ...)`, which re-checks `lookup(id)` first so only the first caller queries PostgreSQL (`Polls.get_poll/1`). Unknown or malformed IDs return `nil` without caching, causing `PollLive.Show` to raise `Ecto.NoResultsError` (rendered as HTTP 404 without admin navigation).

### 2. Separating voter chrome from admin navigation

In `app/lib/open_poll_streams_web/router.ex`, `/p/:id` and `/p/:id/answer` sit outside every `live_session` and pipe through `[:browser, :voter]`. The `:voter` pipeline sets `assign(conn, :voter_page, true)`. `root.html.heex` checks `:if={!assigns[:voter_page] && @current_scope}` so even a signed-in administrator testing a voter link sees no admin menu bar, and `PollLive.Show` wraps its template in `<Layouts.voter>` (`app/lib/open_poll_streams_web/components/layouts.ex`).

### 3. Atomic `INSERT ... SELECT` in `Polls.record_answer/3`

Rather than reading the poll, checking openness in Elixir, and running a separate `INSERT` (or taking a `SELECT ... FOR UPDATE` row lock), `Polls.record_answer/3` (`app/lib/open_poll_streams/polls.ex`) sends a single `INSERT ... SELECT` query via `Repo.insert_all/3`:

```elixir
# app/lib/open_poll_streams/polls.ex
source =
  from o in PollOption,
    join: p in Poll,
    on: p.id == o.poll_id,
    where: o.id == ^option_int and p.id == ^poll_uuid and is_nil(p.closed_at),
    where: is_nil(p.closes_at) or p.closes_at > ^now,
    select: %{
      id: type(fragment("gen_random_uuid()"), :binary_id),
      poll_id: p.id,
      option_id: o.id,
      inserted_at: type(^now, :utc_datetime_usec)
    }

case Repo.insert_all(Answer, source, returning: true) do
  {1, [answer]} -> ...
  {0, _} -> {:error, refusal_reason(poll_uuid, now)}
end
```

PostgreSQL inserts the row only when `option_id` belongs to `poll_id`, `closed_at` is `NULL`, and `closes_at` is either `NULL` or still in the future. If `{0, _}` rows insert, `refusal_reason/2` inspects the poll to classify `:not_found`, `:poll_closed`, or `:invalid_option`—only `:not_found` raises `Ecto.NoResultsError` (404), while closed/invalid submissions redirect back to `/p/:id` with a flash message. Notice `Answer` (`app/lib/open_poll_streams/polls/answer.ex`) stores only `id`, `poll_id`, `option_id`, and `inserted_at`: no voter IP, session, or user ID.

### 4. Signed `"answered_polls"` session cookie and CSRF 403 handling

On `{:ok, answer}`, `PollAnswerController.create/2` (`app/lib/open_poll_streams_web/controllers/poll_answer_controller.ex`) calls `AnsweredPolls.add(conn, answer.poll_id)` (`app/lib/open_poll_streams_web/answered_polls.ex`):

```elixir
# app/lib/open_poll_streams_web/answered_polls.ex
def add(conn, poll_id) do
  ids = conn |> get_session(@key) |> ids()
  put_session(conn, @key, Enum.take([poll_id | List.delete(ids, poll_id)], @max))
end
```

This keeps the 50 most recently answered poll UUIDs in the signed Phoenix session cookie solely to unlock `:after_answering` results for that browser. Because `POST /p/:id/answer` goes through `:protect_from_forgery`, browsers blocking cookies fail CSRF validation with HTTP `403`. `OpenPollStreamsWeb.ErrorHTML.render("403.html", ...)` (`app/lib/open_poll_streams_web/controllers/error_html.ex`) renders a clear explanation ("Allow cookies for this site, go back and try again") and validates a 36-character UUID via `Ecto.UUID.cast/1` before offering a **Back to the poll** link.

## Alternatives and why this one

- **Single `INSERT ... SELECT` without lock vs. `SELECT ... FOR UPDATE` or application-level check:** `polls.ex` `@doc` explains that a row lock on `polls` would serialize every concurrent answer on a hot poll, while an unguarded read-then-insert would accept answers long after close; the single statement trades only a narrow concurrent commit race for high write throughput.
- **Plain HTTP `POST /p/:id/answer` vs. LiveView `phx-submit` event:** `inferred`: a standard HTTP POST updates the signed session cookie (`AnsweredPolls.add/2`) directly via `Set-Cookie` and allows submitting an answer even if a visitor's WebSocket connection failed or has not finished upgrading.
- **Unlimited repeat answers (`answers` stores no voter key) vs. IP or cookie deduplication:** `polls.ex` `@doc` and `answered_polls.ex` `@moduledoc` state that every submission counts and `AnsweredPolls` is not identity (`inferred`: anonymous voting with no tracking avoids storing voter IPs or blocking shared networks such as classrooms or offices).
- **Protected ETS cache without `nil` caching vs. querying PostgreSQL per mount or caching misses:** `poll_cache.ex` `@moduledoc` explains that caching immutable metadata makes a crowd opening one poll cost one database read; not caching `nil` misses prevents arbitrary invalid UUID requests from growing ETS indefinitely (`poll_cache.ex`).

## Pitfalls and failure modes

- **Flood of random valid UUIDs hits `PollCache`:** Because unknown valid UUIDs are not cached as `nil`, every `GET /p/<random-uuid>` queues a `Polls.get_poll/1` query through the single `PollCache` `GenServer`, which can delay legitimate cache fills or `invalidate/1` calls (`poll_cache.ex`).
- **Narrow close race:** As noted in `polls.ex`, an `INSERT ... SELECT` statement whose snapshot started just before `Polls.close_poll/2` committed can still insert one answer in PostgreSQL.
- **50-poll cap in cookie:** A browser answering more than 50 distinct `:after_answering` polls drops the oldest poll ID from `"answered_polls"` (`answered_polls.ex`).
- **All HTML 403s show the cookie message:** `ErrorHTML.render("403.html", ...)` assumes any 403 is a CSRF cookie error (`error_html.ex` comment).
- **Missing `option_id` validation bypasses client `required`:** If someone posts without choosing a radio option (e.g., crafted request), `Polls.record_answer/3` classifies missing/non-integer/foreign option IDs as `:invalid_option` (or `:poll_closed` if closed) and redirects with `"Please choose one of the options."` (`poll_answer_controller.ex`).

## Practice

1. Why does `ErrorHTML.poll_path/1` require `byte_size(id) == 36` before calling `Ecto.UUID.cast(id)`?
   Expected answer: `Ecto.UUID.cast/1` also accepts a raw 16-byte binary, so any 16-character URL path segment would pass validation without the length check (`app/lib/open_poll_streams_web/controllers/error_html.ex` lines 64-67).
2. What status code and response does `POST /p/not-a-uuid/answer` return?
   Expected answer: With a valid CSRF token, `Polls.record_answer/3` returns `{:error, :not_found}` and `PollAnswerController.create/2` raises `Ecto.NoResultsError`, producing HTTP 404 (`app/lib/open_poll_streams_web/controllers/poll_answer_controller.ex` line 32).
3. Why does `Polls.record_answer/3` check `cast_option_id(option_id)` BEFORE querying `PollOption` in SQL, and what happens when `"abc"` is passed to an already closed poll?
   Expected answer: `cast_option_id/1` rejects non-integer strings (`{:error, :bad_option}`), and `refusal_reason(poll_uuid, now)` still checks `Polls.open?/2` first, returning `{:error, :poll_closed}` rather than `:invalid_option` (`app/lib/open_poll_streams/polls.ex` lines 175-178 and 239-244).
