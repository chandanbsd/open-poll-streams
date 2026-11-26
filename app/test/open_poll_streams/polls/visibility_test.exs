# Tests of the rule for who may see a poll's results, case by case.
defmodule OpenPollStreams.Polls.VisibilityTest do
  use ExUnit.Case, async: true

  alias OpenPollStreams.Polls.Poll
  alias OpenPollStreams.Polls.Visibility

  @now ~U[2026-11-24 12:00:00Z]

  # Spec 5.2, written out by hand: {setting, poll state, viewer, may see results}.
  @table [
    {:everyone_live, :open, :admin, true},
    {:everyone_live, :open, {:voter, true}, true},
    {:everyone_live, :open, {:voter, false}, true},
    {:everyone_live, :closed_by_hand, :admin, true},
    {:everyone_live, :closed_by_hand, {:voter, true}, true},
    {:everyone_live, :closed_by_hand, {:voter, false}, true},
    {:everyone_live, :closed_by_time, :admin, true},
    {:everyone_live, :closed_by_time, {:voter, true}, true},
    {:everyone_live, :closed_by_time, {:voter, false}, true},
    {:after_answering, :open, :admin, true},
    {:after_answering, :open, {:voter, true}, true},
    {:after_answering, :open, {:voter, false}, false},
    {:after_answering, :closed_by_hand, :admin, true},
    {:after_answering, :closed_by_hand, {:voter, true}, true},
    {:after_answering, :closed_by_hand, {:voter, false}, true},
    {:after_answering, :closed_by_time, :admin, true},
    {:after_answering, :closed_by_time, {:voter, true}, true},
    {:after_answering, :closed_by_time, {:voter, false}, true},
    {:admins_until_closed, :open, :admin, true},
    {:admins_until_closed, :open, {:voter, true}, false},
    {:admins_until_closed, :open, {:voter, false}, false},
    {:admins_until_closed, :closed_by_hand, :admin, true},
    {:admins_until_closed, :closed_by_hand, {:voter, true}, true},
    {:admins_until_closed, :closed_by_hand, {:voter, false}, true},
    {:admins_until_closed, :closed_by_time, :admin, true},
    {:admins_until_closed, :closed_by_time, {:voter, true}, true},
    {:admins_until_closed, :closed_by_time, {:voter, false}, true}
  ]

  defp poll(setting, :open), do: %Poll{results_visibility: setting}

  defp poll(setting, :closed_by_hand),
    do: %Poll{results_visibility: setting, closed_at: DateTime.add(@now, -60)}

  defp poll(setting, :closed_by_time),
    do: %Poll{results_visibility: setting, closes_at: DateTime.add(@now, -60)}

  test "the table covers all 27 cases once" do
    assert length(Enum.uniq_by(@table, fn {s, st, v, _} -> {s, st, v} end)) == 27
  end

  for {setting, state, viewer, expected} <- @table do
    test "#{setting} / #{state} / #{inspect(viewer)} -> #{expected}" do
      assert Visibility.can_see_results?(
               poll(unquote(setting), unquote(state)),
               unquote(Macro.escape(viewer)),
               @now
             ) ==
               unquote(expected)
    end
  end

  describe "close time boundary" do
    test "closes_at equal to now counts as closed" do
      poll = %Poll{results_visibility: :admins_until_closed, closes_at: @now}
      assert Visibility.can_see_results?(poll, {:voter, false}, @now)
    end

    test "closes_at one second after now counts as open" do
      poll = %Poll{results_visibility: :admins_until_closed, closes_at: DateTime.add(@now, 1)}
      refute Visibility.can_see_results?(poll, {:voter, false}, @now)
    end
  end

  test "a poll with both closed_at and closes_at set does not crash and is closed" do
    poll = %Poll{
      results_visibility: :admins_until_closed,
      closed_at: DateTime.add(@now, -60),
      closes_at: DateTime.add(@now, 3600)
    }

    assert Visibility.can_see_results?(poll, {:voter, false}, @now)
  end

  test "an unknown viewer shape raises, so a typo cannot silently grant or deny" do
    poll = poll(:everyone_live, :open)

    # Apply through a variable so the compiler's type checker does not flag the deliberate misuse.
    call = &Visibility.can_see_results?/3

    for bad <- [:administrator, {:voter, :yes}, nil] do
      assert_raise FunctionClauseError, fn -> call.(poll, bad, @now) end
    end
  end
end
