#!/usr/bin/env bash
# Deploys one image tag on the server, and holds the handover steps.
#
# Deploys one image tag of the app on the server: pulls it, runs the migrations from it,
# makes it the image of the app unit, restarts the unit and waits for /health.
#
#   deploy.sh <image_tag>        # tags are git SHAs: ghcr.io/chandanbsd/open-poll-streams:<tag>
#
# Run as the service user (rootless), on the server, over ssh. It is the only way an image
# changes. Rolling back is running it again with an earlier tag, and a failed deploy prints the
# one to use. It keeps three tags in ~/.local/state/open-poll-streams/: deployed-tag (what the
# app unit runs), healthy-tag (the last one that passed every check) and previous-tag (the one
# that passed before that). It never rolls back by itself, and never prints a secret.
# deploy.sh never reverts the schema: a migration must keep the previous release working
# (expand, then contract in a later release) or a rollback is unsafe.
#
# Optional environment: IMAGE_REPOSITORY (default ghcr.io/chandanbsd/open-poll-streams),
# HEALTH_TIMEOUT (seconds to wait for /health, default 90).
#
# What the Software Engineer provides before the first deploy: the Vultr server, a domain name
# with its DNS record pointing at the server, a place for the backups (the copy command), the
# list of admin emails, read access to the image on ghcr.io, and two ssh key pairs: their own
# (to log in as the service user) and a dedicated passphrase-less one for CI (ssh-keygen -t
# ed25519 -N '' -f ci-deploy; its private half is the DEPLOY_SSH_KEY secret below).
#
# One-time handover steps (the units run rootless, as the user "poll", with lingering). Steps 3
# to 5 are run from a copy of deploy/server/ on the server (a git checkout, or scp).
#
#  As root on the server (Podman 5 or newer with its rootless networking helper, passt; systemd;
#  ports 80/tcp and 443/tcp open in the firewall; there is no HTTP/3, so 443/udp stays closed):
#   1. useradd --create-home --shell /bin/bash poll && loginctl enable-linger poll
#      grep '^poll:' /etc/subuid /etc/subgid   (rootless Podman needs a line in each file; if one
#      is missing: usermod --add-subuids 100000-165535 --add-subgids 100000-165535 poll, with a
#      range that no other line of those files overlaps)
#   2. the service user's ssh keys: your own public key, to log in, and the CI deploy key's
#      public half (ci-deploy.pub), which deploy.yml's DEPLOY_SSH_KEY secret matches:
#        install -d -m 700 -o poll -g poll ~poll/.ssh
#        cat your-key.pub ci-deploy.pub > authorized_keys.new
#        install -m 600 -o poll -g poll authorized_keys.new ~poll/.ssh/authorized_keys
#        rm authorized_keys.new
#   3. install -m 644 99-open-poll-streams.conf /etc/sysctl.d/ && sysctl --system
#
#  As poll (log in with ssh as poll, with your key from step 2; su does not give systemctl --user
#  a session):
#   4. mkdir -p ~/.config/containers/systemd ~/.config/systemd/user ~/.config/open-poll-streams \
#        ~/.local/bin ~/.local/state/open-poll-streams
#      cp open-poll-streams.pod open-poll-streams*.volume open-poll-streams*.container \
#        ~/.config/containers/systemd/
#      cp Caddyfile ~/.config/open-poll-streams/
#      cp pg-backup.service pg-backup.timer ~/.config/systemd/user/
#      install -m 755 backup.sh deploy.sh restore.sh ~/.local/bin/
#   5. for f in db app web backup; do
#        install -m 600 $f.env.example ~/.config/open-poll-streams/$f.env; done
#      then put real values in the four files (backup.env holds the backup copy command). The
#      password in db.env and the one inside DATABASE_URL in app.env must be the same. Each
#      container reads only its own file, so Caddy never gets the secret key or the password.
#   6. podman login ghcr.io          (only if the image is private; a token that can read packages)
#   7. systemctl --user daemon-reload && systemctl --user enable --now pg-backup.timer
#   8. ~/.local/bin/deploy.sh <tag>  (starts the database unit, which starts the pod and through
#      it the app and web units, then migrates and restarts the app on the image of <tag>)
#   9. systemctl --user status open-poll-streams-web   (already started by step 8: it is active)
#  10. podman exec open-poll-streams-app bin/create_admins   (prints each new admin's one-time
#      password once; hand them over, they change it on the settings page)
#  11. curl -fsS https://<domain>/health prints ok.
#
#  On GitHub, for .github/workflows/deploy.yml (Settings > Environments > production):
#   - Required reviewers, and Deployment branches limited to main. image.yml run by hand pushes
#     an image built from any branch, and a branch could change deploy.yml itself: only main's
#     copy of the workflow may read the secrets.
#   - The four secrets of that environment: DEPLOY_HOST (the server's address), DEPLOY_USER
#     (poll), DEPLOY_SSH_KEY (the private half of the CI deploy key) and DEPLOY_HOST_KEY (one
#     known_hosts line, from ssh-keyscan -t ed25519 <host>, checked by another route).
#
# Stopping and starting the server. Everything here was measured in a rootless run of the three
# units as committed (Podman 6.1.4, in the Podman machine; the pod published test ports instead of
# 80 and 443). Run as the service user, over ssh, like the steps above. Not measured: a reboot.
#
#   Stop everything:       systemctl --user stop open-poll-streams-pod.service
#       Web, app and db stop in that order, then the pod, and they stay stopped (nothing came back
#       in 60 s). The site is down until you start it again.
#   Start everything:      systemctl --user start open-poll-streams-pod.service
#       Starts db, app, web in that order; /health answered ok about a second later. From a fully
#       stopped stack, starting any one of the three container units does the same, because each
#       one starts the pod and the pod wants all three. Measured only with the pod unit: when some
#       units were already running, it started just the stopped ones and left the running
#       containers alone (their start times did not change).
#   Restart only the app:  systemctl --user restart open-poll-streams-app.service
#       This is what deploy.sh does. The pod, db and web were not touched (same start times
#       before and after); /health answered 502 for about a second while the app was down.
#
#   NEVER stop the three container units to stop the server, not one by one and not in one
#   command: when the last container exits the pod exits with it, and the pod unit's
#   Restart=always starts the pod and all three containers again within a second (measured
#   twice). Stop the pod unit. Stopping a single container unit is safe and nothing restarts it
#   by itself (watched for 30 s): web alone takes the site down, app alone leaves Caddy
#   answering 502, and db alone stops the app too (the app unit Requires= it) and Caddy answers 502.
#
# Restoring the database from a backup. This REPLACES the production data: everything written after
# the dump was made is lost, so use it only when what is in the database is worse. Copy the dump
# back to the server first if you only have the off-server copy, then:
#
#   restore.sh ~/.local/share/open-poll-streams/backups/open-poll-streams-<time>.sql.gz
#
# It asks you to type the database name (or pass --yes as the second argument). It takes the lock
# that deploy.sh takes and holds it until it exits (measured: a flock -n on that file failed from
# just before its first step to the end; deploy.sh itself was not run against it). It tries the dump
# in a scratch database first, stops the app unit, takes a safety dump of the CURRENT database with
# backup.sh and prints its path, swaps the databases, runs the migrations of the deployed image
# the way deploy.sh does, starts the app unit and waits for its health check.
#
# The safety dump is renamed pre-restore-open-poll-streams-<time>.sql.gz, which the nightly
# retention of backup.sh (newest BACKUP_KEEP, only open-poll-streams-*.sql.gz) never deletes: it
# stays on the server until YOU delete it, and restore.sh never copies it off the server, so copy
# it off the server. A dump from a NEWER schema than the deployed release is not migrated down:
# restore only dumps made by the deployed release or an older one. If it fails after the app was
# stopped it leaves the app stopped and prints the exact command that puts the safety dump back
# (a failed migration is one such failure: the database is restored, the app is not started). The
# header of restore.sh has the details. With a small test database the whole run took about 3 s
# and the site answered 502 for about a second.
#
# Exit status: 0 deployed and healthy; 1 failed (the message says where); 2 wrong usage.
set -euo pipefail

IMAGE_REPOSITORY="${IMAGE_REPOSITORY:-ghcr.io/chandanbsd/open-poll-streams}"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-90}"

# These must match the units in this folder.
DEPLOYED_IMAGE="localhost/open-poll-streams:deployed"
POD="open-poll-streams"
DB_UNIT="open-poll-streams-db.service"
APP_UNIT="open-poll-streams-app.service"
APP_CONTAINER="open-poll-streams-app"

APP_ENV_FILE="$HOME/.config/open-poll-streams/app.env"
STATE_DIR="$HOME/.local/state/open-poll-streams"

say() { printf 'deploy.sh: %s\n' "$*"; }
die() {
  printf 'deploy.sh: %s\n' "$*" >&2
  exit 1
}

if [ "$#" -ne 1 ] || [ -z "$1" ]; then
  echo "usage: deploy.sh <image_tag>" >&2
  exit 2
fi
tag="$1"
# An image tag is letters, digits, _, . and -, at most 128 characters, and does not start with . or -.
case "$tag" in
  *[!A-Za-z0-9_.-]* | -* | .*)
    echo "deploy.sh: '$tag' is not a valid image tag (letters, digits, _ . - only; not starting with . or -)" >&2
    exit 2
    ;;
esac
if [ "${#tag}" -gt 128 ]; then
  echo "deploy.sh: the image tag is longer than 128 characters" >&2
  exit 2
fi
case "$HEALTH_TIMEOUT" in
  '' | *[!0-9]*) die "HEALTH_TIMEOUT must be a whole number of seconds (it is '$HEALTH_TIMEOUT')" ;;
esac
# Decimal, so that 09 or 010 is not read as an octal number.
HEALTH_TIMEOUT=$((10#$HEALTH_TIMEOUT))

# Nothing here reads input, and a command that tried to would take the caller's (an ssh session's).
exec </dev/null

command -v podman >/dev/null 2>&1 || die "podman is not installed"
[ -r "$APP_ENV_FILE" ] || die "the env file $APP_ENV_FILE is missing or unreadable; install app.env.example there (mode 600) and fill it in"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
systemctl --user show-environment >/dev/null 2>&1 ||
  die "cannot reach this user's systemd; log in over ssh as the service user, and check that lingering is on (loginctl enable-linger)"
systemctl --user cat "$APP_UNIT" >/dev/null 2>&1 ||
  die "the unit $APP_UNIT is not installed; copy the Quadlet files to ~/.config/containers/systemd/ and run systemctl --user daemon-reload"

# One deploy at a time.
mkdir -p "$STATE_DIR"
if command -v flock >/dev/null 2>&1; then
  exec 9>"$STATE_DIR/deploy.lock"
  flock -n 9 || die "another deploy.sh is running"
fi

# read_state NAME prints the recorded tag, or nothing.
read_state() {
  if [ -r "$STATE_DIR/$1" ]; then cat "$STATE_DIR/$1"; fi
}
# write_state NAME VALUE replaces the file in one step.
write_state() {
  printf '%s\n' "$2" >"$STATE_DIR/$1.tmp"
  mv -f "$STATE_DIR/$1.tmp" "$STATE_DIR/$1"
}

current="$(read_state deployed-tag)"
healthy="$(read_state healthy-tag)"

# What a failure after the image changed tells the operator: the last tag that passed every
# check, or the one before it when the failing tag is that one.
rollback_hint() {
  local target="$healthy"
  if [ "$target" = "$tag" ]; then target="$(read_state previous-tag)"; fi
  if [ -n "$target" ]; then
    echo "deploy.sh: to roll back, run: deploy.sh $target" >&2
  else
    echo "deploy.sh: no other tag has deployed successfully here, so there is nothing to roll back to" >&2
  fi
}

image="$IMAGE_REPOSITORY:$tag"

say "pulling $image"
podman pull --quiet "$image" >/dev/null ||
  die "could not pull $image. The tag may not exist (images are built only when image.yml is run by hand, and the tag is the git SHA it ran on), or this user may need 'podman login ghcr.io'. Nothing was changed."

say "making sure the database unit is running"
systemctl --user start "$DB_UNIT" ||
  die "the database unit did not start (journalctl --user -u $DB_UNIT shows why). Nothing was changed."

say "running the migrations from $tag in a one-off container in the pod"
podman run --rm --pull=never --pod "$POD" --env-file "$APP_ENV_FILE" "$image" /app/bin/migrate ||
  die "the migration failed. The running app was not touched: it still runs ${current:-no recorded tag}."

say "making $tag the deployed image"
podman tag "$image" "$DEPLOYED_IMAGE" ||
  die "could not make $image the deployed image. The running app was not touched: it still runs ${current:-no recorded tag}."
write_state deployed-tag "$tag"

say "restarting $APP_UNIT"
# Starting the database unit starts the whole pod, app unit included, so on a first deploy the app
# unit has already tried to start before the image existed and may have hit systemd's start limit,
# which would refuse this restart.
systemctl --user reset-failed "$APP_UNIT" 2>/dev/null || true
if ! systemctl --user restart "$APP_UNIT"; then
  echo "deploy.sh: the app unit failed to restart (journalctl --user -u $APP_UNIT shows why); $tag is the deployed image" >&2
  rollback_hint
  exit 1
fi

say "waiting up to ${HEALTH_TIMEOUT}s for /health"
deadline=$((SECONDS + HEALTH_TIMEOUT))
# podman healthcheck run is the app unit's own HealthCmd: GET /health, 200 only when the database answers.
until podman healthcheck run "$APP_CONTAINER" >/dev/null 2>&1; do
  if [ "$SECONDS" -ge "$deadline" ]; then
    echo "deploy.sh: the app did not become healthy within ${HEALTH_TIMEOUT}s. $tag is still the deployed image; nothing was rolled back." >&2
    echo "deploy.sh: look at: journalctl --user -u $APP_UNIT -n 50" >&2
    rollback_hint
    exit 1
  fi
  sleep 2
done

if ! running="$(podman inspect --format '{{.Image}}' "$APP_CONTAINER")" ||
  ! wanted="$(podman image inspect --format '{{.Id}}' "$DEPLOYED_IMAGE")"; then
  echo "deploy.sh: /health answers, but podman could not say which image the app container uses, so $tag is not confirmed" >&2
  rollback_hint
  exit 1
fi
if [ "$running" != "$wanted" ]; then
  echo "deploy.sh: /health answers, but the running container does not use the image of $tag" >&2
  rollback_hint
  exit 1
fi

# Only now is the tag one to roll back to.
if [ -n "$healthy" ] && [ "$healthy" != "$tag" ]; then
  write_state previous-tag "$healthy"
fi
write_state healthy-tag "$tag"
previous="$(read_state previous-tag)"
say "deployed $tag; /health is ok (previous tag: ${previous:-none})"
