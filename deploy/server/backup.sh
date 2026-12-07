#!/usr/bin/env bash
# Dumps the database, keeps the newest dumps and copies the new one off the server.
#
# Dumps the production database to a gzip file, keeps the newest few dumps on the server
# and copies the new one off the server. Run nightly by pg-backup.timer, or by hand.
#
# Installed (as the service user) at ~/.local/bin/backup.sh, mode 755; see the handover
# steps in the header of deploy.sh. Settings come from the environment; pg-backup.service
# reads ~/.config/open-poll-streams/backup.env (see backup.env.example):
#
#   DB_CONTAINER         container to run pg_dump in (default open-poll-streams-db)
#   BACKUP_DIR           where dumps are kept (default ~/.local/share/open-poll-streams/backups)
#   BACKUP_KEEP          how many local dumps to keep, newest first (default 7)
#   BACKUP_COPY_COMMAND  REQUIRED. A shell command that copies the dump off the server. It gets
#                        the dump's path as "$1", for example:
#                          scp -q "$1" backup@backup-host.example:/srv/open-poll-streams/
#                        Where the dumps go is the Software Engineer's to choose; this script
#                        picks no tool. If it is unset or the command fails, this script FAILS.
#
# pg_dump runs inside the database container with that container's own environment, so the
# database password is never read, passed or printed here. Exits non-zero, with a message on
# stderr, on any failure; a failed dump leaves no file behind and deletes nothing.
set -euo pipefail

DB_CONTAINER="${DB_CONTAINER:-open-poll-streams-db}"
BACKUP_DIR="${BACKUP_DIR:-$HOME/.local/share/open-poll-streams/backups}"
BACKUP_KEEP="${BACKUP_KEEP:-7}"

die() {
  printf 'backup.sh: %s\n' "$*" >&2
  exit 1
}

case "$BACKUP_KEEP" in
  '' | *[!0-9]* | 0) die "BACKUP_KEEP must be a whole number of at least 1 (it is '$BACKUP_KEEP')" ;;
esac

# Dumps hold the voters' answers and the admins' password hashes: readable by the owner only.
umask 077
mkdir -p "$BACKUP_DIR"

# UTC timestamp, so names sort by time. A second run in the same second waits for the next one.
stamp() { date -u +%Y%m%dT%H%M%SZ; }
dest="$BACKUP_DIR/open-poll-streams-$(stamp).sql.gz"
while [ -e "$dest" ]; do
  sleep 1
  dest="$BACKUP_DIR/open-poll-streams-$(stamp).sql.gz"
done
partial="$dest.partial"
trap 'rm -f -- "$partial"' EXIT

# The container's own POSTGRES_USER and POSTGRES_DB pick the user and database (the image's
# defaults when unset); the local socket inside the container needs no password.
if ! podman exec "$DB_CONTAINER" sh -c 'u="${POSTGRES_USER:-postgres}"; exec pg_dump -U "$u" -d "${POSTGRES_DB:-$u}" --no-owner --no-privileges' |
  gzip -c >"$partial"; then
  die "pg_dump in container '$DB_CONTAINER' failed; no backup was made"
fi

# The decompressed size is checked too, so a dump that is gzip-valid but empty fails.
size="$(gzip -dc "$partial" | wc -c)" || die "the dump is not valid gzip data; no backup was made"
size=$((size))
[ "$size" -gt 0 ] || die "the dump is empty; no backup was made"

mv -- "$partial" "$dest"
printf 'backup.sh: wrote %s (%s bytes uncompressed)\n' "$dest" "$size"

# Keep the newest BACKUP_KEEP dumps. The names sort by time, so the oldest come first.
dumps=("$BACKUP_DIR"/open-poll-streams-*.sql.gz)
extra=$((${#dumps[@]} - BACKUP_KEEP))
if [ "$extra" -gt 0 ]; then
  for old in "${dumps[@]:0:extra}"; do
    rm -f -- "$old"
    printf 'backup.sh: deleted the old dump %s\n' "$old"
  done
fi

# The copy comes last, so the dump and the retention hold even when it fails.
if [ -z "${BACKUP_COPY_COMMAND:-}" ]; then
  die "BACKUP_COPY_COMMAND is not set, so the dump $dest was NOT copied off the server. Set it in the service user's backup.env to a command that copies \"\$1\" somewhere safe."
fi
copy_status=0
bash -c "$BACKUP_COPY_COMMAND" backup-copy "$dest" </dev/null || copy_status=$?
if [ "$copy_status" -ne 0 ]; then
  die "the copy command (BACKUP_COPY_COMMAND) exited with status $copy_status, so the dump $dest was NOT copied off the server"
fi
printf 'backup.sh: copied %s off the server\n' "$dest"
