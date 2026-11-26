# Turns the viewers' timings into the load test report: lag, update pace and counts.
defmodule OpenPollStreams.LoadTest.Report do
  @moduledoc """
  The numbers of a load-test run: percentiles, update lag, the most totals
  updates one viewer got in a second, and the text that prints them.

  Everything here is a pure function of lists the run collected, so each rule
  is tested without a network.
  """

  @doc """
  Percentiles of `values` by the nearest-rank method: the value at rank
  `ceil(p / 100 * n)` of the sorted list (rank 1 for p = 0). The input need not
  be sorted. An empty list has no percentile, so every asked one is `nil`.
  """
  @spec percentiles([number], [number]) :: %{number => number | nil}
  def percentiles(values, ps) when is_list(values) and is_list(ps) do
    case Enum.sort(values) do
      [] ->
        Map.new(ps, &{&1, nil})

      sorted ->
        count = length(sorted)
        tuple = List.to_tuple(sorted)
        Map.new(ps, fn p -> {p, elem(tuple, rank(p, count) - 1)} end)
    end
  end

  # Whole-number percentiles use integer arithmetic, so 70 percent of 10
  # values is rank 7 exactly. A fractional percentile is rounded up after
  # taking away the float error that would push an exact rank to the next one.
  defp rank(p, count) when is_integer(p),
    do: p |> Kernel.*(count) |> ceil_div(100) |> clamp(count)

  defp rank(p, count) when is_float(p),
    do: (p * count / 100 - 1.0e-9) |> Float.ceil() |> trunc() |> clamp(count)

  defp ceil_div(a, b), do: div(a + b - 1, b)
  defp clamp(rank, count), do: rank |> max(1) |> min(count)

  @doc """
  The lag of each answer: the time from the moment the Nth successful answer
  was saved until a viewer first showed a total of at least N.

  `answers` is `[{n, saved_at_ms}]`; `timeline` is `[{arrived_at_ms, total}]`,
  what one viewer showed and when. A viewer that showed the total before the
  answer's own response arrived has a lag of 0, never a negative one. An answer
  the viewer never showed is counted in `:missing`, not in `:lags`.

  The lags come back in answer order.
  """
  @spec lags([{pos_integer, integer}], [{integer, non_neg_integer}]) :: %{
          lags: [non_neg_integer],
          missing: non_neg_integer
        }
  def lags(answers, timeline) do
    # One pass over the timeline in arrival order, keeping the running maximum:
    # the first arrival whose running maximum reaches N is the first one that
    # showed a total of at least N.
    steps =
      timeline
      |> Enum.sort()
      |> Enum.map_reduce(0, fn {at, total}, high ->
        high = max(high, total)
        {{at, high}, high}
      end)
      |> elem(0)

    {lags, missing} =
      answers
      |> Enum.sort()
      |> Enum.reduce({[], 0}, fn {n, saved_at}, {lags, missing} ->
        case Enum.find(steps, fn {_at, high} -> high >= n end) do
          {seen_at, _high} -> {[max(seen_at - saved_at, 0) | lags], missing}
          nil -> {lags, missing + 1}
        end
      end)

    %{lags: Enum.reverse(lags), missing: missing}
  end

  @doc """
  The gaps between a viewer's consecutive arrivals, in milliseconds, in order.
  A design that pushes at most once a second per poll shows gaps of about 1,000
  ms; a short gap means two updates reached the viewer together, and a long one
  that an update was held up.
  """
  @spec gaps([integer]) :: [integer]
  def gaps(arrivals_ms) do
    sorted = Enum.sort(arrivals_ms)

    sorted
    |> Enum.zip(Enum.drop(sorted, 1))
    |> Enum.map(fn {earlier, later} -> later - earlier end)
  end

  # The tally interval is 1,000 ms; a gap under 900 ms (10 percent below it) is
  # too short to be one update a second.
  @pace_floor_ms 900

  @doc "The shortest gap, in milliseconds, still counted as one update a second."
  @spec pace_floor_ms() :: pos_integer
  def pace_floor_ms, do: @pace_floor_ms

  @doc """
  Whether viewers got "at most about one totals update per second", judged by
  the gaps between each viewer's own consecutive updates.

  `arrivals_by_viewer` is one list of arrival offsets (milliseconds from the
  start of the run) for each viewer. A calendar second of the run is no measure
  of this: two updates 985 ms apart can fall in the same second and are on
  pace, and two 20 ms apart can fall in different ones. The verdict is `:fail`
  if any gap is shorter than `pace_floor_ms/0`, `:pass` if there are gaps and
  none is, and `:none` when no viewer got two updates, so there is nothing to
  judge. `viewers_short` counts the viewers that had any short gap, once each.
  """
  @spec pace([[integer]]) :: %{
          verdict: :pass | :fail | :none,
          gaps: non_neg_integer,
          shortest: integer | nil,
          longest: integer | nil,
          viewers: non_neg_integer,
          viewers_short: non_neg_integer
        }
  def pace(arrivals_by_viewer) do
    per_viewer = Enum.map(arrivals_by_viewer, &gaps/1)
    all = Enum.concat(per_viewer)
    viewers_short = Enum.count(per_viewer, fn gaps -> Enum.any?(gaps, &(&1 < @pace_floor_ms)) end)

    verdict =
      cond do
        all == [] -> :none
        viewers_short > 0 -> :fail
        true -> :pass
      end

    %{
      verdict: verdict,
      gaps: length(all),
      shortest: Enum.min(all, fn -> nil end),
      longest: Enum.max(all, fn -> nil end),
      viewers: length(per_viewer),
      viewers_short: viewers_short
    }
  end

  @doc """
  The lines a run prints. `summary` carries the counts of the run; a missing
  value prints as `n/a`.
  """
  @spec format(map) :: [String.t()]
  def format(summary) do
    lag = summary.lag_ms

    [
      "viewers requested: #{summary.viewers}",
      "connected: #{summary.connected}",
      "join failures: #{total(summary.join_failures)}"
    ] ++
      reasons(summary.join_failures) ++
      [
        "dropped after joining: #{total(summary.dropped)}"
      ] ++
      reasons(summary.dropped) ++
      [
        "answers posted ok: #{summary.answers_ok}",
        "answers failed (not 2xx/3xx): #{summary.answers_failed}"
      ] ++
      reasons(summary.answer_failures) ++
      [
        "sampled viewers: #{summary.sampled}",
        "update lag ms, saved answer to first sampled total at least N: " <>
          "p50 #{show(lag[50])}, p95 #{show(lag[95])}, p99 #{show(lag[99])}",
        "answers no sampled viewer ever showed: #{summary.lag_missing}",
        "update pace: #{pace_verdict(summary.pace.verdict)}",
        "  shortest gap between a viewer's consecutive updates: #{show(summary.pace.shortest)} ms, " <>
          "longest #{show(summary.pace.longest)}, over #{summary.pace.gaps} gaps",
        "  viewers with a gap shorter than #{@pace_floor_ms} ms: " <>
          "#{summary.pace.viewers_short} of #{summary.pace.viewers} " <>
          "(PASS means at most about one totals update per second per viewer)",
        "heartbeats sent: #{summary.heartbeats.sent}, acknowledged by the server: #{summary.heartbeats.acked}",
        "totals updates per viewer: min #{show(summary.updates_per_viewer.min)}, " <>
          "median #{show(summary.updates_per_viewer.median)}, max #{show(summary.updates_per_viewer.max)}",
        "final total shown by sampled viewers:"
      ] ++ final_totals(summary.final_totals)
  end

  defp total(reasons), do: reasons |> Map.values() |> Enum.sum()

  defp reasons(reasons) do
    reasons
    |> Enum.sort_by(fn {reason, count} -> {-count, reason} end)
    |> Enum.map(fn {reason, count} -> "  #{reason}: #{count}" end)
  end

  defp final_totals(totals) when map_size(totals) == 0,
    do: ["  n/a (no sampled viewer showed one)"]

  defp final_totals(totals) do
    totals
    |> Enum.sort()
    |> Enum.map(fn {total, viewers} ->
      "  #{show(total)} (#{viewers} #{if viewers == 1, do: "viewer", else: "viewers"})"
    end)
  end

  defp pace_verdict(:pass), do: "PASS"
  defp pace_verdict(:fail), do: "FAIL"
  defp pace_verdict(:none), do: "n/a (no viewer got two updates)"

  defp show(nil), do: "n/a"
  defp show(value), do: to_string(value)
end
