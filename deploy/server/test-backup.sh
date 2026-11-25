#!/usr/bin/env bash
# Local check of deploy/server/backup.sh against the dev database (no server needed).
#
#   bash deploy/server/test-backup.sh
#
# It starts the dev database, makes a scratch table with one row, runs backup.sh
# against that container, restores the dump into a scratch database and requires
# the row back. It also checks the failure paths (no copy command, a failing copy
# command, a missing container, a bad BACKUP_KEEP), the retention, `bash -n` on
# every script in deploy/server/, and that the image versions in the Quadlet units
# match deploy/dev/versions.env. The scratch table, the scratch database and the
# temp files are removed at the end, so the dev database's data is left as found.
# The dev database container is left running, as it was found or started.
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
    psql_db postgres -c 'drop database if exists scratch_restore' >/dev/null ||
      echo "warning: could not drop the scratch_restore database" >&2
    psql_db postgres -c 'drop table if exists backup_check' >/dev/null ||
      echo "warning: could not drop the backup_check table" >&2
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

if [ "$failures" -ne 0 ]; then
  echo "== $failures check(s) FAILED" >&2
  exit 1
fi
echo "== all checks passed"
