# Tests of the load test report's arithmetic.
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

  describe "pace/1" do
    # Each inner list is one viewer's totals updates, as millisecond offsets
    # from the start of the run. The verdict is about the gaps between a
    # viewer's own consecutive updates, never about calendar seconds.
    test "passes when every gap is about the tally interval, and names the shortest and longest" do
      pace = Report.pace([[1_000, 2_005, 3_000, 4_050], [1_010, 1_995, 2_995]])

      assert pace.verdict == :pass
      assert pace.shortest == 985
      assert pace.longest == 1_050
      assert pace.gaps == 5
      assert pace.viewers == 2
      assert pace.viewers_short == 0
    end

    test "two updates 985 ms apart that share a calendar second are on pace" do
      # 5 and 990 are both in second 0, which the old per-second count read as
      # two updates in one second. They are 985 ms apart: one update a second.
      pace = Report.pace([[5, 990, 1_975, 2_960]])

      assert pace.verdict == :pass
      assert pace.shortest == 985
      assert pace.viewers_short == 0
    end

    test "fails when a viewer has any gap shorter than 900 ms, and counts those viewers" do
      pace = Report.pace([[1_000, 2_000, 3_000], [1_000, 1_020, 2_000], [1_000, 1_850, 2_850]])

      assert pace.verdict == :fail
      assert pace.shortest == 20
      assert pace.viewers == 3
      # The second viewer (20 ms) and the third (850 ms); the first is clean.
      assert pace.viewers_short == 2
    end

    test "a gap of exactly 900 ms is on pace and 899 ms is not (the tolerance is 10 percent)" do
      assert Report.pace_floor_ms() == 900
      assert Report.pace([[0, 900]]).verdict == :pass
      assert Report.pace([[0, 899]]).verdict == :fail
    end

    test "counts a viewer once however many short gaps it has" do
      pace = Report.pace([[0, 10, 20, 30, 1_030]])

      assert pace.viewers_short == 1
      assert pace.shortest == 10
    end

    test "has no verdict when no viewer got two updates" do
      for arrivals <- [[], [[]], [[500]], [[], [7_000]]] do
        pace = Report.pace(arrivals)

        assert pace.verdict == :none
        assert pace.gaps == 0
        assert pace.shortest == nil
        assert pace.longest == nil
        assert pace.viewers_short == 0
      end

      assert Report.pace([[], [7_000]]).viewers == 2
    end

    test "unsorted arrivals are put in order first" do
      assert Report.pace([[2_000, 1_000, 3_000]]).verdict == :pass
      assert Report.pace([[1_050, 1_000, 3_000]]).verdict == :fail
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
          pace: %{
            verdict: :fail,
            gaps: 40,
            shortest: 20,
            longest: nil,
            viewers: 9,
            viewers_short: 2
          },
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
      assert text =~ "update pace: FAIL"

      assert text =~
               "shortest gap between a viewer's consecutive updates: 20 ms, longest n/a, over 40 gaps"

      assert text =~ "viewers with a gap shorter than 900 ms: 2 of 9"
      refute text =~ "calendar second"
      refute text =~ "any one second"
      assert text =~ "heartbeats sent: 6, acknowledged by the server: 5"
      assert text =~ "20 (2 viewers)"
    end

    test "prints PASS for a run on pace and n/a when there is nothing to judge" do
      base = %{
        viewers: 3,
        connected: 3,
        join_failures: %{},
        answers_ok: 5,
        answers_failed: 0,
        answer_failures: %{},
        sampled: 3,
        lag_ms: %{50 => 1, 95 => 2, 99 => 3},
        lag_missing: 0,
        heartbeats: %{sent: 0, acked: 0},
        updates_per_viewer: %{min: 0, median: 0, max: 0},
        final_totals: %{},
        dropped: %{}
      }

      pass = %{
        verdict: :pass,
        gaps: 6,
        shortest: 985,
        longest: 1_055,
        viewers: 3,
        viewers_short: 0
      }

      none = %{verdict: :none, gaps: 0, shortest: nil, longest: nil, viewers: 3, viewers_short: 0}

      assert base |> Map.put(:pace, pass) |> Report.format() |> Enum.join("\n") =~
               "update pace: PASS"

      text = base |> Map.put(:pace, none) |> Report.format() |> Enum.join("\n")
      assert text =~ "update pace: n/a"
      assert text =~ "shortest gap between a viewer's consecutive updates: n/a ms"
    end
  end
end
