# Deploy

Compose files, Containerfiles, Quadlet units, scripts, and CI workflows for running and deploying `open-poll-streams` in rootless Podman containers. Full topology, environment tables, and runbooks live in [baseline/docs/deploy/README.md](../baseline/docs/deploy/README.md).

## Commands

Run Compose commands with explicit `--env-file` and `-f` flags (scripts set `PODMAN_COMPOSE_WARNING_LOGS=false`):

- `podman compose --env-file deploy/dev/versions.env -f deploy/dev/compose.yaml up -d --wait db` — start the dev PostgreSQL container (`down` preserves `db-data`; `down -v` deletes it).
- `deploy/dev/mix.sh <mix args>` — run Mix inside the `mix` service container (`app/` mounted at `/work`).
- `deploy/dev/check.sh` — start dev `db` and verify Mix and PostgreSQL respond.
- `bash deploy/local/smoke.sh` — build release image and check the local stack on `127.0.0.1:4000` (`SMOKE_RESET=1` drops the volume).
- `bash deploy/loadtest/run.sh VIEWERS ANSWERS_PER_SECOND DURATION_SECONDS [poll.loadtest options]` — run a local load test (`LOADTEST_RESET=1` drops the volume). Never set `LOADTEST_ALLOW_HOSTED`; hosted load tests require the Software Engineer's explicit go ([load-testing.md](../baseline/standards/load-testing.md)).
- `bash deploy/server/test-proxy.sh` — test Caddy's `X-Forwarded-For` replacement and WebSocket proxying on `127.0.0.1:8080`.
- `bash deploy/server/test-backup.sh` — test `backup.sh` and `restore.sh` against the dev DB and verify Quadlet/Caddyfile/version invariants.
- `bash deploy/server/test-deploy.sh` — test `deploy.sh` step ordering and `deploy.yml` tag validation with stand-ins.
- `bash deploy/loadtest/test-cpu.sh` — test `run.sh` cgroup CPU arithmetic without Podman.
- `podman run --rm -v "$PWD":/repo -w /repo docker.io/rhysd/actionlint:1.7.12` — lint `.github/workflows/*.yml` and embedded shell blocks.
- `podman machine ssh 'QUADLET_UNIT_DIRS=/tmp/quadlet-check /usr/libexec/podman/quadlet -dryrun -user'` — dry-run Quadlet unit files copied without macOS `._` metadata (`COPYFILE_DISABLE=1`).

## Agent constraints

- Every script, YAML, Compose, Containerfile, Caddyfile, unit, and `.env.example` file must start with a one-line header comment ([file-header-comments.md](../baseline/standards/file-header-comments.md)).
- Pin action SHAs and image tags explicitly (`deploy/dev/versions.env`); never use floating tags or pass user input/secrets inline inside workflow `run:` scripts.
- Never commit real `deploy/server/*.env` files (`.gitignore` excludes `db.env`, `app.env`, `web.env`, `backup.env`).
