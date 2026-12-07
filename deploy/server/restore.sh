#!/usr/bin/env bash
# Replaces the production database with the contents of a dump made by backup.sh.
#
#   restore.sh DUMP_FILE [--yes]
#
# DUMP_FILE is a .sql.gz file from backup.sh (open-poll-streams-<UTC time>.sql.gz in the backup
# folder, or the copy of one fetched back from where BACKUP_COPY_COMMAND sends them). Everything
# written to the database after that dump was made is LOST, the voters' answers included.
#
# Installed (as the service user) at ~/.local/bin/restore.sh next to backup.sh, mode 755, which
# it runs for the safety dump; see the handover steps in the header of deploy.sh. Settings come
# from the environment:
#
#   DB_CONTAINER   container to run psql in (default open-poll-streams-db)
#   BACKUP_DIR     where the safety dump goes (default ~/.local/share/open-poll-streams/backups)
#   APP_UNIT       the app's systemd user unit, stopped for the restore and started again after
#                  it (default open-poll-streams-app.service). Set it to the empty string to
#                  touch no unit at all (the local test does this); the migrations are then not
#                  run either, because they need the app's image and env file.
#   APP_CONTAINER  the app's container, for its health check (default open-poll-streams-app)
#   APP_ENV_FILE   the app's env file, for the migration (default ~/.config/open-poll-streams/app.env,
#                  the one deploy.sh reads)
#   STATE_DIR      where the deploy lock is (default ~/.local/state/open-poll-streams, as deploy.sh)
#   HEALTH_TIMEOUT seconds to wait for the app's health check after the restore (default 90)
#
# Confirmation: nothing is changed until you confirm. Pass --yes as the second argument, or run
# it from a terminal and type the database's name when asked. With no terminal and no --yes it
# refuses, so a script or a pasted command with a typo cannot wipe the database.
#
# What it does, in this order (it stops at the first failure):
#   1. checks DUMP_FILE: it exists, is readable, ends in .sql.gz, passes gzip -t and is not empty
#      once decompressed; and that the database container answers. With a unit it also checks that
#      the app's env file and the deployed image exist. Nothing is changed so far.
#   2. asks for the confirmation above.
#   3. takes the deploy lock (flock -n on STATE_DIR/deploy.lock, the lock deploy.sh takes) and keeps
#      it until it exits, so a deploy, which CI can start at any time, cannot run in the middle of
#      a restore and a second restore cannot start. If the lock is held it stops here and changes
#      nothing. If flock is not installed it says so in a WARNING and goes on without protection.
#   4. restores the dump into a NEW scratch database (<name>_restoring) in one transaction and
#      requires at least one table in it. The production database and the app are not touched, so
#      a broken dump is found here, before any downtime.
#   5. stops APP_UNIT, so nothing writes any more.
#   6. takes a safety dump of the CURRENT database with backup.sh (mode 600, in BACKUP_DIR) and
#      prints its path. If that fails the database is left as it is. It deletes no older dump,
#      and it does not run BACKUP_COPY_COMMAND. The file is then renamed
#      pre-restore-open-poll-streams-<UTC time>.sql.gz so that backup.sh's retention, which only
#      looks at open-poll-streams-*.sql.gz, never deletes it: it stays on the server until YOU
#      delete it, and this script never copies it off the server, so copy it off the server
#      yourself. (A database that does not exist, after an earlier restore failed midway, has
#      nothing to save.)
#   7. swaps: DROP DATABASE <name> WITH (FORCE) (which also ends any connection still open) and
#      renames the scratch database to <name>. The dump's objects belong to the database user,
#      as they did before (backup.sh dumps with --no-owner --no-privileges).
#   8. runs the migrations, the way deploy.sh does (a one-off container of the deployed image in
#      the pod: podman run ... localhost/open-poll-streams:deployed /app/bin/migrate), because a
#      dump made before the last deploy has an older schema than the code. A dump from a NEWER
#      schema than the deployed release is not migrated down: restore only dumps made by the
#      deployed release or an older one. If the migration fails the app is not started.
#   9. starts APP_UNIT and waits for its health check, which is 200 only when the database answers.
#  10. prints a last line saying what was restored, that the migrations were run, and where the
#      safety dump is (and that it has to be copied off the server).
#
# If anything fails after the app was stopped, the app is NOT started again by this script. The
# message printed last says whether the database was touched, where the safety dump is, the exact
# command that puts it back, and how to start the app. psql runs inside the database container
# with that container's own POSTGRES_USER and POSTGRES_DB, the way backup.sh runs pg_dump, so the
# database password is never read, passed or printed.
#
# Exit status: 0 restored; 1 failed (the message says where and what state it left); 2 wrong
# usage, or no confirmation given.
set -euo pipefail

DB_CONTAINER="${DB_CONTAINER:-open-poll-streams-db}"
BACKUP_DIR="${BACKUP_DIR:-$HOME/.local/share/open-poll-streams/backups}"
# No colon: an empty APP_UNIT is a choice (touch no unit), and only an unset one gets the default.
APP_UNIT="${APP_UNIT-open-poll-streams-app.service}"
APP_CONTAINER="${APP_CONTAINER:-open-poll-streams-app}"
APP_ENV_FILE="${APP_ENV_FILE:-$HOME/.config/open-poll-streams/app.env}"
STATE_DIR="${STATE_DIR:-$HOME/.local/state/open-poll-streams}"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-90}"
# These must match deploy.sh and the units in this folder (test-backup.sh compares them).
APP_IMAGE="localhost/open-poll-streams:deployed"
POD="open-poll-streams"
export DB_CONTAINER BACKUP_DIR

self_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
self="$self_dir/$(basename "${BASH_SOURCE[0]}")"
backup_script="$self_dir/backup.sh"

say() { printf 'restore.sh: %s\n' "$*"; }
warn() { printf 'restore.sh: %s\n' "$*" >&2; }
die() {
  warn "$*"
  exit 1
}
usage() {
  echo "usage: restore.sh DUMP_FILE [--yes]" >&2
  exit 2
}

# ---- what state a failure leaves, for the message printed on the way out
#   untouched  nothing of the database or the app was changed
#   stopped    the app unit is stopped; the database is as it was
#   swapping   the database is being replaced: it may be missing or only half replaced
#   migrating  the database is replaced; the migration has not finished
#   restored   the database is replaced and migrated; the app is not (yet) healthy
#   done       all finished
state=untouched
scratch=""
scratch_made=0
maint=""
safety=""
tmp=""

# psql_in DATABASE PSQL_ARGS... runs psql in the database container as its own user.
psql_in() {
  podman exec -i -e PGOPTIONS='-c client_min_messages=warning' "$DB_CONTAINER" sh -c \
    'u="${POSTGRES_USER:-postgres}"; d="$1"; shift; exec psql -X -U "$u" -d "$d" -v ON_ERROR_STOP=1 "$@"' \
    restore-psql "$@"
}

# psql_errors FILE prints the error lines of a psql run, without the lines that quote data.
psql_errors() {
  grep -E 'ERROR|FATAL|psql:|error:' "$1" 2>/dev/null |
    grep -Ev '^(LINE|CONTEXT|DETAIL|QUERY|HINT)' | cut -c1-200 | head -n 5 || true
}

restore_command() {
  printf '%q %q --yes' "$self" "$safety"
}

# start_hint prints how to start the app again (nothing when no unit is used).
start_hint() {
  [ -z "$APP_UNIT" ] || warn "To start the app: systemctl --user start $APP_UNIT"
}

on_exit() {
  local status=$?
  trap - EXIT
  set +e
  # The scratch database is dropped unless it may hold the only copy of the restored data.
  if [ "$scratch_made" = 1 ] && { [ "$state" = untouched ] || [ "$state" = stopped ]; }; then
    psql_in "$maint" -q -c "DROP DATABASE IF EXISTS \"$scratch\" WITH (FORCE)" </dev/null >/dev/null 2>&1 ||
      warn "could not drop the scratch database \"$scratch\"; drop it by hand"
  fi
  # Before the app is stopped nothing was changed, and the message that ended the run says so.
  if [ "$status" -ne 0 ] && [ "$state" != untouched ] && [ "$state" != done ]; then
    warn "================================================================"
    case "$state" in
      stopped)
        warn "FAILED. The database was NOT changed, but ${APP_UNIT:-the app} is STOPPED and this script does not start it again."
        [ -z "$safety" ] || warn "The safety dump of the database (identical to what it holds now): $safety"
        start_hint
        ;;
      swapping)
        warn "FAILED MIDWAY. THE DATABASE MAY BE MISSING OR ONLY HALF REPLACED. The app is NOT started."
        if [ -n "$safety" ]; then
          warn "The database as it was before this run: $safety"
          warn "To put it back: $(restore_command)"
        else
          warn "There was no database to save before this run, so there is no safety dump."
          warn "To try again: $(printf '%q %q --yes' "$self" "$dump")"
        fi
        warn "(The restored copy may still be in the database \"$scratch\", which is kept.)"
        warn "Start the app only when the database is right."
        start_hint
        ;;
      migrating)
        warn "The database WAS restored, but the migration failed, so the app is NOT started: it would run against an older schema than its code."
        if [ -n "$safety" ]; then
          warn "The database as it was before this run: $safety"
          warn "To put that back instead: $(restore_command)"
        fi
        warn "To run the migration again by hand: $(printf '%q ' podman run --rm --pull=never --pod "$POD" --env-file "$APP_ENV_FILE" "$APP_IMAGE" /app/bin/migrate)"
        start_hint
        ;;
      restored)
        warn "The database WAS restored, but the app did not become healthy."
        if [ -n "$safety" ]; then
          warn "The database as it was before this run: $safety"
          warn "To put that back instead: $(restore_command)"
        fi
        [ -z "$APP_UNIT" ] || warn "Look at: journalctl --user -u $APP_UNIT -n 50"
        ;;
    esac
    warn "================================================================"
  fi
  [ -z "$tmp" ] || rm -rf "$tmp"
  exit "$status"
}
trap on_exit EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# ---- 1. arguments and the dump file
[ "$#" -eq 1 ] || { [ "$#" -eq 2 ] && [ "$2" = "--yes" ]; } || usage
dump="$1"
confirmed=0
[ "$#" -eq 2 ] && confirmed=1
[ -n "$dump" ] || usage

case "$dump" in
  *.sql.gz) ;;
  *) die "'$dump' does not end in .sql.gz; give a dump made by backup.sh. Nothing was changed." ;;
esac
[ -f "$dump" ] || die "'$dump' is not a file. Nothing was changed."
[ -r "$dump" ] || die "'$dump' is not readable. Nothing was changed."
gzip -t -- "$dump" 2>/dev/null || die "'$dump' is not a valid gzip file. Nothing was changed."
size="$(gzip -dc -- "$dump" | wc -c)" || die "could not read '$dump'. Nothing was changed."
size=$((size))
[ "$size" -gt 0 ] || die "'$dump' is empty once decompressed. Nothing was changed."
# From here on the dump is named by its absolute path in every message and printed command.
dump_dir="$(cd -- "$(dirname -- "$dump")" && pwd)" || die "could not find the folder of '$dump'. Nothing was changed."
dump="$dump_dir/$(basename -- "$dump")"

case "$HEALTH_TIMEOUT" in
  '' | *[!0-9]*) die "HEALTH_TIMEOUT must be a whole number of seconds (it is '$HEALTH_TIMEOUT')" ;;
esac
[ -r "$backup_script" ] || die "backup.sh is not next to this script ($backup_script); it is needed for the safety dump. Nothing was changed."
command -v podman >/dev/null 2>&1 || die "podman is not installed"
tmp="$(mktemp -d)"

# ---- the database container, and its own user and database (the password is never read)
settings="$(podman exec "$DB_CONTAINER" sh -c 'u="${POSTGRES_USER:-postgres}"; printf "%s %s\n" "$u" "${POSTGRES_DB:-$u}"' 2>/dev/null)" ||
  die "the database container '$DB_CONTAINER' did not answer (is it running? set DB_CONTAINER). Nothing was changed."
db="${settings#* }"
# The name goes inside double quotes in SQL, so only plain names are accepted.
case "$db" in
  '' | [0-9]* | *[!A-Za-z0-9_]*) die "the database name '$db' is not a plain name (letters, digits and _); restore it by hand. Nothing was changed." ;;
esac
if [ "${#db}" -gt 50 ]; then
  die "the database name '$db' is too long for the scratch name this script derives from it. Nothing was changed."
fi
scratch="${db}_restoring"
# A connection to the database being dropped is not allowed, so use another one.
maint=postgres
[ "$db" != postgres ] || maint=template1

if [ -n "$APP_UNIT" ]; then
  # An ssh login normally has it; a session without one (CI's) gets the standard place, when it exists.
  if [ -z "${XDG_RUNTIME_DIR:-}" ] && [ -d "/run/user/$(id -u)" ]; then
    export XDG_RUNTIME_DIR="/run/user/$(id -u)"
  fi
  systemctl --user show-environment >/dev/null 2>&1 ||
    die "cannot reach this user's systemd; log in over ssh as the service user. Nothing was changed."
  systemctl --user cat "$APP_UNIT" >/dev/null 2>&1 ||
    die "the unit $APP_UNIT is not installed (set APP_UNIT, or APP_UNIT= to touch no unit). Nothing was changed."
  # The migration after the swap needs both; better to find out now than with the app stopped.
  [ -r "$APP_ENV_FILE" ] ||
    die "the app's env file $APP_ENV_FILE is missing or unreadable (the migration reads it, as deploy.sh does; set APP_ENV_FILE). Nothing was changed."
  podman image exists "$APP_IMAGE" ||
    die "the image $APP_IMAGE does not exist (deploy.sh makes it; the migration uses it). Nothing was changed."
fi

# ---- 2. confirmation
if [ "$confirmed" -ne 1 ]; then
  if [ ! -t 0 ]; then
    warn "no confirmation: there is no terminal to ask on, and --yes was not given. Nothing was changed."
    warn "usage: restore.sh DUMP_FILE --yes   (or run it from a terminal and type the database name)"
    exit 2
  fi
  cat <<EOF
This REPLACES the database "$db" (container $DB_CONTAINER) with the contents of
  $dump
Everything written to the database after that dump was made is lost.
${APP_UNIT:+$APP_UNIT is stopped for the restore and started again after it.
}A safety dump of the current database is taken first.
EOF
  printf 'Type the database name (%s) to continue: ' "$db"
  answer=""
  read -r answer || true
  [ "$answer" = "$db" ] || die "aborted: '$answer' is not the database name. Nothing was changed."
fi
# From here on nothing may read this script's input (an ssh session's, say).
exec </dev/null

# ---- 3. the deploy lock, the same one deploy.sh takes, held until this script exits (success or
# failure). Without it a deploy started by CI in the middle of a restore would migrate against the
# old database, or restart the app this script stopped, and the restore would then destroy what
# that app wrote (or start it against a missing database).
mkdir -p "$STATE_DIR" || die "could not make $STATE_DIR for the deploy lock. Nothing was changed."
if command -v flock >/dev/null 2>&1; then
  exec 9>"$STATE_DIR/deploy.lock"
  flock -n 9 || die "a deploy or another restore is running (it holds $STATE_DIR/deploy.lock). Nothing was changed; try again when it has finished."
else
  warn "WARNING: flock is not installed here, so there is no protection against a concurrent deploy. Do not run deploy.sh, and do not let CI deploy, until this restore has finished."
fi

# ---- 4. restore into a scratch database, which touches neither the database nor the app
say "restoring $dump into the scratch database \"$scratch\" (the app is still running)"
scratch_made=1
psql_in "$maint" -q -c "DROP DATABASE IF EXISTS \"$scratch\" WITH (FORCE)" \
  -c "CREATE DATABASE \"$scratch\" TEMPLATE template0" >/dev/null ||
  die "could not create the scratch database \"$scratch\". Nothing was changed."
if ! gzip -dc -- "$dump" | psql_in "$scratch" -q --single-transaction -f - >/dev/null 2>"$tmp/restore.err"; then
  warn "the dump did not restore into the scratch database:"
  psql_errors "$tmp/restore.err" >&2
  die "the dump is broken or from another PostgreSQL version. Nothing was changed."
fi
tables="$(psql_in "$scratch" -qAt -c "select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace where c.relkind in ('r', 'p') and n.nspname not in ('pg_catalog', 'information_schema') and n.nspname !~ '^pg_toast'" </dev/null)" ||
  die "could not look at the scratch database. Nothing was changed."
case "$tables" in
  '' | 0 | *[!0-9]*) die "the dump restored, but it holds no table; it cannot be a dump of this application's database. Nothing was changed." ;;
esac
say "the dump restored cleanly (tables in it: $tables)"

# ---- 5. stop the app so nothing writes any more
if [ -n "$APP_UNIT" ]; then
  say "stopping $APP_UNIT"
  systemctl --user stop "$APP_UNIT" ||
    die "could not stop $APP_UNIT, so it may still be running; the database was not touched. Look at: systemctl --user status $APP_UNIT"
  state=stopped
fi

# ---- 6. the safety dump of the current database
# A database that is missing (an earlier restore failed midway, and its message sent you here) has
# nothing to save: say so and go on, so the command that message printed always works.
exists="$(psql_in "$maint" -qAt -c "select count(*) from pg_database where datname = '$db'" </dev/null)" ||
  die "could not look for the database \"$db\"; it was left as it is."
if [ "$exists" = 0 ]; then
  warn "the database \"$db\" does not exist, so there is nothing to save; no safety dump is taken"
else
  # backup.sh keeps the newest BACKUP_KEEP dumps and deletes the rest: a restore must delete none
  # (the one just chosen may turn out to be the wrong one), hence the huge number. The dump stays
  # on the server: the copy command is not wanted here (and a by-hand run does not have
  # backup.env's).
  say "taking a safety dump of the current database with backup.sh"
  if ! BACKUP_KEEP=1000000 BACKUP_COPY_COMMAND=: bash "$backup_script" >"$tmp/safety.out" 2>"$tmp/safety.err" </dev/null; then
    cat "$tmp/safety.err" >&2
    die "the safety dump failed, so the database was left as it is."
  fi
  safety="$(sed -n 's/^backup\.sh: wrote \(.*\) ([0-9]* bytes uncompressed)$/\1/p' "$tmp/safety.out" | tail -n 1)"
  [ -n "$safety" ] && [ -s "$safety" ] && gzip -t -- "$safety" 2>/dev/null ||
    die "backup.sh finished but its dump could not be found or is not valid, so the database was left as it is."
  # The name backup.sh gave is the one its retention deletes after BACKUP_KEEP runs. Rename it to
  # one that retention never matches (it only looks at open-poll-streams-*.sql.gz); the mode stays.
  safety_dir="$(cd -- "$(dirname -- "$safety")" && pwd)" || die "could not find the folder of the safety dump $safety, so the database was left as it is."
  pre_restore="$safety_dir/pre-restore-$(basename -- "$safety")"
  [ ! -e "$pre_restore" ] || die "$pre_restore exists already, so the database was left as it is."
  mv -- "$safety" "$pre_restore" || die "could not rename the safety dump $safety to $pre_restore, so the database was left as it is."
  safety="$pre_restore"
  say "safety dump of the current database: $safety"
fi

# ---- 7. replace the database with the restored copy
state=swapping
say "replacing the database \"$db\""
psql_in "$maint" -q -c "DROP DATABASE IF EXISTS \"$db\" WITH (FORCE)" -c "ALTER DATABASE \"$scratch\" RENAME TO \"$db\"" </dev/null >/dev/null ||
  die "could not replace the database \"$db\"."
state=migrating

# ---- 8. the migrations, as deploy.sh runs them (the command is copied from it): a dump made before
# the last deploy has an older schema than the code, and /health would still answer 200 on it.
if [ -n "$APP_UNIT" ]; then
  say "running the migrations of $APP_IMAGE in the pod $POD"
  podman run --rm --pull=never --pod "$POD" --env-file "$APP_ENV_FILE" "$APP_IMAGE" /app/bin/migrate ||
    die "the migration failed."
  migrated="the migrations of $APP_IMAGE were run"
else
  migrated="the migrations were NOT run (no unit is used here)"
fi
state=restored

# ---- 9. start the app again and wait for it
if [ -n "$APP_UNIT" ]; then
  say "starting $APP_UNIT"
  systemctl --user reset-failed "$APP_UNIT" 2>/dev/null || true
  systemctl --user start "$APP_UNIT" || die "$APP_UNIT did not start."
  say "waiting up to ${HEALTH_TIMEOUT}s for the app's health check"
  deadline=$((SECONDS + HEALTH_TIMEOUT))
  # podman healthcheck run is the app unit's own HealthCmd: GET /health, 200 only when the database answers.
  until podman healthcheck run "$APP_CONTAINER" >/dev/null 2>&1; do
    [ "$SECONDS" -lt "$deadline" ] || die "the app did not become healthy within ${HEALTH_TIMEOUT}s."
    sleep 2
  done
fi

state=done
if [ -n "$safety" ]; then
  before="The database as it was before is in the safety dump $safety: it stays on this server until you delete it by hand, and this script never copies it off, so copy it off the server."
else
  before="There was no database before, so there is no safety dump."
fi
newer="A dump from a newer schema than the deployed release is not migrated down: restore only dumps made by the deployed release or an older one."
if [ -n "$APP_UNIT" ]; then
  say "restored $dump into the database \"$db\" (container $DB_CONTAINER); $migrated; $APP_UNIT is running and healthy. $before $newer"
else
  say "restored $dump into the database \"$db\" (container $DB_CONTAINER); $migrated; no unit was touched. $before $newer"
fi
