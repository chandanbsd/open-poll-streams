defmodule OpenPollStreams.LoadTest.ReportTest do
  use ExUnit.Case, async: true

  alias OpenPollStreams.LoadTest.Report

  describe "percentiles/2" do
    test "the plan's example (nearest rank)" do
      assert Report.percentiles([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], [50, 95, 99]) ==
               %{50 => 5, 95 => 10, 99 => 10}
    end

    test "an empty list has no percentile: every asked one is nil" do
      assert Report.percentiles([], [50, 95, 99]) == %{50 => nil, 95 => nil, 99 => nil}
    end

    test "no percentiles asked gives an empty map" do
      assert Report.percentiles([1, 2, 3], []) == %{}
      assert Report.percentiles([], []) == %{}
    end

    test "a single value is every percentile" do
      assert Report.percentiles([42], [0, 50, 95, 99, 100]) ==
               %{0 => 42, 50 => 42, 95 => 42, 99 => 42, 100 => 42}
    end

    test "unsorted input gives the same answer as sorted input" do
      shuffled = [7, 3, 10, 1, 9, 2, 8, 5, 4, 6]
      assert Report.percentiles(shuffled, [50, 95, 99]) == %{50 => 5, 95 => 10, 99 => 10}
    end

    test "duplicates and negative numbers count like any other value" do
      assert Report.percentiles([5, 5, 5, -3, 5], [0, 50, 100]) == %{0 => -3, 50 => 5, 100 => 5}
    end

    test "floats and a fractional percentile" do
      values = Enum.map(1..1000, &(&1 / 10))
      assert Report.percentiles(values, [50, 99.9]) == %{50 => 50.0, 99.9 => 99.9}
    end

    test "p0 is the smallest and p100 the largest" do
      assert Report.percentiles([3, 1, 2], [0, 100]) == %{0 => 1, 100 => 3}
    end

    test "a percentile that lands exactly on a rank does not round up (no float error)" do
      # 70 percent of 10 values is rank 7 exactly.
      assert Report.percentiles(Enum.to_list(1..10), [70, 90]) == %{70 => 7, 90 => 9}
      # 29 percent of 100 values: 29 * 100 / 100 must not become rank 30.
      assert Report.percentiles(Enum.to_list(1..100), [29, 57]) == %{29 => 29, 57 => 57}
    end
  end

  describe "lags/2" do
    # answers: the Nth successful answer and when it was saved (ms).
    # timeline: when a viewer first showed a total, in arrival order.
    test "the lag of answer N is the time until the viewer first shows a total of at least N" do
      answers = [{1, 100}, {2, 300}, {3, 1_100}]
      timeline = [{1_000, 2}, {2_000, 3}]

      assert Report.lags(answers, timeline) == %{lags: [900, 700, 900], missing: 0}
    end

    test "an answer the viewer never shows is counted as missing, not as a lag" do
      answers = [{1, 100}, {2, 300}, {3, 400}]
      timeline = [{1_000, 2}]

      assert Report.lags(answers, timeline) == %{lags: [900, 700], missing: 1}
    end

    test "a viewer that saw nothing misses every answer; no answers gives no lags" do
      assert Report.lags([{1, 10}, {2, 20}], []) == %{lags: [], missing: 2}
      assert Report.lags([], [{1_000, 5}]) == %{lags: [], missing: 0}
    end

    test "a total that was already high when the answer was saved counts as lag 0 at least" do
      # The viewer's frame arrived before the answer's response did.
      answers = [{1, 1_200}]
      timeline = [{1_000, 1}]

      assert Report.lags(answers, timeline) == %{lags: [0], missing: 0}
    end

    test "answers and timeline need not be sorted" do
      answers = [{3, 1_100}, {1, 100}, {2, 300}]
      timeline = [{2_000, 3}, {1_000, 2}]

      assert Report.lags(answers, timeline) == %{lags: [900, 700, 900], missing: 0}
    end
  end

  describe "max_in_one_second/1" do
    test "is the most arrivals in one calendar second of the run" do
      assert Report.max_in_one_second([100, 900, 1_100, 1_900, 2_050]) == 2
      assert Report.max_in_one_second([100, 200, 300, 1_500]) == 3
    end

    test "is 0 for no arrivals and 1 for one" do
      assert Report.max_in_one_second([]) == 0
      assert Report.max_in_one_second([5_000]) == 1
    end
  end

  describe "gaps/1" do
    test "are the differences between consecutive arrivals, whatever the input order" do
      assert Report.gaps([1_000, 2_010, 3_005]) == [1_010, 995]
      assert Report.gaps([3_005, 1_000, 2_010]) == [1_010, 995]
    end

    test "a short gap shows two updates that arrived together" do
      assert Report.gaps([1_000, 1_020, 2_000]) == [20, 980]
    end

    test "there is none for no arrival or one" do
      assert Report.gaps([]) == []
      assert Report.gaps([5_000]) == []
    end
  end

  describe "format/1" do
    test "prints the numbers a reader needs, and n/a where there is no value" do
      lines =
        Report.format(%{
          viewers: 10,
          connected: 9,
          join_failures: %{"page status 502" => 1},
          answers_ok: 20,
          answers_failed: 1,
          answer_failures: %{"status 500" => 1},
          sampled: 2,
          lag_ms: %{50 => 400, 95 => 900, 99 => nil},
          lag_missing: 0,
          max_updates_in_one_second: 1,
          update_gaps: %{count: 40, min: 960, max: nil, short: 2},
          heartbeats: %{sent: 6, acked: 5},
          updates_per_viewer: %{min: 3, median: 4, max: 4},
          final_totals: %{20 => 2},
          dropped: %{}
        })

      text = Enum.join(lines, "\n")

      assert text =~ "viewers requested: 10"
      assert text =~ "connected: 9"
      assert text =~ "page status 502: 1"
      assert text =~ "answers posted ok: 20"
      assert text =~ "answers failed (not 2xx/3xx): 1"
      assert text =~ "p50 400"
      assert text =~ "p99 n/a"
      assert text =~ "max totals updates one viewer got in any one second: 1"
      assert text =~ "min 960, max n/a; shorter than 500 ms: 2 of 40"
      assert text =~ "heartbeats sent: 6, acknowledged by the server: 5"
      assert text =~ "20 (2 viewers)"
    end
  end
end
