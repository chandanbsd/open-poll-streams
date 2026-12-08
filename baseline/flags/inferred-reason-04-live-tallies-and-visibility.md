# Inferred design reasons in course chapter 04 need confirmation
kind: inferred-reason
about: baseline/docs/course/04-live-tallies-and-visibility.md

`baseline/docs/course/04-live-tallies-and-visibility.md` marks two `inferred` reasons under "Alternatives and why this one": why `Tally` coalesces updates over `:tally_interval_ms` (`MapSet` tick) instead of pushing every answer, and why `count_answers/1` runs `GROUP BY` instead of maintaining incremental counter rows/state. Confirm or replace these reasons.
