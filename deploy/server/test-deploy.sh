#!/usr/bin/env bash
# Tests deploy.sh with stand-in podman and systemctl: the order of its steps and how it fails.
#
# Local check of deploy/server/deploy.sh. It needs no server and no running Podman or systemd.
#
#   bash deploy/server/test-deploy.sh
#
# It runs the real deploy.sh with stand-in `podman` and `systemctl` programs first on PATH and a
# scratch HOME, so no real container, image, unit, env file or recorded tag is touched. The
# stand-ins log every call and keep a tiny image store, so each case checks the exit status, what
# was called and in which order, what was not called, and the tags that were recorded: a first and
# a second deploy, a health check that passes late, a health timeout written with a leading zero,
# wrong usage, a pull, a database unit, a migration, a retag, a restart, a health check and an
# inspect that fail, two bad releases in a row, a container left on the old image, the deploy lock,
# and that deploy.yml accepts and refuses the same image tags as deploy.sh.
#
# What it cannot show: that a real pull, migration, unit restart or health check works. The lock is
# checked with a stand-in flock everywhere, and with a real flock(1) where the host has one (a Mac
# prints SKIP for that check). deploy.sh runs here in the C locale, the one deploy.yml sets for
# its own check of the tag.
#
# DEPLOY_SH=path (absolute, or from the repository root) tests another copy of deploy.sh, to see
# that a broken copy fails. Exits 0 only if every check passes.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"

server=deploy/server
deploy_sh="${DEPLOY_SH:-$server/deploy.sh}"
workflow=.github/workflows/deploy.yml
tmp="$(mktemp -d)"
passes=0
failures=0
skips=0

cleanup() {
  local status=$?
  exec 8>&-
  rm -rf "$tmp"
  exit "$status"
}
trap cleanup EXIT

pass() {
  printf 'PASS  %s\n' "$1"
  passes=$((passes + 1))
}
# skip REASON: a check that could not run here. It is neither a pass nor a failure.
skip() {
  printf 'SKIP  %s\n' "$1"
  skips=$((skips + 1))
}
fail() {
  printf 'FAIL  %s\n' "$1" >&2
  failures=$((failures + 1))
}
die() {
  printf 'FAIL  %s\n' "$1" >&2
  exit 1
}

# expect NAME EXPECTED ACTUAL
expect() {
  if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}

# --- the stand-ins
stubs="$tmp/stubs"
stubs_flock="$tmp/stubs-flock"
mkdir -p "$stubs" "$stubs_flock"

# podman: STUB_FAIL=pull|migrate|tag|inspect|image-inspect makes that step fail. STUB_HEALTHY_AT=N makes the health check pass
# from its Nth try on (default 1; "never" never passes). An image is a file that holds its id.
cat >"$stubs/podman" <<'STUB'
#!/usr/bin/env bash
echo "podman $*" >>"$STUB_DIR/calls"
image_file() { printf '%s/images/%s' "$STUB_DIR" "$(printf '%s' "$1" | tr '/:' '__')"; }
case "${1:-} ${2:-}" in
  "pull --quiet")
    if [ "${STUB_FAIL:-}" = pull ]; then
      echo "Error: manifest unknown (stand-in)" >&2
      exit 125
    fi
    echo "id-of-$3" >"$(image_file "$3")"
    ;;
  "run --rm")
    # The image is the argument before the command. --pull=never: it has to be here already.
    previous="" last=""
    for arg in "$@"; do
      previous="$last"
      last="$arg"
    done
    [ -f "$(image_file "$previous")" ] || exit 125
    if [ "${STUB_FAIL:-}" = migrate ]; then
      echo "the migration failed (stand-in)" >&2
      exit 1
    fi
    ;;
  "tag "*)
    [ "${STUB_FAIL:-}" != tag ] || exit 125
    cp "$(image_file "$2")" "$(image_file "$3")"
    ;;
  "healthcheck run")
    tries=$(($(cat "$STUB_DIR/health-tries" 2>/dev/null || echo 0) + 1))
    echo "$tries" >"$STUB_DIR/health-tries"
    [ "${STUB_HEALTHY_AT:-1}" != never ] && [ "$tries" -ge "${STUB_HEALTHY_AT:-1}" ]
    ;;
  "inspect --format")
    [ "${STUB_FAIL:-}" != inspect ] || exit 125
    cat "$STUB_DIR/running" 2>/dev/null || echo "nothing-runs"
    ;;
  "image inspect")
    [ "${STUB_FAIL:-}" != image-inspect ] || exit 125
    cat "$(image_file "$5")"
    ;;
  *)
    echo "podman $* (unexpected)" >>"$STUB_DIR/calls"
    exit 1
    ;;
esac
STUB

# systemctl: STUB_FAIL=db|restart makes that unit fail; STUB_FAIL=stale restarts the app but leaves
# it on the image it ran before. A restart also notes the tags recorded at that moment.
cat >"$stubs/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >>"$STUB_DIR/calls"
state() { cat "$HOME/.local/state/open-poll-streams/$1" 2>/dev/null || echo none; }
case "$*" in
  "--user show-environment" | "--user cat open-poll-streams-app.service" | \
    "--user reset-failed open-poll-streams-app.service") ;;
  "--user start open-poll-streams-db.service") [ "${STUB_FAIL:-}" != db ] ;;
  "--user restart open-poll-streams-app.service")
    echo "deployed=$(state deployed-tag) previous=$(state previous-tag) healthy=$(state healthy-tag)" >"$STUB_DIR/at-restart"
    [ "${STUB_FAIL:-}" != restart ] || exit 1
    [ "${STUB_FAIL:-}" = stale ] ||
      cp "$STUB_DIR/images/localhost_open-poll-streams_deployed" "$STUB_DIR/running"
    ;;
  *)
    echo "systemctl $* (unexpected)" >>"$STUB_DIR/calls"
    exit 1
    ;;
esac
STUB

# flock, in a folder of its own that only one run puts on PATH: as flock -n does when another
# process holds the lock, it fails.
cat >"$stubs_flock/flock" <<'STUB'
#!/usr/bin/env bash
echo "flock $*" >>"$STUB_DIR/calls"
exit 1
STUB
chmod 755 "$stubs/podman" "$stubs/systemctl" "$stubs_flock/flock"

# --- one server: a HOME with the app's env file, and the stand-ins' log and image store
# new_server NAME makes it and points $home and $stub_dir at it.
new_server() {
  home="$tmp/$1/home"
  stub_dir="$tmp/$1/stub"
  mkdir -p "$home/.config/open-poll-streams" "$stub_dir/images"
  printf 'PHX_HOST=localhost\n' >"$home/.config/open-poll-streams/app.env"
  chmod 600 "$home/.config/open-poll-streams/app.env"
}

# run_deploy [VAR=value ...] -- ARGS... runs deploy.sh on the current server with a clean
# environment: its output in $tmp/out and $tmp/err, its exit status in $status, and only its own
# calls in $stub_dir/calls.
status=0
run_deploy() {
  local assigns=(STUB_FAIL=)
  while [ "$1" != "--" ]; do
    assigns+=("$1")
    shift
  done
  shift
  : >"$stub_dir/calls"
  rm -f "$stub_dir/health-tries" "$stub_dir/at-restart"
  status=0
  env -i PATH="$stubs:$PATH" HOME="$home" XDG_RUNTIME_DIR="$tmp/run" LC_ALL=C STUB_DIR="$stub_dir" \
    "${assigns[@]}" bash "$deploy_sh" "$@" >"$tmp/out" 2>"$tmp/err" </dev/null || status=$?
}

# recorded prints the tags the current server has on record.
recorded() {
  local state="$home/.local/state/open-poll-streams"
  echo "deployed=$(cat "$state/deployed-tag" 2>/dev/null || echo none) previous=$(cat "$state/previous-tag" 2>/dev/null || echo none) healthy=$(cat "$state/healthy-tag" 2>/dev/null || echo none)"
}
# deployed_image prints the id behind localhost/open-poll-streams:deployed.
deployed_image() { cat "$stub_dir/images/localhost_open-poll-streams_deployed" 2>/dev/null || echo none; }
# calls prints the calls of the last run; count PATTERN counts those that hold PATTERN.
calls() { cat "$stub_dir/calls"; }
count() { grep -c -- "$1" "$stub_dir/calls" || true; }
# says FILE TEXT NAME: the output (out or err) of the last run holds TEXT.
says() {
  if grep -Fq -- "$2" "$tmp/$1"; then
    pass "$3"
  else
    fail "$3 (std$1: '$(tr '\n' '|' <"$tmp/$1")')"
  fi
}
# not_switched: the last run neither changed the deployed image nor restarted the app.
not_switched() {
  expect "... the deployed image is not retagged and the app unit is not restarted" "0 0" \
    "$(count '^podman tag ') $(count '^systemctl --user restart ')"
}

repo=ghcr.io/chandanbsd/open-poll-streams
first=1111111111111111111111111111111111111111
second=2222222222222222222222222222222222222222
third=3333333333333333333333333333333333333333

# preflight is what every deploy calls before it changes anything.
preflight="systemctl --user show-environment
systemctl --user cat open-poll-streams-app.service"
# full_run TAG is every call of a successful deploy of TAG, in order.
full_run() {
  echo "$preflight
podman pull --quiet $repo:$1
systemctl --user start open-poll-streams-db.service
podman run --rm --pull=never --pod open-poll-streams --env-file $home/.config/open-poll-streams/app.env $repo:$1 /app/bin/migrate
podman tag $repo:$1 localhost/open-poll-streams:deployed
systemctl --user reset-failed open-poll-streams-app.service
systemctl --user restart open-poll-streams-app.service
podman healthcheck run open-poll-streams-app
podman inspect --format {{.Image}} open-poll-streams-app
podman image inspect --format {{.Id}} localhost/open-poll-streams:deployed"
}

echo "== static checks (testing $deploy_sh)"
[ -f "$deploy_sh" ] || die "deploy.sh exists ($deploy_sh is missing)"
pass "deploy.sh exists"
if [ -x "$deploy_sh" ]; then pass "deploy.sh is executable"; else fail "deploy.sh is executable"; fi
if bash -n "$deploy_sh" 2>"$tmp/syntax"; then
  pass "bash -n deploy.sh"
else
  fail "bash -n deploy.sh ($(cat "$tmp/syntax"))"
fi
# Nothing below may reach the real programs.
found="$(env -i PATH="$stubs:$PATH" bash -c 'command -v podman; command -v systemctl' | tr '\n' ' ')"
[ "$found" = "$stubs/podman $stubs/systemctl " ] || die "the stand-ins come first on PATH (found '$found')"
pass "the stand-ins for podman and systemctl come first on PATH"

echo "== a first deploy"
new_server main
run_deploy -- "$first"
expect "exit 0" 0 "$status"
expect "pull, start the database, migrate in a one-off container in the pod, retag, restart the app, wait for health, in that order" \
  "$(full_run "$first")" "$(calls)"
expect "the tag is recorded as deployed and healthy, with no previous one" "deployed=$first previous=none healthy=$first" "$(recorded)"
expect "... and was recorded as deployed, not yet healthy, before the app was restarted" "deployed=$first previous=none healthy=none" "$(cat "$stub_dir/at-restart")"
says out "deployed $first; /health is ok (previous tag: none)" "the last line says so"

echo "== a second deploy"
run_deploy -- "$second"
expect "exit 0" 0 "$status"
expect "the same steps for the new tag" "$(full_run "$second")" "$(calls)"
expect "the first tag is recorded as the previous one" "deployed=$second previous=$first healthy=$second" "$(recorded)"
expect "... and at the restart the first tag was still the healthy one" "deployed=$second previous=none healthy=$first" "$(cat "$stub_dir/at-restart")"
says out "(previous tag: $first)" "the last line names the previous tag"
run_deploy -- "$second"
expect "the same tag again: exit 0" 0 "$status"
expect "... and the previous tag is still the first one" "deployed=$second previous=$first healthy=$second" "$(recorded)"

echo "== a health check that passes late"
run_deploy HEALTH_TIMEOUT=30 STUB_HEALTHY_AT=2 -- "$second"
expect "healthy on the second try: exit 0" 0 "$status"
expect "... after asking twice" 2 "$(count '^podman healthcheck run ')"
run_deploy HEALTH_TIMEOUT=09 STUB_HEALTHY_AT=2 -- "$second"
expect "HEALTH_TIMEOUT=09: exit 0" 0 "$status"
says out "waiting up to 9s for /health" "... read as nine seconds"
run_deploy HEALTH_TIMEOUT=010 -- "$second"
expect "HEALTH_TIMEOUT=010: exit 0" 0 "$status"
says out "waiting up to 10s for /health" "... read as ten seconds, not as an octal eight"

echo "== wrong usage: exit 2, nothing called, nothing recorded"
long128="$(printf '%0128d' 0)"
long129="${long128}0"
before="$(recorded)"
# usage_error NAME MESSAGE ARGS...
usage_error() {
  local name="$1" message="$2"
  shift 2
  run_deploy -- "$@"
  expect "$name: exit 2" 2 "$status"
  expect "... nothing was called" "" "$(calls)"
  says err "$message" "... and the message says what is wrong"
}
usage_error "no argument" "usage: deploy.sh <image_tag>"
usage_error "an empty argument" "usage: deploy.sh <image_tag>" ""
usage_error "two arguments" "usage: deploy.sh <image_tag>" "$first" "$second"
usage_error "a tag with a slash" "is not a valid image tag" "main/evil"
usage_error "a tag with a space" "is not a valid image tag" "main evil"
usage_error "a tag that starts with a dash (-x)" "is not a valid image tag" "-x"
usage_error "a tag of 129 characters" "longer than 128 characters" "$long129"
expect "the recorded tags are as before" "$before" "$(recorded)"
new_server longest
run_deploy -- "$long128"
expect "a tag of exactly 128 characters is accepted: exit 0" 0 "$status"
expect "... and is the tag pulled" 1 "$(count "^podman pull --quiet $repo:$long128\$")"

# From here the main server runs $second, with $first on record as the previous tag.
home="$tmp/main/home"
stub_dir="$tmp/main/stub"
image_before="$(deployed_image)"

echo "== a pull that fails"
run_deploy STUB_FAIL=pull -- "$third"
expect "exit 1" 1 "$status"
says err "could not pull $repo:$third" "the message names the image"
says err "Nothing was changed" "... and says nothing was changed"
expect "nothing is called after the pull" "$preflight
podman pull --quiet $repo:$third" "$(calls)"
expect "the recorded tags are untouched" "deployed=$second previous=$first healthy=$second" "$(recorded)"
expect "the deployed image is untouched" "$image_before" "$(deployed_image)"

echo "== a database unit that does not start"
run_deploy STUB_FAIL=db -- "$third"
expect "exit 1" 1 "$status"
says err "the database unit did not start" "the message says so"
expect "no migration runs" 0 "$(count '^podman run ')"
not_switched
expect "the recorded tags are untouched" "deployed=$second previous=$first healthy=$second" "$(recorded)"

echo "== a migration that fails"
run_deploy STUB_FAIL=migrate -- "$third"
expect "exit 1" 1 "$status"
says err "the migration failed. The running app was not touched: it still runs $second." "the message says what still runs"
expect "the migration was tried once" 1 "$(count '^podman run .* /app/bin/migrate$')"
not_switched
expect "the recorded tags are untouched" "deployed=$second previous=$first healthy=$second" "$(recorded)"
expect "the deployed image is untouched" "$image_before" "$(deployed_image)"

echo "== a retag that fails"
run_deploy STUB_FAIL=tag -- "$third"
expect "exit 1" 1 "$status"
says err "could not make $repo:$third the deployed image" "the message says so"
says err "it still runs $second" "... and says what still runs"
expect "the app unit is not restarted" 0 "$(count '^systemctl --user restart ')"
expect "the recorded tags are untouched" "deployed=$second previous=$first healthy=$second" "$(recorded)"
expect "the deployed image is untouched" "$image_before" "$(deployed_image)"

echo "== an app unit that fails to restart"
run_deploy STUB_FAIL=restart -- "$third"
expect "exit 1" 1 "$status"
says err "the app unit failed to restart" "the message says so"
says err "to roll back, run: deploy.sh $second" "... with the rollback hint"
expect "no health check is waited for" 0 "$(count '^podman healthcheck ')"

echo "== a health check that never passes"
new_server unhealthy
run_deploy -- "$first"
expect "(a good deploy first)" 0 "$status"
# HEALTH_TIMEOUT=0 is the shortest wait the script allows: one try, then it gives up.
run_deploy HEALTH_TIMEOUT=0 STUB_HEALTHY_AT=never -- "$second"
expect "exit 1" 1 "$status"
says err "the app did not become healthy within 0s. $second is still the deployed image; nothing was rolled back." "the message says it did not become healthy"
says err "journalctl --user -u open-poll-streams-app.service" "... says where to look"
says err "to roll back, run: deploy.sh $first" "... and gives the rollback hint"
expect "it retagged and restarted once, and rolled nothing back" "1 1" \
  "$(count '^podman tag ') $(count '^systemctl --user restart ')"
expect "the new tag is on record as deployed, the good one still as healthy" "deployed=$second previous=none healthy=$first" "$(recorded)"
run_deploy HEALTH_TIMEOUT=2 STUB_HEALTHY_AT=never -- "$second"
expect "with 2 seconds to wait: exit 1" 1 "$status"
if [ "$(count '^podman healthcheck run ')" -ge 2 ]; then
  pass "... after more than one try"
else
  fail "... after more than one try ($(count '^podman healthcheck run ') tries)"
fi
new_server unhealthy-first
run_deploy HEALTH_TIMEOUT=0 STUB_HEALTHY_AT=never -- "$first"
expect "on a first deploy: exit 1" 1 "$status"
says err "no other tag has deployed successfully here" "... and the hint says there is nothing to roll back to"

echo "== two bad releases in a row"
new_server two-bad
run_deploy -- "$first"
expect "(a good deploy first)" 0 "$status"
run_deploy HEALTH_TIMEOUT=0 STUB_HEALTHY_AT=never -- "$second"
expect "(then a bad one)" 1 "$status"
run_deploy HEALTH_TIMEOUT=0 STUB_HEALTHY_AT=never -- "$third"
expect "the second bad one: exit 1" 1 "$status"
says err "to roll back, run: deploy.sh $first" "the hint names the last tag that worked, not the first bad one"
expect "... which is still the healthy one on record" "deployed=$third previous=none healthy=$first" "$(recorded)"
run_deploy -- "$first"
expect "rolling back to it: exit 0" 0 "$status"
expect "... and no bad tag is recorded as previous" "deployed=$first previous=none healthy=$first" "$(recorded)"

echo "== a tag that worked once and fails when deployed again"
new_server again
run_deploy -- "$first"
run_deploy -- "$second"
expect "(two good deploys first)" 0 "$status"
run_deploy HEALTH_TIMEOUT=0 STUB_HEALTHY_AT=never -- "$second"
expect "exit 1" 1 "$status"
says err "to roll back, run: deploy.sh $first" "the hint names the tag that worked before it, not itself"

echo "== a container left on the old image"
new_server stale
run_deploy -- "$first"
expect "(a good deploy first)" 0 "$status"
run_deploy STUB_FAIL=stale -- "$second"
expect "healthy, but not on the new image: exit 1" 1 "$status"
says err "the running container does not use the image of $second" "the message says so"
says err "to roll back, run: deploy.sh $first" "... with the rollback hint"
expect "... and the tag is not recorded as healthy" "deployed=$second previous=none healthy=$first" "$(recorded)"

echo "== an inspect that fails after the health check"
for broken in inspect image-inspect; do
  new_server "$broken"
  run_deploy -- "$first"
  expect "($broken: a good deploy first)" 0 "$status"
  run_deploy "STUB_FAIL=$broken" -- "$second"
  expect "$broken fails: exit 1" 1 "$status"
  says err "podman could not say which image the app container uses" "... the message says so"
  says err "to roll back, run: deploy.sh $first" "... with the rollback hint"
  expect "... and the tag is not recorded as healthy" "deployed=$second previous=none healthy=$first" "$(recorded)"
done

echo "== settings that stop it before anything is called"
home="$tmp/main/home"
stub_dir="$tmp/main/stub"
run_deploy HEALTH_TIMEOUT=soon -- "$third"
expect "HEALTH_TIMEOUT that is not a number: exit 1" 1 "$status"
expect "... nothing was called" "" "$(calls)"
new_server noenv
rm "$home/.config/open-poll-streams/app.env"
run_deploy -- "$first"
expect "no app env file: exit 1" 1 "$status"
expect "... nothing was called" "" "$(calls)"

echo "== the deploy lock"
home="$tmp/main/home"
stub_dir="$tmp/main/stub"
before="$(recorded)"
run_deploy PATH="$stubs_flock:$stubs:$PATH" -- "$third"
expect "with the lock held (stand-in flock fails): exit 1" 1 "$status"
says err "another deploy.sh is running" "the message says another deploy is running"
expect "it asked flock -n for the lock on file descriptor 9, and did nothing after" "$preflight
flock -n 9" "$(calls)"
expect "the recorded tags are untouched" "$before" "$(recorded)"
if command -v flock >/dev/null 2>&1; then
  # This shell holds the lock on descriptor 8, as a first deploy would hold it.
  exec 8>"$home/.local/state/open-poll-streams/deploy.lock"
  flock -n 8 || die "the test could not take the deploy lock"
  run_deploy -- "$third"
  expect "with the lock held by a real flock(1): a second deploy exits 1" 1 "$status"
  says err "another deploy.sh is running" "... the message says another deploy is running"
  expect "... and nothing is pulled, migrated or restarted" "$preflight" "$(calls)"
  exec 8>&-
  run_deploy -- "$third"
  expect "... and once the lock is free it deploys: exit 0" 0 "$status"
else
  skip "a lock held by a real flock(1) refuses a second deploy: flock is not installed on this host (the Podman machine has it; the stand-in check above covers deploy.sh's side)"
fi

echo "== the image tag rule of deploy.sh and deploy.yml"
# The shell script of the workflow's own step, run as it is written there.
workflow_check="$(awk '
  /^[[:space:]]*- name: / { in_step = ($0 ~ /- name: Check the image tag$/); in_run = 0; next }
  in_step && /^[[:space:]]*run: \|$/ { in_run = 1; next }
  in_run { print }
' "$workflow")"
case "$workflow_check" in
  *'"$IMAGE_TAG" =~'*) pass "the tag check was read from deploy.yml" ;;
  *) die "the tag check was read from deploy.yml (no step named 'Check the image tag' that tests IMAGE_TAG)" ;;
esac
# A server with no app env file: deploy.sh stops there with exit 1, right after it has accepted a
# tag, so asking about a tag runs nothing else.
new_server rule
rm "$home/.config/open-poll-streams/app.env"
# deploy_verdict TAG and workflow_verdict TAG print accept or refuse (or what went wrong).
deploy_verdict() {
  run_deploy -- "$1"
  if [ "$status" = 2 ]; then
    echo refuse
  elif [ "$status" = 1 ] && grep -Fq 'the env file' "$tmp/err"; then
    echo accept
  else
    echo "exit-$status"
  fi
}
workflow_verdict() {
  local s=0
  env -i PATH="$PATH" IMAGE_TAG="$1" bash -c "$workflow_check" >/dev/null 2>&1 || s=$?
  case "$s" in
    0) echo accept ;;
    1) echo refuse ;;
    *) echo "exit-$s" ;;
  esac
}
# rule WANTED TAG... adds to $wrong every tag that either side does not answer with WANTED.
wrong=""
rule() {
  local wanted="$1" tag d w
  shift
  for tag in "$@"; do
    d="$(deploy_verdict "$tag")"
    w="$(workflow_verdict "$tag")"
    [ "$d" = "$wanted" ] && [ "$w" = "$wanted" ] ||
      wrong="$wrong $(printf '%q' "$tag")(wanted:$wanted,deploy.sh:$d,deploy.yml:$w)"
  done
}
rule accept a A 0 _ _x main v1.2.3 a- a. a..b "$first" "$long128"
rule refuse "" - . -x --help .x .. a/b "a b" " a" "a " a:b a@b 'a;b' 'a$b' '`a`' 'a*' $'a\tb' $'a\nb' $'a\n' é aé "$long129" "-$first"
expect "both accept the valid tags and refuse the others" "" "$wrong"
# Every printable ASCII character, first and later in a tag: the two must agree on each.
differ=""
for code in $(seq 32 126); do
  char="$(printf "\\$(printf '%03o' "$code")")"
  for tag in "${char}a" "a${char}"; do
    d="$(deploy_verdict "$tag")"
    w="$(workflow_verdict "$tag")"
    [ "$d" = "$w" ] || differ="$differ $(printf '%q' "$tag")(deploy.sh:$d,deploy.yml:$w)"
  done
done
expect "both answer the same for every printable ASCII character, first or later in a tag" "" "$differ"

echo "== PASS $passes  FAIL $failures  SKIP $skips"
if [ "$failures" -ne 0 ]; then
  echo "== $failures check(s) FAILED" >&2
  exit 1
fi
if [ "$skips" -ne 0 ]; then
  echo "== all checks passed ($skips skipped, see the SKIP lines)"
else
  echo "== all checks passed"
fi
