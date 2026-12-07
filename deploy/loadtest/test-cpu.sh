#!/usr/bin/env bash
# Checks the CPU arithmetic of run.sh without Podman.
#
# Checks the CPU arithmetic of run.sh without Podman: how a container's cgroup
# cpu.stat and uptime are read, and how the average CPU over the answering window
# is worked out from two readings. Exits 0 only if every check passes.
#
#   bash deploy/loadtest/test-cpu.sh
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# run.sh defines its functions and, when sourced, stops before it does anything.
# shellcheck source=deploy/loadtest/run.sh
source "$here/run.sh"
set +e

failures=0
expect() {
  if [ "$2" = "$3" ]; then printf 'PASS  %s\n' "$1"; else printf 'FAIL  %s (expected %q, got %q)\n' "$1" "$2" "$3" >&2; failures=$((failures + 1)); fi
}

stat_text='usage_usec 149388882
user_usec 102025307
system_usec 47363575
nice_usec 0
core_sched.force_idle_usec 0
nr_periods 0'

expect "reads usage_usec and uptime from cpu.stat and /proc/uptime" \
  "149388882 20718.22" "$(printf '%s\n20718.22 80253.56\n' "$stat_text" | cpu_parse)"
expect "no usage_usec is none" "none" "$(printf 'garbage\n20718.22 80253.56\n' | cpu_parse)"
expect "no uptime is none" "none" "$(printf '%s\n' "$stat_text" | cpu_parse)"
expect "empty input is none" "none" "$(printf '' | cpu_parse)"
expect "a usage that is not a number is none" "none" "$(printf 'usage_usec abc\n10.00 5.00\n' | cpu_parse)"

# 30 s of CPU in a 60 s window is half a core.
expect "30 s of CPU over 60 s is 50.0% of one core" \
  "50.0% of one core over 60.0 s" "$(cpu_average "1000000 100.00" "31000000 160.00" 60)"
expect "more than one core is shown as such" \
  "237.5% of one core over 20.0 s" "$(cpu_average "0 10.00" "47500000 30.00" 20)"
expect "an idle container is 0.0%" \
  "0.0% of one core over 20.0 s" "$(cpu_average "5000000 10.00" "5000000 30.00" 20)"
expect "the 0.72% of a container idle for 20718 s is not what a window shows" \
  "100.0% of one core over 10.0 s" "$(cpu_average "149388882 20718.22" "159388882 20728.22" 10)"

expect "a reading that could not be taken is not measured" \
  "not measured" "$(cpu_average "none" "31000000 160.00" 60)"
expect "the second reading missing is not measured" \
  "not measured" "$(cpu_average "1000000 100.00" "none" 60)"
expect "an empty reading is not measured" \
  "not measured" "$(cpu_average "" "" 60)"
expect "a counter that went backwards is not measured" \
  "not measured" "$(cpu_average "31000000 100.00" "1000000 160.00" 60)"
expect "no time passed is not measured" \
  "not measured" "$(cpu_average "1000000 100.00" "2000000 100.00" 60)"

# The window must be the answering window: the markers can arrive late or all at
# once if the task's output is held back, and then the average means nothing.
expect "a window much shorter than the answers ran is not measured" \
  "not measured (window 0.5 s, answers ran 60 s)" "$(cpu_average "1000000 100.00" "1500000 100.50" 60)"
expect "a window much longer than the answers ran is not measured" \
  "not measured (window 90.0 s, answers ran 60 s)" "$(cpu_average "1000000 100.00" "31000000 190.00" 60)"
expect "a window a little longer than the answers (the readings are late) is measured" \
  "48.4% of one core over 62.0 s" "$(cpu_average "1000000 100.00" "31000000 162.00" 60)"

expect "run.sh takes no CPU figure from podman stats, which averages since the container started" \
  "0" "$(grep -c 'CPUPerc' "$here/run.sh")"

if [ "$failures" -ne 0 ]; then
  echo "== $failures check(s) FAILED" >&2
  exit 1
fi
echo "== all checks passed"
