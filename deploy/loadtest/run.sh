#!/usr/bin/env bash
# One local load test: starts the stack, runs the tool, samples memory and CPU, writes the result.
#
# One local load test: starts the stack of deploy/local/compose.yaml, creates a
# poll in the running release, runs `mix poll.loadtest` in the loadtest service,
# samples the containers' memory (`podman stats`) and the Podman machine's memory
# while it runs, measures the CPU of the app, the database and the generator over
# the answering window, checks the stored answer count, writes everything to
# deploy/loadtest/results/ and takes the stack down.
#
# CPU is never taken from `podman stats`: its percentage is the average since the
# container started, so it falls like 1/t and says nothing about the run. The
# window is read from each container's cgroup (`cpu.stat` usage_usec and the
# machine's uptime, twice: when the task prints that the answers started and when
# it prints that they are done) and the average is the difference of the two.
# It is an average over that window on a machine of 4 CPUs shared by the stack,
# the generator and the dev database, and 100% is one core.
#
#   bash deploy/loadtest/run.sh VIEWERS ANSWERS_PER_SECOND DURATION_SECONDS [poll.loadtest options]
#   LOADTEST_RESET=1 bash deploy/loadtest/run.sh ...   # also deletes the database volume
#
# The target is always http://app:4000 inside the compose network, so this script
# can only test this machine. It never sets LOADTEST_ALLOW_HOSTED.
# SECRET_KEY_BASE is made here, lives only in this process's environment and is
# never written to a file.
set -euo pipefail

# cpu_parse reads a container's `cat /sys/fs/cgroup/cpu.stat /proc/uptime` on
# stdin and prints "USAGE_USEC UPTIME_SECONDS", or "none" if it holds either.
cpu_parse() {
  awk '
    $1 == "usage_usec" && $2 ~ /^[0-9]+$/ { usage = $2 }
    NF == 2 && $1 ~ /^[0-9]+(\.[0-9]+)?$/ && $2 ~ /^[0-9]+(\.[0-9]+)?$/ { up = $1 }
    END { if (usage != "" && up != "") print usage, up; else print "none" }'
}

# cpu_reading NAME prints the reading of one running container (see cpu_parse).
cpu_reading() {
  { podman exec "$1" sh -c 'cat /sys/fs/cgroup/cpu.stat /proc/uptime' 2>/dev/null || true; } | cpu_parse
}

# cpu_average BEFORE AFTER ANSWER_SECONDS: each reading is "USAGE_USEC UPTIME_SECONDS".
# Prints the average CPU between them as a share of one core, or says it is not
# measured: a reading is missing, a counter went backwards, no time passed, or the
# window is not the answering window (the markers it is read at can arrive late or
# together when the task's output is held back, and then the figure means nothing).
cpu_average() {
  awk -v before="$1" -v after="$2" -v expected="$3" 'BEGIN {
    n = split(before, b, " "); m = split(after, a, " ")
    if (n != 2 || m != 2 || b[1] !~ /^[0-9]+$/ || a[1] !~ /^[0-9]+$/ || b[2] !~ /^[0-9.]+$/ || a[2] !~ /^[0-9.]+$/) { print "not measured"; exit }
    used = (a[1] - b[1]) / 1000000; window = a[2] - b[2]
    if (used < 0 || window <= 0) { print "not measured"; exit }
    if (window < 0.8 * expected || window > expected + 6) { printf "not measured (window %.1f s, answers ran %s s)\n", window, expected; exit }
    printf "%.1f%% of one core over %.1f s\n", 100 * used / window, window
  }'
}

# Sourced by test-cpu.sh for the functions above: stop before doing anything.
if [ "${BASH_SOURCE[0]}" != "$0" ]; then return 0; fi

[ "$#" -ge 3 ] || { echo "usage: $0 VIEWERS ANSWERS_PER_SECOND DURATION_SECONDS [options]" >&2; exit 2; }
viewers="$1" rate="$2" duration="$3"
shift 3
case "$viewers$duration" in *[!0-9]*) echo "VIEWERS and DURATION_SECONDS are whole numbers" >&2; exit 2 ;; esac

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
export PODMAN_COMPOSE_WARNING_LOGS=false
SECRET_KEY_BASE="$(openssl rand -base64 48)"
export SECRET_KEY_BASE

mkdir -p deploy/loadtest/results
out="deploy/loadtest/results/viewers-$(printf '%05d' "$viewers")-$(date +%Y%m%d-%H%M%S).txt"
tmp="$(mktemp -d)"
sampler=""
watcher=""
run_name="open-poll-streams-local-loadtest-run"

compose() { podman compose --env-file deploy/dev/versions.env -f deploy/local/compose.yaml --profile loadtest "$@"; }
rpc() { compose exec -T app bin/open_poll_streams rpc "$1" | tr -d '\r'; }
machine_free() { podman machine ssh free -m; }

stop_sampler() {
  if [ -n "$sampler" ]; then
    kill "$sampler" 2>/dev/null || true
    wait "$sampler" 2>/dev/null || true
    sampler=""
  fi
}

stop_watcher() {
  if [ -n "$watcher" ]; then
    kill "$watcher" 2>/dev/null || true
    wait "$watcher" 2>/dev/null || true
    watcher=""
  fi
}

# take_cpu PREFIX reads the three containers at once into PREFIX.app, .db and .loadtest.
take_cpu() {
  local pa pd pl
  cpu_reading open-poll-streams-local-app-1 >"$1.app" & pa=$!
  cpu_reading open-poll-streams-local-db-1 >"$1.db" & pd=$!
  cpu_reading "$run_name" >"$1.loadtest" & pl=$!
  wait "$pa" "$pd" "$pl"
}

# The CPU window is the answering window: it opens when the task prints that the
# workers started and closes when it prints that they are done.
watch_window() {
  until grep -q '^answering with' "$tmp/task.txt" 2>/dev/null; do sleep 0.2; done
  take_cpu "$tmp/cpu-before"
  until grep -q '^answers done' "$tmp/task.txt" 2>/dev/null; do sleep 0.2; done
  take_cpu "$tmp/cpu-after"
}

# shellcheck disable=SC2329 # called by the EXIT trap
cleanup() {
  local status=$?
  stop_sampler
  stop_watcher
  if [ "${LOADTEST_RESET:-0}" = 1 ]; then compose down -v --remove-orphans; else compose down --remove-orphans; fi \
    || echo "warning: compose down failed" >&2
  rm -rf "$tmp"
  exit "$status"
}
trap cleanup EXIT

# The Podman machine has 2 GiB and a wedged machine costs a restart: do not start low.
available="$(machine_free | awk '/^Mem:/ {print $7}')"
[ "${available:-0}" -ge 500 ] || { echo "only ${available:-?} MiB available in the machine, not starting" >&2; exit 1; }

# The loadtest service has Hex and rebar caches of its own (empty at first) and
# mounts app/, so it needs Hex, rebar and the dependencies before it can run mix.
echo "== preparing the loadtest service (Hex, rebar, dependencies)"
for prep in "local.hex --force --if-missing" "local.rebar --force --if-missing" "deps.get"; do
  # shellcheck disable=SC2086 # the words of a fixed list
  compose run -T --rm --no-deps loadtest $prep >/dev/null
done

echo "== starting the stack"
compose up -d --build app
deadline=$((SECONDS + 120))
until [ "$(curl -s --max-time 2 http://127.0.0.1:4000/health || true)" = ok ]; do
  [ "$SECONDS" -lt "$deadline" ] || { echo "/health did not answer ok within 120 seconds" >&2; exit 1; }
  sleep 1
done

echo "== creating a poll in the release"
email="loadtest-$(date +%s)@example.com"
compose exec -T -e ADMIN_EMAILS="$email" app bin/create_admins >/dev/null
poll_id="$(rpc "admin = OpenPollStreams.Repo.get_by(OpenPollStreams.Accounts.Admin, email: \"$email\"); {:ok, poll} = OpenPollStreams.Polls.create_poll(admin, %{question: \"Load test: which one?\", option_labels: [\"A\", \"B\", \"C\"], results_visibility: :everyone_live}); IO.puts(poll.id)" |
  grep -E '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' | tail -n 1)"
[ -n "$poll_id" ] || { echo "no poll id from rpc" >&2; exit 1; }

machine_free >"$tmp/free-before.txt"
(
  while true; do
    echo "--- $(date +%T)"
    # Every running container: the stack, the generator and the dev database.
    podman stats --no-stream --format '{{.Name}} mem {{.MemUsage}} ({{.MemPerc}})' 2>&1 || true
    machine_free | sed -n '2p'
    sleep 4
  done
) >"$tmp/stats.txt" 2>&1 &
sampler=$!
: >"$tmp/task.txt"
watch_window &
watcher=$!

echo "== running: $viewers viewers, $rate answers/s, ${duration}s"
set +e
compose run -T --rm --name "$run_name" loadtest poll.loadtest --url http://app:4000 \
  --poll "$poll_id" --viewers "$viewers" --answers-per-second "$rate" --duration "$duration" "$@" 2>&1 | tee "$tmp/task.txt"
task_status="${PIPESTATUS[0]}"
set -e
stop_sampler
stop_watcher
machine_free >"$tmp/free-after.txt"
podman stats --no-stream --format '{{.Name}} mem {{.MemUsage}} ({{.MemPerc}})' >"$tmp/stats-after.txt" 2>&1 || true
cpu_lines=""
for name in app db loadtest; do
  cpu_lines="$cpu_lines$name: $(cpu_average "$(cat "$tmp/cpu-before.$name" 2>/dev/null || true)" "$(cat "$tmp/cpu-after.$name" 2>/dev/null || true)" "$duration")"$'\n'
done

stored="$(rpc "IO.puts(\"$poll_id\" |> OpenPollStreams.Polls.count_answers() |> Map.values() |> Enum.sum())" | tail -n 1)"
posted="$(sed -n 's/^answers posted ok: //p' "$tmp/task.txt" | head -n 1)"
if [ "$stored" = "$posted" ]; then verdict="MATCH"; else verdict="MISMATCH"; fi
# The totals the sampled viewers ended on, from the task's "  TOTAL (N viewers)" lines.
shown="$(sed -n '/^final total shown by sampled viewers:/,/^answer workers:/p' "$tmp/task.txt" | sed -n 's/^  \([0-9][0-9]*\) (.*/\1/p')"
# The pace verdict of the task: PASS, FAIL or n/a.
pace="$(awk '/^update pace:/ { print $3; exit }' "$tmp/task.txt")"
viewer_verdict="MATCH"
[ -n "$shown" ] || viewer_verdict="MISMATCH (no sampled viewer showed a total)"
for total in $shown; do
  [ "$total" = "$stored" ] || viewer_verdict="MISMATCH (a viewer showed $total)"
done

{
  echo "# load test $(date '+%Y-%m-%d %H:%M:%S %z')  commit $(git rev-parse --short HEAD)"
  echo "# $viewers viewers, $rate answers/s, ${duration}s, extra options: $*"
  echo "# poll $poll_id, mix poll.loadtest exit status $task_status"
  echo; echo "## the task's output"; cat "$tmp/task.txt"
  echo; echo "## stored answers in the database after the run: $stored"
  echo "## answers the generator counted as posted ok: ${posted:-none}"
  echo "## stored count vs posted ok: $verdict"
  echo "## stored count vs the totals the sampled viewers ended on (${shown//$'\n'/ }): $viewer_verdict"
  echo "## update pace, at most about one totals update per second per viewer: ${pace:-none}"
  echo; echo "## CPU: average over the answering window (cgroup cpu.stat usage_usec at the first and the last answer; 100% is one core of the 4-CPU machine, shared by the stack, the generator and the dev database)"
  printf '%s' "$cpu_lines"
  echo; echo "## machine memory (free -m) before the run"; cat "$tmp/free-before.txt"
  echo; echo "## podman stats memory and machine memory every 4 s during the run"; cat "$tmp/stats.txt"
  echo; echo "## machine memory after the run"; cat "$tmp/free-after.txt"
  echo; echo "## podman stats memory after the run, before teardown"; cat "$tmp/stats-after.txt"
} >"$out"
echo "== stored count $stored, generator posted ok ${posted:-none}: $verdict; sampled viewers' final totals: $viewer_verdict; update pace: ${pace:-none}"
printf '== CPU over the answering window:\n%s' "$cpu_lines"
echo "== wrote $out"
# A mismatch is a finding, so it must fail the run and not scroll by.
[ "$task_status" -eq 0 ] || exit "$task_status"
[ "$verdict" = MATCH ] && [ "$viewer_verdict" = MATCH ] && [ "$pace" != FAIL ]
