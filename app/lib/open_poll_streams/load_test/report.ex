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
  The most arrivals in one calendar second of the run: the arrivals are
  millisecond offsets from the start of the run, and a second is
  `floor(offset / 1000)`.
  """
  @spec max_in_one_second([integer]) :: non_neg_integer
  def max_in_one_second([]), do: 0

  def max_in_one_second(arrivals_ms) do
    arrivals_ms
    |> Enum.frequencies_by(&Integer.floor_div(&1, 1000))
    |> Map.values()
    |> Enum.max()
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
        "max totals updates one viewer got in any one second: #{summary.max_updates_in_one_second}",
        "gaps between one viewer's consecutive updates ms: min #{show(summary.update_gaps.min)}, " <>
          "max #{show(summary.update_gaps.max)}; shorter than 500 ms: " <>
          "#{summary.update_gaps.short} of #{summary.update_gaps.count}",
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

  defp show(nil), do: "n/a"
  defp show(value), do: to_string(value)
end
