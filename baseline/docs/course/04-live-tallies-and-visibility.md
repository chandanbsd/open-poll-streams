# Live tallies and results visibility
covers: batching answer counts once per tick in `Tally`, broadcasting over PubSub, and server-gated visibility in LiveView

Follows [Viewing a poll and enforcing results visibility](../architecture/README.md#viewing-a-poll-and-enforcing-results-visibility).

## The flow

```mermaid
flowchart LR
    ANS["record_answer or close"] -->|"{:poll_changed, id}"| PC["PubSub: poll_changes"]
    PC -->|"handle_info"| SET["Tally state.changed (MapSet)"]
    TICK["Process.send_after :tick<br/>1000 ms default"] -->|"recount_changed/1"| CNT["Polls.count_answers/1"]
    CNT -->|"write ETS"| ETS["ETS :Tally"]
    CNT -->|"{:totals, id, totals}"| PT["PubSub: poll:<id>:totals"]
    PT -->|"if can_see? == true"| LV["PollLive.Show & Admin.PollLive.Show"]
```

Answers never broadcast totals individually; `Polls` emits `{:poll_changed, poll_id}` to `"poll_changes"`, which `Tally` coalesces into a `MapSet` and recounts at most once every `:tally_interval_ms` (`1000` ms in dev/prod, `10` ms in test). On the viewer side, `PollLive.Show` checks `Visibility.can_see_results?/3` before subscribing to `"poll:<id>:totals"` or storing `@totals`, keeping hidden counts out of the client's DOM and socket assigns.

## Walkthrough

### 1. Tick-based coalescing in `OpenPollStreams.Tally`

`OpenPollStreams.Tally` (`app/lib/open_poll_streams/tally.ex`) subscribes to `Polls.changes_topic()` (`"poll_changes"`) at boot and schedules `:tick` every `:tally_interval_ms`. When `{:poll_changed, poll_id}` arrives, `Tally` inserts the canonical UUID into `state.changed` (a `MapSet`) without querying the database immediately. When `:tick` fires, each changed poll is counted once:

```elixir
# app/lib/open_poll_streams/tally.ex
defp recount_changed(%{changed: changed} = state) do
  %{state | changed: changed |> Enum.reject(&recount/1) |> MapSet.new()}
end
```

`recount/1` calls `Polls.count_answers(id)`, writes `%{counts: counts, total: sum, counted_at: DateTime.utc_now()}` into the public `:ets` table `OpenPollStreams.Tally`, and broadcasts `{:totals, id, totals}` on `totals_topic(id)` (`"poll:" <> poll_id <> ":totals"`). Because `recount/1` returns `true` when done and `false` on error, `Enum.reject(&recount/1)` retains failed polls in `state.changed` for automatic retry on the next tick.

### 2. Single-flight cold cache fills via `Tally.current/1`

When a LiveView mounts, it reads `Tally.current(poll.id)`:

```elixir
# app/lib/open_poll_streams/tally.ex
def current(poll_id) do
  case Ecto.UUID.cast(poll_id) do
    {:ok, id} -> lookup(id) || fill(id)
    :error -> empty_totals()
  end
end
```

If ETS already holds totals, `lookup(id)` returns immediately in the caller's process without touching the `Tally` `GenServer`. On a cold cache, callers call `GenServer.call(__MODULE__, {:fill, id}, 10_000)`, where `handle_call({:fill, id}, ...)` re-checks `lookup(id)` first so a crowd of simultaneous initial viewers causes only one `GROUP BY` query.

### 3. Pure visibility rules in `OpenPollStreams.Polls.Visibility`

`OpenPollStreams.Polls.Visibility.can_see_results?/3` (`app/lib/open_poll_streams/polls/visibility.ex`) expresses the matrix via Elixir pattern matching and guards:

```elixir
# app/lib/open_poll_streams/polls/visibility.ex
def can_see_results?(%Poll{}, :admin, _now), do: true

def can_see_results?(%Poll{} = poll, {:voter, answered?}, now) when is_boolean(answered?) do
  not Polls.open?(poll, now) or open_poll_voter_sees?(poll.results_visibility, answered?)
end

defp open_poll_voter_sees?(:everyone_live, _answered?), do: true
defp open_poll_voter_sees?(:after_answering, answered?), do: answered?
defp open_poll_voter_sees?(:admins_until_closed, _answered?), do: false
```

Passing an invalid viewer shape raises `FunctionClauseError` instead of falling through (`visibility_test.exs`).

### 4. Subscribing safely and guarding LiveView assigns

In `PollLive.Show` (`app/lib/open_poll_streams_web/live/poll_live/show.ex`), `mount/3` subscribes to `Polls.status_topic(poll.id)` (using `poll.id`, the canonical lowercase UUID from `PollCache`, never the raw URL param), then runs `assign_poll/2`:

```elixir
# app/lib/open_poll_streams_web/live/poll_live/show.ex
defp assign_totals(%{assigns: %{can_see?: true, poll: poll}} = socket) do
  socket
  |> subscribe_totals()
  |> assign(:totals, Tally.current(poll.id))
end

defp assign_totals(socket), do: assign(socket, :totals, nil)
```

Crucially, `subscribe_totals/1` subscribes to `"poll:<id>:totals"` *before* calling `Tally.current(poll.id)` so no broadcast between the ETS read and topic subscription can be missed. If `can_see?` is `false`, the socket never subscribes to `totals_topic`, keeps `@totals` as `nil`, and guards `handle_info({:totals, poll_id, totals}, socket)` on `socket.assigns.can_see?` so hidden totals are never held or pushed over the WebSocket. When `{:poll_closed, poll_id}` arrives later (either from a manual close or `CloseTimer`), `PollLive.Show` re-fetches from `PollCache`, re-evaluates `assign_poll/2`, and transitions `can_see?` to `true`, subscribing and rendering the final totals.

## Alternatives and why this one

- **Tick-batched `MapSet` recount (`:tally_interval_ms`) vs. broadcasting on every answer:** `tally.ex` `@moduledoc` and `config.exs` specify recounting at most once per 1,000 ms interval per changed poll (`inferred`: prevents N answers/sec from triggering N×M WebSocket broadcasts and `GROUP BY` queries across thousands of viewers).
- **SQL `GROUP BY` in `count_answers/1` vs. persistent running total columns or in-memory counters:** `inferred`: `GROUP BY` on `answers(poll_id, option_id)` keeps `answers` as a single source of truth with zero counter-drift bugs at Phase 1 scale, at the cost of recounting a poll's rows each changed tick.
- **Server-side `@totals = nil` + conditional `totals_topic` subscription vs. hiding `#results` with CSS/JS:** `poll_live/show.ex` `@moduledoc` explicitly notes totals are held only while `can_see?` is `true` so a viewer who may not see results is never sent them in HTML or WebSocket diffs.
- **Subscribing before reading `Tally.current/1` vs. reading first then subscribing:** `poll_live/show.ex` and `admin/poll_live/show.ex` comments explain subscribing first prevents missing a tick broadcast between reading ETS and joining the PubSub topic.

## Pitfalls and failure modes

- **10,000-viewer inter-update gap variance:** While `Tally` fires once per 1,000 ms, broadcasting to 10,000 LiveView processes can spread delivery times across consecutive ticks; in `deploy/loadtest/results/viewers-10000-20261125-092301.txt`, 1,587 of 10,000 viewers saw consecutive update gaps down to 710 ms (under the 900 ms pace floor), though every viewer converged on the exact final count.
- **Cold `Tally.current/1` timeout:** If `Polls.count_answers/1` takes longer than 10 seconds on a huge poll, `GenServer.call(__MODULE__, {:fill, id}, 10_000)` exits the mounting LiveView.
- **Whole-number rounding:** `PollLive.Show.percent/2` computes `min(100, round(count * 100 / total))` per option, so displayed percentages can sum to 99% or 101%.
- **Case-sensitive topic strings:** `Polls.status_topic/1` and `Tally.totals_topic/1` rely on canonical lowercase UUIDs; `PollLive.Show` and `Admin.PollLive.Show` deliberately subscribe using `poll.id` rather than the raw URL `:id` parameter (`poll_live/show.ex` line 84).

## Practice

1. Why does `Polls.broadcast_closed/1` broadcast `{:poll_changed, poll_id}` to `"poll_changes"` right after `{:poll_closed, poll_id}` on `"poll:<id>:status"`?
   Expected answer: So `Tally` recounts and pushes the final totals to watchers that just unlocked results when the poll closed (`app/lib/open_poll_streams/polls.ex` lines 142-154).
2. In `app/lib/open_poll_streams_web/live/poll_live/show.ex`, what happens if a `{:totals, poll_id, totals}` message is sent directly to a viewer socket whose `can_see?` is `false`?
   Expected answer: `handle_info/2` checks `if socket.assigns.can_see? and poll_id == socket.assigns.poll.id`, ignores the message, and leaves `@totals` as `nil` (`app/lib/open_poll_streams_web/live/poll_live/show.ex` lines 100-106).
3. What does `Tally.current("not-a-uuid")` return, and why?
   Expected answer: `%{counts: %{}, total: 0, counted_at: ...}` without caching or calling the `Tally` `GenServer`, preventing invalid IDs from growing the ETS table (`app/lib/open_poll_streams/tally.ex` lines 46-55).
