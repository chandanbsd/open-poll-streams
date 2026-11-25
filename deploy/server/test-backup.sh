#!/usr/bin/env bash
# Local check of deploy/server/backup.sh and restore.sh against the dev database (no server
# needed).
#
#   bash deploy/server/test-backup.sh
#
# It starts the dev database, makes a scratch table with one row, runs backup.sh
# against that container, restores the dump into a scratch database and requires
# the row back. It also checks the failure paths (no copy command, a failing copy
# command, a missing container, a bad BACKUP_KEEP), the retention, `bash -n` on
# every script in deploy/server/, and that the image versions in the Quadlet units
# match deploy/dev/versions.env.
#
# The restore section backs the dev container's default database ("postgres") up, changes it,
# and runs restore.sh on the dump: the original data must be back and the changes gone, the
# safety dump must hold the changes (mode 600), the restore must work with a connection still
# open, and restore.sh must refuse or fail safely (no argument, a missing, non-gzip, empty or
# table-less dump, no confirmation, a failing safety dump, a failing stop, a swap that fails
# midway). The systemd unit and the health check are stand-ins (stub systemctl and podman
# healthcheck programs put first on PATH), so the order of stop, safety dump, restore and start
# is checked here; the real units are tried in the Podman machine, not here.
#
# The scratch tables, the scratch database and the temp files are removed at the end, so the
# dev database's data is left as found. The dev database container is left running, as it was
# found or started. Needs python3 (a pseudo terminal for the confirmation prompt).
# Exits 0 only if every check passes.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
export PODMAN_COMPOSE_WARNING_LOGS=false

server=deploy/server
tmp="$(mktemp -d)"
failures=0
db_started=0

compose() {
  podman compose --env-file deploy/dev/versions.env -f deploy/dev/compose.yaml "$@"
}

# psql_db DATABASE ARGS... runs psql in the dev database container as the superuser.
psql_db() {
  local database="$1"
  shift
  compose exec -T -e PGOPTIONS='-c client_min_messages=warning' db \
    psql -U postgres -d "$database" -v ON_ERROR_STOP=1 -qAt "$@"
}

cleanup() {
  local status=$?
  if [ "$db_started" = 1 ]; then
    # A restore test that went wrong may have left the default database missing: make it again
    # (it only holds this test's scratch tables).
    if [ "$(psql_db template1 -c "select count(*) from pg_database where datname = 'postgres'" 2>/dev/null || true)" = 0 ]; then
      psql_db template1 -c 'create database postgres' >/dev/null ||
        echo "warning: the dev database 'postgres' is missing and could not be created again" >&2
    fi
    psql_db postgres -c "select pg_terminate_backend(pid) from pg_stat_activity where application_name = 'restore-test-conn'" >/dev/null 2>&1 || true
    psql_db postgres -c 'drop database if exists scratch_restore' -c 'drop database if exists postgres_restoring' >/dev/null ||
      echo "warning: could not drop the scratch databases" >&2
    psql_db postgres -c 'drop table if exists backup_check, restore_check, restore_extra' >/dev/null ||
      echo "warning: could not drop the scratch tables" >&2
  fi
  rm -rf "$tmp"
  exit "$status"
}
trap cleanup EXIT

pass() { printf 'PASS  %s\n' "$1"; }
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

echo "== static checks"

[ -f "$server/backup.sh" ] || die "backup.sh exists ($server/backup.sh is missing)"
pass "backup.sh exists"
[ -f "$server/restore.sh" ] || die "restore.sh exists ($server/restore.sh is missing)"
pass "restore.sh exists"
if [ -x "$server/restore.sh" ]; then
  pass "restore.sh is executable"
else
  fail "restore.sh is executable"
fi
expect "restore.sh stops at the first error" "set -euo pipefail" \
  "$(grep -E '^set -[a-z]+' "$server/restore.sh" | head -n 1 || true)"

for script in "$server"/*.sh; do
  if bash -n "$script" 2>"$tmp/syntax"; then
    pass "bash -n $script"
  else
    fail "bash -n $script ($(cat "$tmp/syntax"))"
  fi
done

# The Quadlet units cannot read versions.env, so their image tags are copied from it.
postgres_version="$(sed -n 's/^POSTGRES_VERSION=//p' deploy/dev/versions.env)"
caddy_version="$(sed -n 's/^CADDY_VERSION=//p' deploy/dev/versions.env)"
expect "the db unit pins PostgreSQL $postgres_version, as versions.env does" \
  "Image=docker.io/library/postgres:$postgres_version" \
  "$(grep '^Image=' "$server/open-poll-streams-db.container" || true)"
expect "the web unit pins Caddy $caddy_version, as versions.env does" \
  "Image=docker.io/library/caddy:$caddy_version" \
  "$(grep '^Image=' "$server/open-poll-streams-web.container" || true)"

# The three containers share one pod, and only the pod publishes ports (80 and 443, over TCP):
# no container unit sets PublishPort or Network, and all of them join the pod. No UDP port: HTTP/3
# would run over 443/udp, and pasta's address preservation was measured for TCP only.
expect "the pod publishes exactly 80 and 443, over TCP" "80:80 443:443" \
  "$(sed -n 's/^PublishPort=//p' "$server/open-poll-streams.pod" | tr '\n' ' ' | sed 's/ $//')"
if grep -Ev '^[[:space:]]*#' "$server"/*.pod "$server"/*.container | grep -Eqi '/udp|udp:'; then
  fail "no unit publishes or names a UDP port"
else
  pass "no unit publishes or names a UDP port"
fi
expect "the pod's network is pasta, which keeps each visitor's address" "Network=pasta" \
  "$(grep '^Network=' "$server/open-poll-streams.pod" || true)"
for unit in db app web; do
  expect "the $unit unit joins the pod" "Pod=open-poll-streams.pod" \
    "$(grep '^Pod=' "$server/open-poll-streams-$unit.container" || true)"
  if grep -Eq '^[[:space:]]*(PublishPort|Network)[[:space:]]*=' "$server/open-poll-streams-$unit.container"; then
    fail "the $unit unit publishes no port and sets no network (the pod does)"
  else
    pass "the $unit unit publishes no port and sets no network (the pod does)"
  fi
done
if [ -e "$server/open-poll-streams.network" ]; then
  fail "there is no private network unit (the containers share the pod's namespace)"
else
  pass "there is no private network unit (the containers share the pod's namespace)"
fi
expect "the database listens on the pod's loopback only" "Exec=-c listen_addresses=127.0.0.1" \
  "$(grep '^Exec=' "$server/open-poll-streams-db.container" || true)"

# Each container reads only its own env file. The web container faces the internet and shares the
# pod's loopback with the database, so its environment (`podman inspect`, a crash dump) must hold
# no secret key, no database password and no DATABASE_URL.
env_dir='%h/.config/open-poll-streams'
for unit in db app web; do
  expect "the $unit unit reads only its own env file ($unit.env)" \
    "EnvironmentFile=$env_dir/$unit.env" \
    "$(grep -Ei '^[[:space:]]*Environment(File)?[[:space:]]*=' "$server/open-poll-streams-$unit.container" || true)"
done
# env_names FILE prints the names of the settings in FILE, in order, on one line.
env_names() {
  sed -n 's/^[[:space:]]*\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' "$1" | tr '\n' ' ' | sed 's/ $//'
}
# env_value FILE NAME prints the value of the first NAME= line of FILE.
env_value() { sed -n "s/^[[:space:]]*$2=//p" "$1" | head -n 1; }
expect "db.env.example holds exactly the database's settings" \
  "POSTGRES_USER POSTGRES_PASSWORD POSTGRES_DB" "$(env_names "$server/db.env.example")"
expect "app.env.example holds exactly the app's settings" \
  "DATABASE_URL SECRET_KEY_BASE PHX_HOST ADMIN_EMAILS" "$(env_names "$server/app.env.example")"
expect "web.env.example holds exactly the web server's setting" \
  "SITE_ADDRESS" "$(env_names "$server/web.env.example")"
if grep -Ev '^[[:space:]]*(#|$)' "$server/web.env.example" | grep -Eiq 'SECRET_KEY_BASE|DATABASE_URL|PASSWORD'; then
  fail "web.env.example holds no SECRET_KEY_BASE, DATABASE_URL or PASSWORD"
else
  pass "web.env.example holds no SECRET_KEY_BASE, DATABASE_URL or PASSWORD"
fi
if [ -f "$server/open-poll-streams-web.container" ] &&
  grep -Ev '^[[:space:]]*#' "$server/open-poll-streams-web.container" |
  grep -Eiq 'SECRET_KEY_BASE|DATABASE_URL|PASSWORD|app\.env|db\.env'; then
  fail "the web unit names no secret and no env file but web.env"
else
  pass "the web unit names no secret and no env file but web.env"
fi
# The database's user, password and name are written twice (db.env and DATABASE_URL in app.env),
# so the examples must agree, and so must the domain name in app.env and web.env.
expect "the app's DATABASE_URL example names the database of db.env.example, on 127.0.0.1" \
  "ecto://$(env_value "$server/db.env.example" POSTGRES_USER):$(env_value "$server/db.env.example" POSTGRES_PASSWORD)@127.0.0.1/$(env_value "$server/db.env.example" POSTGRES_DB)" \
  "$(env_value "$server/app.env.example" DATABASE_URL)"
expect "PHX_HOST in app.env.example is the SITE_ADDRESS of web.env.example" \
  "$(env_value "$server/web.env.example" SITE_ADDRESS)" "$(env_value "$server/app.env.example" PHX_HOST)"
# The real files live only on the server.
for env_file in db.env app.env web.env backup.env; do
  if git -C "$root" check-ignore -q "$server/$env_file"; then
    pass ".gitignore covers the real $env_file"
  else
    fail ".gitignore covers the real $env_file"
  fi
done
expect "deploy.sh reads the app's env file for its migration container" \
  'APP_ENV_FILE="$HOME/.config/open-poll-streams/app.env"' "$(grep '^APP_ENV_FILE=' "$server/deploy.sh" || true)"
if grep -Ev '^[[:space:]]*#' "$server/deploy.sh" | grep -Eq 'db\.env|web\.env'; then
  fail "deploy.sh reads neither db.env nor web.env"
else
  pass "deploy.sh reads neither db.env nor web.env"
fi
if grep -Ev '^[[:space:]]*#' "$server/backup.sh" | grep -Eq 'app\.env|db\.env|web\.env'; then
  fail "backup.sh reads none of the containers' env files (pg_dump uses the database container's own environment)"
else
  pass "backup.sh reads none of the containers' env files (pg_dump uses the database container's own environment)"
fi
expect "Caddy proxies to the app on the pod's loopback" "reverse_proxy 127.0.0.1:4000" \
  "$(grep -E '^[[:space:]]*reverse_proxy ' "$server/Caddyfile" | sed 's/^[[:space:]]*//')"
# Caddy's admin API would be reachable by the app and the database in the shared namespace.
if grep -Eq '^[[:space:]]*admin[[:space:]]+off[[:space:]]*$' "$server/Caddyfile"; then
  pass "the Caddyfile turns Caddy's admin API off"
else
  fail "the Caddyfile turns Caddy's admin API off"
fi
# The access log holds visitors' addresses and must stay short: a daily roll (roll_at) and rolled
# files kept at most 120h (5 days), given as hours or days. Comments may mention these.
if grep -Eq '^[[:space:]]*roll_at[[:space:]]+[0-9]{1,2}:[0-9]{2}[[:space:]]*$' "$server/Caddyfile"; then
  pass "the Caddyfile rolls the access log at a set time every day (roll_at)"
else
  fail "the Caddyfile rolls the access log at a set time every day (roll_at)"
fi
keep_for="$(sed -n 's/^[[:space:]]*roll_keep_for[[:space:]]\{1,\}\([^[:space:]]\{1,\}\)[[:space:]]*$/\1/p' "$server/Caddyfile" | head -n 1)"
case "$keep_for" in
  [0-9]*h) keep_hours="${keep_for%h}" ;;
  [0-9]*d) keep_hours=$((${keep_for%d} * 24)) ;;
  *) keep_hours="" ;;
esac
case "$keep_hours" in
  '' | *[!0-9]*) fail "the Caddyfile keeps rolled access logs at most 120h (roll_keep_for is '$keep_for')" ;;
  *)
    if [ "$keep_hours" -ge 1 ] && [ "$keep_hours" -le 120 ]; then
      pass "the Caddyfile keeps rolled access logs at most 120h (roll_keep_for $keep_for)"
    else
      fail "the Caddyfile keeps rolled access logs at most 120h (roll_keep_for $keep_for)"
    fi
    ;;
esac
# HTTP/3 needs 443/udp, which the pod does not publish; Caddy must not advertise it (Alt-Svc h3).
expect "the Caddyfile serves HTTP/1.1 and HTTP/2 only (no HTTP/3)" "protocols h1 h2" \
  "$(grep -E '^[[:space:]]*protocols[[:space:]]' "$server/Caddyfile" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
# trusted_proxies would make Caddy keep (and append to) a client's X-Forwarded-For. Comments may mention it.
if grep -Eq '^[^#]*trusted_proxies' "$server/Caddyfile"; then
  fail "the Caddyfile sets no trusted_proxies"
else
  pass "the Caddyfile sets no trusted_proxies"
fi
expect "the app unit raises the open-file limit" "Ulimit=nofile=65536:65536" \
  "$(grep '^Ulimit=' "$server/open-poll-streams-app.container" || true)"
expect "the app unit never pulls (deploy.sh puts the image there)" "Pull=never" \
  "$(grep '^Pull=' "$server/open-poll-streams-app.container" || true)"
expect "the app unit runs under an init process" "PodmanArgs=--init" \
  "$(grep '^PodmanArgs=' "$server/open-poll-streams-app.container" || true)"
# A restart on an unhealthy check would turn a database outage into a restart loop of the app.
if grep -Eqi '^[[:space:]]*HealthOnFailure[[:space:]]*=' "$server"/*.container; then
  fail "no unit sets HealthOnFailure"
else
  pass "no unit sets HealthOnFailure"
fi

# AutoUpdate would let podman replace an image without deploy.sh. Comments may mention it.
if grep -Eqi '^[[:space:]]*AutoUpdate[[:space:]]*=' "$server"/*.container; then
  fail "no unit sets AutoUpdate (deploy.sh is the only way an image changes)"
else
  pass "no unit sets AutoUpdate (deploy.sh is the only way an image changes)"
fi

if grep -Eq 'PGPASSWORD|POSTGRES_PASSWORD' "$server/backup.sh"; then
  fail "backup.sh never mentions the database password"
else
  pass "backup.sh never mentions the database password"
fi
if grep -Eq 'PGPASSWORD|POSTGRES_PASSWORD' "$server/restore.sh"; then
  fail "restore.sh never mentions the database password"
else
  pass "restore.sh never mentions the database password"
fi
if grep -Ev '^[[:space:]]*#' "$server/restore.sh" | grep -Eq 'app\.env|db\.env|web\.env'; then
  fail "restore.sh reads none of the containers' env files (psql uses the database container's own environment)"
else
  pass "restore.sh reads none of the containers' env files (psql uses the database container's own environment)"
fi

echo "== starting the dev database"
db_started=1
compose up -d --wait db >"$tmp/up.log" 2>&1 || {
  cat "$tmp/up.log" >&2
  die "the dev database did not become healthy"
}
db_id="$(compose ps -q db | head -n 1)"
db_container="$(podman inspect --format '{{.Name}}' "$db_id")"
[ -n "$db_container" ] || die "could not find the dev database container's name"
echo "== the database container is $db_container"

marker="row-$RANDOM-$(date +%s)"
psql_db postgres -c 'drop table if exists backup_check' \
  -c 'create table backup_check (v text)' \
  -c "insert into backup_check values ('$marker')" >/dev/null || die "could not seed backup_check"

# run_backup STDERR_FILE ARGS... runs backup.sh with the env given as ARGS (env syntax),
# its stdout in $tmp/out, its stderr in STDERR_FILE; prints its exit status.
run_backup() {
  local errfile="$1"
  shift
  local status=0
  env -u BACKUP_COPY_COMMAND -u BACKUP_DIR -u BACKUP_KEEP -u DB_CONTAINER "$@" \
    bash "$server/backup.sh" >"$tmp/out" 2>"$errfile" || status=$?
  echo "$status"
}

echo "== backup, copy and restore"
dumps="$tmp/dumps"
copies="$tmp/copies"
mkdir -p "$copies"
# The copy command gets the dump path as $1, so a form that uses it is a plain cp.
status="$(run_backup "$tmp/err" DB_CONTAINER="$db_container" BACKUP_DIR="$dumps" \
  BACKUP_COPY_COMMAND="cp -- \"\$1\" \"$copies/\"")"
expect "backup.sh exits 0" 0 "$status"
dump="$(ls -1 "$dumps"/open-poll-streams-*.sql.gz 2>/dev/null | head -n 1 || true)"
if [ -n "$dump" ] && [ -s "$dump" ]; then
  pass "a non-empty dump exists in BACKUP_DIR"
else
  fail "a non-empty dump exists in BACKUP_DIR (found '$dump')"
fi
if printf '%s' "$(basename "${dump:-none}")" | grep -Eq '^open-poll-streams-[0-9]{8}T[0-9]{6}Z\.sql\.gz$'; then
  pass "the dump's name carries a UTC timestamp ($(basename "$dump"))"
else
  fail "the dump's name carries a UTC timestamp (got '$(basename "${dump:-none}")')"
fi
if [ -n "$dump" ] && gzip -t "$dump" 2>/dev/null; then
  pass "the dump is a valid gzip file"
else
  fail "the dump is a valid gzip file"
fi
if [ -n "$dump" ] && cmp -s "$dump" "$copies/$(basename "$dump")"; then
  pass "the copy command ran and the copy is identical to the dump"
else
  fail "the copy command ran and the copy is identical to the dump"
fi
if [ -z "$(find "$dumps" -name '*.partial' 2>/dev/null)" ]; then
  pass "no .partial file is left behind"
else
  fail "no .partial file is left behind"
fi
mode="$(stat -c '%a' "$dump" 2>/dev/null || stat -f '%Lp' "$dump" 2>/dev/null || true)"
expect "the dump is readable by its owner only (mode 600)" 600 "$mode"

psql_db postgres -c 'drop database if exists scratch_restore' -c 'create database scratch_restore' >/dev/null ||
  die "could not create the scratch_restore database"
if gzip -dc "$dump" | compose exec -T -e PGOPTIONS='-c client_min_messages=warning' db \
  psql -U postgres -d scratch_restore -v ON_ERROR_STOP=1 -q >/dev/null 2>"$tmp/restore-err"; then
  pass "the dump restores into a scratch database without errors"
else
  fail "the dump restores into a scratch database without errors ($(head -n 3 "$tmp/restore-err"))"
fi
expect "the seeded row is back after the restore" "$marker" \
  "$(psql_db scratch_restore -c 'select v from backup_check' 2>/dev/null || true)"
psql_db postgres -c 'drop database scratch_restore' >/dev/null || fail "the scratch database was dropped"

echo "== failure paths"
status="$(run_backup "$tmp/err-unset" DB_CONTAINER="$db_container" BACKUP_DIR="$tmp/dumps-unset")"
if [ "$status" != 0 ]; then
  pass "with BACKUP_COPY_COMMAND unset backup.sh fails (exit $status)"
else
  fail "with BACKUP_COPY_COMMAND unset backup.sh fails (it exited 0)"
fi
if grep -q 'BACKUP_COPY_COMMAND' "$tmp/err-unset"; then
  pass "... and its message on stderr names BACKUP_COPY_COMMAND"
else
  fail "... and its message on stderr names BACKUP_COPY_COMMAND (stderr: '$(cat "$tmp/err-unset")')"
fi

status="$(run_backup "$tmp/err-copy" DB_CONTAINER="$db_container" BACKUP_DIR="$tmp/dumps-copy" \
  BACKUP_COPY_COMMAND='exit 7')"
if [ "$status" != 0 ]; then
  pass "with a failing copy command backup.sh fails (exit $status)"
else
  fail "with a failing copy command backup.sh fails (it exited 0)"
fi
if [ -s "$tmp/err-copy" ]; then
  pass "... and prints a message on stderr"
else
  fail "... and prints a message on stderr"
fi

before="$(ls -1 "$dumps" | tr '\n' ' ')"
status="$(run_backup "$tmp/err-nocontainer" DB_CONTAINER=open-poll-streams-no-such-container \
  BACKUP_DIR="$dumps" BACKUP_COPY_COMMAND=true)"
if [ "$status" != 0 ]; then
  pass "with a missing database container backup.sh fails (exit $status)"
else
  fail "with a missing database container backup.sh fails (it exited 0)"
fi
expect "... and leaves BACKUP_DIR as it was (no partial file, nothing deleted)" \
  "$before" "$(ls -1 "$dumps" | tr '\n' ' ')"

for keep in 0 abc -1; do
  status="$(run_backup "$tmp/err-keep" DB_CONTAINER="$db_container" BACKUP_DIR="$tmp/dumps-keep" \
    BACKUP_KEEP="$keep" BACKUP_COPY_COMMAND=true)"
  if [ "$status" != 0 ]; then
    pass "BACKUP_KEEP=$keep is refused (exit $status)"
  else
    fail "BACKUP_KEEP=$keep is refused (it exited 0)"
  fi
done

echo "== retention"
keep_dir="$tmp/dumps-retention"
made=""
for _ in 1 2 3 4 5; do
  status="$(run_backup "$tmp/err" DB_CONTAINER="$db_container" BACKUP_DIR="$keep_dir" \
    BACKUP_KEEP=3 BACKUP_COPY_COMMAND=true)"
  [ "$status" = 0 ] || fail "retention run exited $status (stderr: '$(cat "$tmp/err")')"
  made="$made $(ls -1 "$keep_dir" | tail -n 1)"
done
expect "five backups with BACKUP_KEEP=3 leave three dumps" 3 "$(ls -1 "$keep_dir" | wc -l | tr -d ' ')"
expect "... and they are the three newest" \
  "$(printf '%s\n' $made | tail -n 3 | tr '\n' ' ')" "$(ls -1 "$keep_dir" | tr '\n' ' ')"

echo "== restore"
command -v python3 >/dev/null 2>&1 || die "python3 is needed for the confirmation prompt check (a pseudo terminal)"
rdir="$tmp/restore"
rdumps="$rdir/dumps"
rsource="$rdir/source"
stubs="$rdir/stubs"
mkdir -p "$rdumps" "$rsource" "$stubs"
real_podman="$(command -v podman)"
: >"$rdir/stub.log"

# Stand-ins for the two programs that need a real server: systemctl (logs each call, and records
# what the backup folder and the data looked like when the unit was stopped and started) and
# `podman healthcheck run` (answers STUB_HEALTH). Every other podman call goes to the real one.
# STUB_FAIL=stop|start makes that systemctl call fail; STUB_FAIL_RENAME=1 makes the swap fail
# after the old database was dropped, which is the worst place for it to fail.
cat >"$stubs/systemctl" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *"--user show-environment"* | *"--user cat "* | *"--user reset-failed "*)
    echo "systemctl $*" >>"$STUB_LOG"
    exit 0
    ;;
  *"--user stop "*)
    echo "systemctl $* dumps=$(ls -1 "$STUB_BACKUP_DIR" | wc -l | tr -d ' ')" >>"$STUB_LOG"
    [ "${STUB_FAIL:-}" != stop ] || exit 1
    exit 0
    ;;
  *"--user start "*)
    rows="$("$REAL_PODMAN" exec "$STUB_DB" psql -U postgres -d postgres -qAt -c "select string_agg(v, ',' order by v) from restore_check" 2>&1 | tr '\n' ' ')"
    echo "systemctl $* dumps=$(ls -1 "$STUB_BACKUP_DIR" | wc -l | tr -d ' ') rows=${rows% }" >>"$STUB_LOG"
    [ "${STUB_FAIL:-}" != start ] || exit 1
    exit 0
    ;;
esac
echo "systemctl $* (unexpected)" >>"$STUB_LOG"
exit 1
STUB
cat >"$stubs/podman" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = healthcheck ] && [ "${2:-}" = run ]; then
  echo "podman $*" >>"$STUB_LOG"
  [ "${STUB_HEALTH:-ok}" = ok ]
  exit $?
fi
if [ -n "${STUB_FAIL_RENAME:-}" ]; then
  args=("$@")
  for i in "${!args[@]}"; do
    case "${args[$i]}" in
      *"RENAME TO"*)
        echo "podman exec ... (the RENAME is made to fail)" >>"$STUB_LOG"
        "$REAL_PODMAN" "${args[@]:0:$((i - 1))}" "${args[@]:$((i + 1))}"
        exit 1
        ;;
    esac
  done
fi
exec "$REAL_PODMAN" "$@"
STUB
chmod 755 "$stubs/systemctl" "$stubs/podman"

# renv sets the environment of a restore.sh run: the dev container, a backup folder of its own,
# no unit (APP_UNIT empty) unless a run says otherwise, and the stand-ins first on PATH.
rr_status=0
renv() {
  env -u APP_UNIT -u HEALTH_TIMEOUT -u APP_CONTAINER -u STUB_FAIL -u STUB_HEALTH -u STUB_FAIL_RENAME \
    PATH="$stubs:$PATH" REAL_PODMAN="$real_podman" STUB_LOG="$rdir/stub.log" STUB_DB="$db_container" \
    STUB_BACKUP_DIR="$rdumps" DB_CONTAINER="$db_container" BACKUP_DIR="$rdumps" APP_UNIT= "$@"
}
# run_restore NAME [VAR=value ...] -- ARGS... runs restore.sh with no terminal on its input, the
# output in $tmp/NAME.out and $tmp/NAME.err, the exit status in rr_status.
run_restore() {
  local name="$1"
  shift
  local assigns=("RESTORE_TEST=1")
  while [ "$1" != "--" ]; do
    assigns+=("$1")
    shift
  done
  shift
  rr_status=0
  renv "${assigns[@]}" bash "$server/restore.sh" "$@" >"$tmp/$name.out" 2>"$tmp/$name.err" </dev/null || rr_status=$?
}
# run_restore_tty NAME ANSWER DUMP runs restore.sh with no --yes in a pseudo terminal, types ANSWER
# when it asks for the database name, and keeps everything it printed in $tmp/NAME.out.
run_restore_tty() {
  local name="$1" answer="$2" dump_file="$3"
  rr_status=0
  python3 -I -c '
import os, pty, select, subprocess, sys, time
answer, cmd = sys.argv[1], sys.argv[2:]
master, slave = pty.openpty()
proc = subprocess.Popen(cmd, stdin=slave, stdout=slave, stderr=slave, close_fds=True)
os.close(slave)
out, sent, deadline = b"", False, time.time() + 120
while time.time() < deadline:
    ready, _, _ = select.select([master], [], [], 0.5)
    if ready:
        try:
            data = os.read(master, 4096)
        except OSError:
            break
        if not data:
            break
        out += data
        if not sent and b"to continue:" in out:
            os.write(master, (answer + "\n").encode())
            sent = True
    elif proc.poll() is not None:
        break
sys.stdout.buffer.write(out)
sys.exit(proc.wait())
' "$answer" env -u APP_UNIT -u STUB_FAIL -u STUB_FAIL_RENAME PATH="$stubs:$PATH" REAL_PODMAN="$real_podman" \
    STUB_LOG="$rdir/stub.log" STUB_DB="$db_container" STUB_BACKUP_DIR="$rdumps" \
    DB_CONTAINER="$db_container" BACKUP_DIR="$rdumps" APP_UNIT= \
    bash "$server/restore.sh" "$dump_file" >"$tmp/$name.out" 2>&1 || rr_status=$?
}

# data_state prints what the dev database holds, as one line, for the checks below.
data_state() {
  local rows extra check
  rows="$(psql_db postgres -c 'select string_agg(v, '"','"' order by v) from restore_check' 2>/dev/null || echo '<error>')"
  extra="$(psql_db postgres -c "select to_regclass('restore_extra') is not null" 2>/dev/null || echo '<error>')"
  check="$(psql_db postgres -c "select to_regclass('backup_check') is not null" 2>/dev/null || echo '<error>')"
  echo "restore_check=$rows restore_extra=$extra backup_check=$check"
}
original_state="restore_check=original-$marker restore_extra=f backup_check=t"
changed_state="restore_check=changed-$marker,original-$marker restore_extra=t backup_check=f"
# change_data makes the changes a restore has to undo: a row added, a table dropped, a table made.
change_data() {
  psql_db postgres -c "insert into restore_check values ('changed-$marker')" \
    -c 'drop table if exists backup_check' -c 'create table if not exists restore_extra (x int)' >/dev/null ||
    die "could not change the data for the restore test"
}
# safety_of NAME prints the safety dump's path that run NAME printed.
safety_of() { sed -n 's/^restore\.sh: safety dump of the current database: //p' "$tmp/$1.out" | tail -n 1; }
# file_mode FILE prints the permission bits.
file_mode() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null || true; }
# databases lists the databases of the dev container (the dev, test and default ones must survive).
databases() { psql_db postgres -c 'select string_agg(datname, '"','"' order by datname) from pg_database'; }

# --- the original data, a dump of it by the real backup.sh, then the changes
psql_db postgres -c 'drop table if exists restore_check, restore_extra' -c 'create table restore_check (v text)' \
  -c "insert into restore_check values ('original-$marker')" >/dev/null || die "could not seed restore_check"
status="$(run_backup "$tmp/err" DB_CONTAINER="$db_container" BACKUP_DIR="$rsource" BACKUP_COPY_COMMAND=true)"
expect "backup.sh makes the dump the restore tests use" 0 "$status"
source_dump="$(ls -1 "$rsource"/open-poll-streams-*.sql.gz | head -n 1)"
expect "the data before the changes" "$original_state" "$(data_state)"
change_data
expect "the data after the changes" "$changed_state" "$(data_state)"
databases_before="$(databases)"
# Eight earlier dumps in the backup folder: backup.sh alone would keep only the newest seven.
for n in 1 2 3 4 5 6 7 8; do
  printf 'earlier dump %s\n' "$n" | gzip -c >"$rdumps/open-poll-streams-2020010${n}T000000Z.sql.gz"
done

# --- refusals: each must leave the database as it is and the (stand-in) unit alone
echo "== restore: refusals"
run_restore none -- ; expect "no argument: exit 2" 2 "$rr_status"
grep -q 'usage: restore.sh DUMP_FILE' "$tmp/none.err" && pass "... with a usage message" || fail "... with a usage message"
run_restore two -- "$source_dump" --no ; expect "a second argument that is not --yes: exit 2" 2 "$rr_status"
run_restore three -- "$source_dump" --yes extra ; expect "three arguments: exit 2" 2 "$rr_status"
run_restore missing -- "$rdir/no-such-dump.sql.gz" --yes ; expect "a missing file: exit 1" 1 "$rr_status"
grep -q 'is not a file' "$tmp/missing.err" && pass "... and the message says so" || fail "... and the message says so"
printf 'this is plain text, not gzip\n' >"$rdir/plain.sql.gz"
run_restore plain -- "$rdir/plain.sql.gz" --yes ; expect "a file that is not gzip: exit 1" 1 "$rr_status"
grep -q 'not a valid gzip' "$tmp/plain.err" && pass "... and the message says so" || fail "... and the message says so"
: | gzip -c >"$rdir/empty.sql.gz"
run_restore empty -- "$rdir/empty.sql.gz" --yes ; expect "an empty dump (valid gzip, nothing inside): exit 1" 1 "$rr_status"
grep -q 'empty once decompressed' "$tmp/empty.err" && pass "... and the message says so" || fail "... and the message says so"
cp "$source_dump" "$rdir/wrong-name.sql"
run_restore badname -- "$rdir/wrong-name.sql" --yes ; expect "a file not ending in .sql.gz: exit 1" 1 "$rr_status"
run_restore noconfirm -- "$source_dump" ; expect "no --yes and no terminal: exit 2 (no confirmation)" 2 "$rr_status"
grep -q 'no confirmation' "$tmp/noconfirm.err" && pass "... and the message says so" || fail "... and the message says so"
run_restore nocontainer DB_CONTAINER=open-poll-streams-no-such-container -- "$source_dump" --yes
expect "a database container that does not answer: exit 1" 1 "$rr_status"
printf 'select 1;\n' | gzip -c >"$rdir/not-a-dump.sql.gz"
printf -- '-- a dump with no table in it\nselect 1;\n' | gzip -c >"$rdir/no-tables.sql.gz"
run_restore notables APP_UNIT=open-poll-streams-app.service -- "$rdir/no-tables.sql.gz" --yes
expect "a dump that holds no table: exit 1" 1 "$rr_status"
grep -q 'holds no table' "$tmp/notables.err" && pass "... and the message says so" || fail "... and the message says so"
printf 'create table x (;\n' | gzip -c >"$rdir/broken.sql.gz"
run_restore broken APP_UNIT=open-poll-streams-app.service -- "$rdir/broken.sql.gz" --yes
expect "a dump with a SQL error in it: exit 1" 1 "$rr_status"
grep -q 'Nothing was changed' "$tmp/broken.err" && pass "... and the message says nothing was changed" || fail "... and the message says nothing was changed"
expect "none of those refusals changed the data" "$changed_state" "$(data_state)"
expect "... and the scratch database was not left behind" 0 \
  "$(psql_db postgres -c "select count(*) from pg_database where datname = 'postgres_restoring'")"
if grep -q 'systemctl --user stop' "$rdir/stub.log"; then
  fail "... and the app unit was never stopped (the dump is tried in a scratch database first)"
else
  pass "... and the app unit was never stopped (the dump is tried in a scratch database first)"
fi
: >"$rdir/stub.log"

# --- confirmation at a terminal
echo "== restore: the confirmation prompt"
run_restore_tty tty-wrong "not-the-name" "$source_dump"
expect "a terminal and the wrong name typed: exit 1" 1 "$rr_status"
grep -q 'Type the database name (postgres)' "$tmp/tty-wrong.out" && pass "... after it asked for the database name" || fail "... after it asked for the database name"
expect "... and the data is as it was" "$changed_state" "$(data_state)"

# --- a safety dump that fails leaves the database as it is
echo "== restore: a failing safety dump"
: >"$rdir/not-a-dir"
run_restore nosafety APP_UNIT=open-poll-streams-app.service BACKUP_DIR="$rdir/not-a-dir" -- "$source_dump" --yes
expect "a safety dump that cannot be written: exit 1" 1 "$rr_status"
grep -q 'safety dump failed' "$tmp/nosafety.err" && pass "... and the message says so" || fail "... and the message says so"
expect "... and the database was NOT replaced" "$changed_state" "$(data_state)"
grep -q 'systemctl --user start' "$rdir/stub.log" && fail "... and the app unit was not started again" || pass "... and the app unit was not started again"
grep -q 'systemctl --user stop' "$rdir/stub.log" && pass "... but the loud message says it was stopped" || fail "... but the loud message says it was stopped"
grep -q 'STOPPED' "$tmp/nosafety.err" && grep -q 'systemctl --user start open-poll-streams-app.service' "$tmp/nosafety.err" &&
  pass "... and it says how to start it" || fail "... and it says how to start it"
: >"$rdir/stub.log"
run_restore nostop APP_UNIT=open-poll-streams-app.service STUB_FAIL=stop -- "$source_dump" --yes
expect "a unit that cannot be stopped: exit 1" 1 "$rr_status"
expect "... and the database was NOT replaced" "$changed_state" "$(data_state)"
: >"$rdir/stub.log"

# --- the real restore, with the unit's stand-in, and a connection still open
echo "== restore: restore with a connection still open"
PGAPPNAME=restore-test-conn podman exec -e PGAPPNAME=restore-test-conn "$db_container" \
  psql -U postgres -d postgres -qAt -c 'select pg_sleep(120)' >/dev/null 2>&1 &
hold_pid=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  [ "$(psql_db postgres -c "select count(*) from pg_stat_activity where application_name = 'restore-test-conn'")" = 1 ] && break
  sleep 0.5
done
expect "a connection from another client is open before the restore" 1 \
  "$(psql_db postgres -c "select count(*) from pg_stat_activity where application_name = 'restore-test-conn'")"
run_restore main APP_UNIT=open-poll-streams-app.service -- "$source_dump" --yes
expect "restore.sh --yes exits 0" 0 "$rr_status"
[ "$rr_status" = 0 ] || sed 's/^/    /' "$tmp/main.err" "$tmp/main.out" >&2
expect "the original data is back, and every change is gone" "$original_state" "$(data_state)"
expect "the connection that was open was ended" 0 \
  "$(psql_db postgres -c "select count(*) from pg_stat_activity where application_name = 'restore-test-conn'")"
# The connection is gone once restore.sh ended it; if it is not, end it here so nothing waits for it.
if kill -0 "$hold_pid" 2>/dev/null; then
  psql_db postgres -c "select pg_terminate_backend(pid) from pg_stat_activity where application_name = 'restore-test-conn'" >/dev/null 2>&1 || true
  kill "$hold_pid" 2>/dev/null || true
fi
wait "$hold_pid" 2>/dev/null || true
expect "no scratch database is left" 0 "$(psql_db postgres -c "select count(*) from pg_database where datname = 'postgres_restoring'")"
expect "the other databases (dev, test) are untouched" "$databases_before" "$(databases)"
main_safety="$(safety_of main)"
if [ -n "$main_safety" ] && [ -s "$main_safety" ] && gzip -t "$main_safety" 2>/dev/null; then
  pass "restore.sh printed the safety dump's path, and it is a valid gzip file"
else
  fail "restore.sh printed the safety dump's path, and it is a valid gzip file (got '$main_safety')"
fi
expect "the safety dump is in BACKUP_DIR" "$rdumps" "$(dirname "${main_safety:-none}")"
expect "the safety dump is readable by its owner only (mode 600)" 600 "$(file_mode "${main_safety:-none}")"
if [ -n "$main_safety" ] && gzip -dc "$main_safety" | grep -q "changed-$marker" &&
  gzip -dc "$main_safety" | grep -q 'restore_extra'; then
  pass "the safety dump holds the changed data (the row and the table that were added)"
else
  fail "the safety dump holds the changed data (the row and the table that were added)"
fi
if [ -n "$main_safety" ] && gzip -dc "$main_safety" | grep -q 'backup_check'; then
  fail "... and not the table that had been dropped"
else
  pass "... and not the table that had been dropped"
fi
expect "all eight earlier dumps are still there (a restore deletes none)" 8 \
  "$(ls -1 "$rdumps" | grep -c '^open-poll-streams-2020')"
expect "the folder holds the earlier dumps and the safety dump, and nothing else" 9 "$(ls -1 "$rdumps" | wc -l | tr -d ' ')"
if [ "$(grep -c . "$rdir/stub.log")" -ge 5 ]; then
  stop_line="$(grep 'systemctl --user stop' "$rdir/stub.log" || true)"
  start_line="$(grep 'systemctl --user start' "$rdir/stub.log" || true)"
  case "$stop_line" in
    *"open-poll-streams-app.service dumps=8") pass "the app unit was stopped first, before any safety dump existed" ;;
    *) fail "the app unit was stopped first, before any safety dump existed (log: '$stop_line')" ;;
  esac
  case "$start_line" in
    *"open-poll-streams-app.service dumps=9 rows=original-$marker") pass "the app unit was started after the safety dump, when the original data was already back" ;;
    *) fail "the app unit was started after the safety dump, when the original data was already back (log: '$start_line')" ;;
  esac
else
  fail "the app unit was stopped and started (stub log: '$(tr '\n' '|' <"$rdir/stub.log")')"
fi
grep -q 'podman healthcheck run open-poll-streams-app' "$rdir/stub.log" && pass "... and its health check was waited for" || fail "... and its health check was waited for"
last_line="$(tail -n 1 "$tmp/main.out")"
case "$last_line" in
  *"restored $source_dump into the database \"postgres\""*"is running and healthy"*"$main_safety") pass "the last line says what was restored and where the safety dump is" ;;
  *) fail "the last line says what was restored and where the safety dump is ('$last_line')" ;;
esac
if grep -qi 'password' "$tmp/main.out" "$tmp/main.err"; then
  fail "nothing printed mentions a password"
else
  pass "nothing printed mentions a password"
fi
: >"$rdir/stub.log"

# --- the same at a terminal, with the right name, and no unit
echo "== restore: the right name typed, no unit"
change_data
run_restore_tty tty-right "postgres" "$source_dump"
expect "a terminal and the right name typed: exit 0" 0 "$rr_status"
expect "... and the original data is back" "$original_state" "$(data_state)"
tty_last="$(grep 'restored ' "$tmp/tty-right.out" | tail -n 1 | tr -d '\r' || true)"
case "$tty_last" in
  *"no unit was touched"*) pass "... and, with APP_UNIT empty, no unit was touched" ;;
  *) fail "... and, with APP_UNIT empty, no unit was touched ('$tty_last')" ;;
esac
[ ! -s "$rdir/stub.log" ] && pass "... (the stand-in systemctl was never called)" || fail "... (the stand-in systemctl was never called)"

# --- the app does not become healthy: the database is restored, and the message says so
echo "== restore: an app that does not become healthy"
change_data
run_restore unhealthy APP_UNIT=open-poll-streams-app.service STUB_HEALTH=fail HEALTH_TIMEOUT=2 -- "$source_dump" --yes
expect "an app that never answers its health check: exit 1" 1 "$rr_status"
expect "... and the database WAS restored" "$original_state" "$(data_state)"
grep -q 'WAS restored, but the app did not become healthy' "$tmp/unhealthy.err" && pass "... and the message says so" || fail "... and the message says so"
grep -q 'To put that back instead' "$tmp/unhealthy.err" && pass "... with the command to put the previous database back" || fail "... with the command to put the previous database back"
: >"$rdir/stub.log"

# --- the swap fails after the old database is gone: loud, no app start, and the printed command works
echo "== restore: a failure midway"
change_data
run_restore midway APP_UNIT=open-poll-streams-app.service STUB_FAIL_RENAME=1 -- "$source_dump" --yes
expect "a swap that fails after the old database was dropped: exit 1" 1 "$rr_status"
grep -q 'FAILED MIDWAY' "$tmp/midway.err" && pass "... and it says so loudly" || fail "... and it says so loudly"
midway_safety="$(sed -n 's/^restore\.sh: The database as it was before this run: //p' "$tmp/midway.err" | head -n 1)"
if [ -n "$midway_safety" ] && [ -s "$midway_safety" ]; then
  pass "... and it prints the safety dump's path"
else
  fail "... and it prints the safety dump's path (got '$midway_safety')"
fi
grep -q 'systemctl --user start' "$rdir/stub.log" && fail "... and the app unit was NOT started against it" || pass "... and the app unit was NOT started against it"
put_back="$(sed -n 's/^restore\.sh: To put it back: //p' "$tmp/midway.err" | head -n 1)"
case "$put_back" in
  *"$midway_safety"*"--yes") pass "... and it prints the exact command that restores the safety dump" ;;
  *) fail "... and it prints the exact command that restores the safety dump ('$put_back')" ;;
esac
# The printed command, run as printed (only the folder and container of this test are set).
put_back_status=0
renv bash -c "$put_back" >"$tmp/putback.out" 2>"$tmp/putback.err" </dev/null || put_back_status=$?
expect "... and that command exits 0" 0 "$put_back_status"
expect "... and puts the data of the moment before the failed restore back" "$changed_state" "$(data_state)"
psql_db postgres -c "select pg_terminate_backend(pid) from pg_stat_activity where application_name = 'restore-test-conn'" >/dev/null 2>&1 || true

if [ "$failures" -ne 0 ]; then
  echo "== $failures check(s) FAILED" >&2
  exit 1
fi
echo "== all checks passed"
