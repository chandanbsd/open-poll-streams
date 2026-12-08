# Creating and closing polls
covers: posting a poll with options and UTC close time, scheduling automatic closure, and closing a poll manually

Follows [Closing a poll (manual or scheduled)](../architecture/README.md#closing-a-poll-manual-or-scheduled).

## The flow

```mermaid
flowchart LR
    ADM["Admin in /admin/polls/new"] -->|"phx-change / phx-submit"| NEW["Admin.PollLive.New"]
    NEW -->|"LocalDatetime.to_utc/1"| POL["Polls.create_poll/3"]
    POL -->|"Repo.transact: polls + poll_options"| DB[("PostgreSQL")]
    POL -->|"after commit"| CT["CloseTimer.schedule/2"]
    CT -->|":fire at closes_at"| BC["Polls.broadcast_closed/1"]
    SHOW["Admin.PollLive.Show<br/>phx-click close"] -->|"Polls.close_poll/2"| DB
    SHOW -->|"invalidate PollCache + cancel CloseTimer"| BC
```

Creating a poll writes the `polls` row and its ordered `poll_options` in one database transaction, then arms `CloseTimer` only after the commit succeeds. A poll ends either when `DateTime.utc_now()` reaches `closes_at` (detected by `CloseTimer` to wake watchers, and enforced by `Polls.open?/2` even without a write) or when any admin clicks **Close poll** to write `closed_at`.

## Walkthrough

### 1. Dynamic option rows and UTC validation in LiveView

`OpenPollStreamsWeb.Admin.PollLive.New` (`app/lib/open_poll_streams_web/live/admin/poll_live/new.ex`) keeps the option rows in `@labels` (initialized to 2 empty strings) alongside `@form = to_form(changeset, as: "poll")`. Adding or removing option inputs updates `@labels` via `phx-click="add_option"` / `"remove_option"` while enforcing `@min_options` (2) and `@max_options` (20).

Because HTML `<input type="datetime-local">` sends `YYYY-MM-DDTHH:MM` with no time zone offset, `LocalDatetime.to_utc/1` (`app/lib/open_poll_streams_web/admin/local_datetime.ex`) parses the string explicitly as `"Etc/UTC"` and rejects any value carrying a zone suffix or invalid calendar digits:

```elixir
# app/lib/open_poll_streams_web/admin/local_datetime.ex
defp parse(text) do
  text = if String.length(text) == 16, do: text <> ":00", else: text

  case NaiveDateTime.from_iso8601(text) do
    {:ok, naive} -> {:ok, DateTime.from_naive!(naive, "Etc/UTC")}
    {:error, _} -> :error
  end
end
```

### 2. Schema validation and single-transaction creation

`OpenPollStreams.Polls.Poll.changeset/3` (`app/lib/open_poll_streams/polls/poll.ex`) trims `:question` (max 300 codepoints, no NUL bytes), validates `:results_visibility` against `Ecto.Enum` (`:everyone_live`, `:after_answering`, `:admins_until_closed`), checks `closes_at > now`, and normalizes virtual `:option_labels` by stripping leading and trailing blank rows while rejecting blank rows in the middle, duplicates (case-insensitive), NUL characters, or labels over 120 codepoints:

```elixir
# app/lib/open_poll_streams/polls.ex
Repo.transact(fn ->
  with {:ok, poll} <- Repo.insert(changeset) do
    stamp = DateTime.utc_now(:second)
    rows =
      for {label, position} <- Enum.with_index(changeset.changes.option_labels) do
        %{poll_id: poll.id, label: label, position: position, inserted_at: stamp, updated_at: stamp}
      end
    Repo.insert_all(PollOption, rows)
    {:ok, preload_options(poll)}
  end
end)
|> schedule_close()
```

New to Ecto: `Repo.transact/1` wraps the anonymous function in a PostgreSQL transaction; returning `{:ok, value}` commits and `{:error, reason}` rolls back. `schedule_close/1` runs outside the transaction so `CloseTimer` never schedules a poll whose insert rolled back.

### 3. Chunked scheduling and safe wake-ups in `CloseTimer`

On boot (when `:close_timer_rescan` is `true`, disabled in `:test` so `CloseTimer` never queries outside Ecto's test sandbox), `CloseTimer.init/1` returns `{:continue, :rescan}` and arms every open poll with `closes_at > now`.

BEAM's `Process.send_after/3` rejects timeouts above `4_294_967_295` ms (~49.7 days), while a poll's `closes_at` can be years ahead. `CloseTimer` (`app/lib/open_poll_streams/close_timer.ex`) therefore caps each timer at `@default_max_delay_ms` (`86_400_000` ms, 24 hours) and attaches a unique `make_ref()` token:

```elixir
# app/lib/open_poll_streams/close_timer.ex
def handle_info({:fire, poll_id, closes_at, token}, state) do
  case state.timers do
    %{^poll_id => {_timer, ^token}} ->
      state = disarm(state, poll_id)
      if remaining_ms(closes_at) > 0 do
        {:noreply, arm(state, poll_id, closes_at)}
      else
        {:noreply, wake(state, poll_id, closes_at)}
      end
    _stale ->
      {:noreply, state}
  end
end
```

New to Elixir: the pin operator `^` inside `%{^poll_id => {_timer, ^token}}` asserts equality against existing variables rather than rebinding them—ignoring stale timer messages that raced with a `cancel/2` or reschedule. When `remaining_ms/1` reaches `0`, `wake/3` re-reads the poll from PostgreSQL and broadcasts `{:poll_closed, poll_id}` plus `{:poll_changed, poll_id}` only if `closed_at` is still `nil`.

### 4. Manual close and atomic state transition

In `Admin.PollLive.Show` (`app/lib/open_poll_streams_web/live/admin/poll_live/show.ex`), clicking **Close poll** triggers `Polls.close_poll(poll_id, DateTime.utc_now())` (`app/lib/open_poll_streams/polls.ex`):

```elixir
# app/lib/open_poll_streams/polls.ex
query = from p in Poll, where: p.id == ^uuid and is_nil(p.closed_at), select: p

case Repo.update_all(query, set: [closed_at: now]) do
  {1, [poll]} ->
    invalidate_cache(poll.id)
    broadcast_closed(poll.id)
    CloseTimer.cancel(poll.id)
    {:ok, preload_options(poll)}
```

The `WHERE is_nil(p.closed_at)` predicate makes the update atomic: if two admins click **Close poll** simultaneously, PostgreSQL updates one row (`{1, [poll]}`) and the second receives `{0, _}`, returning `{:error, :already_closed}` rather than overwriting `closed_at`. Notice `PollCache.invalidate/1` runs after the commit and before `broadcast_closed/1` so connected LiveViews reloading from `PollCache` see `closed_at` set.

## Alternatives and why this one

- **Clock check (`Polls.open?/2`) without writing `closed_at` on `closes_at` vs. background cron setting `closed_at`:** `close_timer.ex` `@moduledoc` explicitly states the timer never writes closedness because `Polls.open?/2` decides closedness from `closed_at` or `closes_at <= now`; this guarantees answers past `closes_at` are rejected immediately even if `CloseTimer` has not fired yet.
- **24-hour chunked `Process.send_after/3` vs. polling the database every minute:** `close_timer.ex` notes `Process.send_after/3` cannot exceed 49.7 days, so chunking avoids periodic DB polling while handling arbitrary future timestamps.
- **Explicit UTC input (`LocalDatetime`) vs. browser timezone offset JS hook:** `local_datetime.ex` notes the form labels say `"UTC"` and rejects zoned strings rather than guessing (`inferred`: keeps the form free of client JavaScript and avoids ambiguous DST local times).
- **Immutable `Poll` without an update changeset vs. editable questions/visibility:** `poll.ex` `@doc` explains there is deliberately no update changeset because results visibility must not change after posting (otherwise voters who answered under one promise could see or lose visibility unexpectedly).

## Pitfalls and failure modes

- **Boot-time `:rescan` without DB readiness:** `CloseTimer.handle_continue(:rescan, state)` calls `Polls.list_pending_closes/1` without a `rescue`, so if PostgreSQL is unreachable at boot the supervisor restarts `CloseTimer` (`close_timer.ex`).
- **Database failure at `:fire` time:** If PostgreSQL fails when a timer fires, `CloseTimer` retries up to 5 times every `:close_timer_retry_ms` (`1_000` ms) and then gives up with a `Logger.error/1` (`close_timer.ex`). After 5 failed retries, an open voter page stays showing `"Open"` until refreshed, though `Polls.record_answer/3` still rejects submissions.
- **Double-submit on `/admin/polls/new`:** Because `PollLive.New` inserts a new UUID primary key on each `"save"` event without an idempotency token, triggering two submits before `push_navigate` completes creates two polls (`poll_live/new.ex`).
- **Admin index does not live-update:** `Admin.PollLive.Index` reads `Polls.list_polls/0` and `now` only on `mount/3`, without subscribing to PubSub (`admin/poll_live/index.ex`).
- **Hand-closed poll wording on admin view:** When a poll with a future `closes_at` is closed manually, `Admin.PollLive.Show` renders `"Closed"` followed by `"· closes <time> UTC"` because the template renders `@poll.closes_at` whenever non-nil (`admin/poll_live/show.ex` lines 25-28; note `PollLive.Show` gates that span on `@open? and @poll.closes_at`).

## Practice

1. Why does `Poll.changeset/3` pass `empty_values: []` when casting `:option_labels`?
   Expected answer: By default Ecto drops `""` values when casting arrays; `empty_values: []` keeps blank strings so `normalize_option_labels/1` can trim padding ends while still catching blank rows between filled options (`app/lib/open_poll_streams/polls/poll.ex` line 41-42).
2. What happens if `Polls.close_poll/2` is called on a poll whose `PollCache.invalidate/1` call times out after 30 s?
   Expected answer: `invalidate_cache/1` catches `:exit`, logs an error, dispatches `PollCache.invalidate_later/1` (an async `GenServer.cast`), and `close_poll/2` proceeds with `broadcast_closed/1` and `CloseTimer.cancel/1` (`app/lib/open_poll_streams/polls.ex` lines 113-119).
3. Trace what `LocalDatetime.to_utc("2026-12-08T10:00Z")` returns and why.
   Expected answer: `:error`, because `@pattern` (`\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2})?\z`) rejects strings carrying a zone suffix (`app/lib/open_poll_streams_web/admin/local_datetime.ex`).
