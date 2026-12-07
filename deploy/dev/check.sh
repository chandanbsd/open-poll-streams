#!/usr/bin/env bash
# Checks that the dev database comes up and that both mix and the database answer.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
export PODMAN_COMPOSE_WARNING_LOGS=false

compose() {
  podman compose --env-file deploy/dev/versions.env -f deploy/dev/compose.yaml "$@"
}

compose up -d --wait db

# mix --version prints the Erlang/OTP banner and "Mix <version>"; the word Elixir is not in it
out="$(deploy/dev/mix.sh --version)"
case "$out" in
  *"Mix 1."*) echo "ok: elixir" ;;
  *) echo "fail: elixir, got: $out" >&2; exit 1 ;;
esac

ans="$(compose exec -T db psql -U postgres -tAc 'select 1')"
if [ "$ans" = "1" ]; then
  echo "ok: db"
else
  echo "fail: db, got: $ans" >&2
  exit 1
fi
