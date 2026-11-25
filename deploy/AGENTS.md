# Deploy

Compose files, Containerfiles, Quadlet units, scripts and CI for running the app. Everything runs in Podman containers, rootless as the engine; nothing is installed on the host.

## Commands

Compose commands use `podman compose` (docker-compose is the provider) with the version file and compose file given explicitly:

- `podman compose --env-file deploy/dev/versions.env -f deploy/dev/compose.yaml up -d --wait db` starts the dev database and waits until it is healthy.
- The same command with `down` stops it and keeps the data in the `db-data` volume; with `down -v` it also deletes the data.
- `deploy/dev/mix.sh <mix args>` runs mix in the `mix` service (profile `tools`) with `app/` mounted at `/work`.
- `deploy/dev/check.sh` brings the database up and requires that mix and the database both answer; it exits 0 only then.

The local checks below each exit 0 only if every check passes and print PASS or FAIL per check:

- `bash deploy/local/smoke.sh` builds the release image, runs it with its database from `deploy/local/compose.yaml` and checks the app through port 4000. It takes minutes; run it when you change the Containerfile, the compose file or anything the app does at start-up. `SMOKE_RESET=1` also deletes the database volume.
- `bash deploy/server/test-proxy.sh` starts the same stack with `local/compose.proxy.yaml` on top (the real `deploy/server/Caddyfile` in front of the app, plain HTTP on port 8080, Caddy in the app's network namespace as in the server's pod) and checks the proxy trust model through it: a spoofed `X-Forwarded-For` does not get past the sign-in limit, the app's limiter counts the sign-ins under the address Caddy logged as `remote_ip` and never under a spoofed one, sign-in, `/health` and a websocket upgrade work through Caddy, and the access log holds no session cookie. This stack is on a compose bridge network, where rootless Podman shows every connection as coming from the container's own address, so the test cannot show that a visitor keeps their own address; the server's pod (pasta) does that and the test does not run it. It takes a few minutes (it waits out the one-minute sign-in window once). Run it when you change the Caddyfile, `compose.proxy.yaml`, the app's client-address handling or the sign-in limit.
- `bash deploy/server/test-backup.sh` runs `backup.sh` against the dev database (it starts it), restores the dump into a scratch database, checks the failure paths and the retention, runs `bash -n` on every script in `deploy/server/` and checks the Quadlet units and Caddyfile (the units pin the PostgreSQL and Caddy versions of `deploy/dev/versions.env`; the pod publishes exactly ports 80, 443 and 443/udp with `Network=pasta`; every container joins the pod and sets no port or network; the database listens on 127.0.0.1; the app unit raises the open-file limit, never pulls and runs under an init; the Caddyfile proxies to `127.0.0.1:4000`, turns the admin API off, sets no `trusted_proxies`, and rolls its access log daily (`roll_at`) with rolled files kept at most 120h; no unit sets `AutoUpdate` or `HealthOnFailure`). It leaves the dev data as it found it. Run it when you change `backup.sh`, the units' image tags or `versions.env`.

Lint the workflows (from the repository root, which actionlint finds through `.git`; it also runs shellcheck on the `run:` scripts, and exits 0 only when clean):

- `podman run --rm -v "$PWD":/repo -w /repo docker.io/rhysd/actionlint:1.7.12` is pinned to 1.7.12, the newest release when it was chosen (2026-11-25; GitHub release v1.7.12 of 2026-03-30, Docker Hub tag `1.7.12` with digest `sha256:b1934ee5f1c509618f2508e6eb47ee0d3520686341fec936f3b79331f9315667`). To move it, look up the newest release again; never use a floating tag.

Validate the Quadlet units without a server by running the generator's dry run in the Podman machine, after copying the unit files into a temporary folder there (leave out the macOS `._` files: `COPYFILE_DISABLE=1 tar ...`):

- `podman machine ssh 'QUADLET_UNIT_DIRS=/tmp/quadlet-check /usr/libexec/podman/quadlet -dryrun -user'` prints the generated units and exits non-zero on any error. It checks the syntax and keys of the units, not that the containers run.

Set `PODMAN_COMPOSE_WARNING_LOGS=false` to silence the provider warning (the scripts already do).

## Layout

- `dev/compose.yaml` has the `db` and `mix` services and the named volumes `db-data`, `hex-cache` and `mix-cache`.
- `dev/versions.env` holds the Elixir, OTP, Debian, PostgreSQL and Caddy versions, with the evidence for them. The Quadlet units cannot read it, so they pin PostgreSQL and Caddy themselves and `test-backup.sh` compares.
- `dev/mix.Containerfile` builds the `mix` image: the hexpm Elixir image plus git.
- `dev/mix.sh` and `dev/check.sh` are the wrappers above.
- `local/compose.yaml` runs the release image with its database (`db`, `app`) and the load test (`loadtest`, profile `loadtest`). `local/smoke.sh` is its end-to-end check. `local/compose.proxy.yaml` is an override that adds Caddy (`web`, in the app's network namespace) with the real Caddyfile; `server/test-proxy.sh` uses it, and `smoke.sh` does not.
- `server/` is everything the Vultr server needs, installed by hand as the rootless service user (the handover steps are in the header of `server/deploy.sh`):
  - Quadlet units: `open-poll-streams.pod` (one pod, `Network=pasta`, which publishes ports 80, 443 and 443/udp and keeps each visitor's address; the containers reach each other on `127.0.0.1`), the volumes `open-poll-streams-db.volume`, `open-poll-streams-caddy.volume` and `open-poll-streams-caddy-logs.volume`, and the containers `open-poll-streams-db.container`, `open-poll-streams-app.container` and `open-poll-streams-web.container`, which join the pod and publish nothing themselves. No unit has `AutoUpdate`: `deploy.sh` is the only way an image changes.
  - `Caddyfile` is the web server config (`SITE_ADDRESS` from the env file, the admin API off, no `trusted_proxies` on purpose, the access log rolled at 00:00 and at 10 MiB with rolled files kept 120h). `app.env.example` and `backup.env.example` list the settings, with placeholders only; the real files live on the server and are never committed.
  - `deploy.sh <image_tag>` pulls the image, migrates in a one-off container in the pod, retags it as `localhost/open-poll-streams:deployed`, restarts the app unit and waits for `/health`. Rolling back is running it with the previous tag, which it records.
  - `backup.sh` dumps the database to a gzip file, keeps the newest few and runs `BACKUP_COPY_COMMAND` to copy the dump off the server; `pg-backup.service` and `pg-backup.timer` run it nightly.
  - `99-open-poll-streams.conf` is the sysctl drop-in that lets the rootless user bind ports 80 and 443.
  - `test-backup.sh` and `test-proxy.sh` are the local checks above.
- `.github/workflows/` (at the repository root) holds the three workflows. Each starts with a comment saying what it is, what triggers it and what it needs, and they can only be proven on GitHub:
  - `ci.yml` (pull requests and manual runs) checks that `podman compose` has a provider, starts a Podman API socket, starts the dev database with the command above, then runs `deploy/dev/mix.sh` for `deps.get`, `format --check-formatted`, `compile --warnings-as-errors`, `test` and `hex.audit`, and takes the stack down. The fresh runner has no `deps/` and no Hex, hence `deps.get`.
  - `image.yml` (push to `main` and manual runs) builds `app/Containerfile` with the build arguments from `dev/versions.env` and pushes `ghcr.io/chandanbsd/open-poll-streams:<git sha>`, and `:main` only from the main branch. It is the only job with `packages: write`.
  - `deploy.yml` (manual, GitHub environment `production`, which needs required reviewers as the gate) checks the tag against `deploy.sh`'s rule before any ssh, then runs `~/.local/bin/deploy.sh <tag>` as the service user with the secrets `DEPLOY_HOST`, `DEPLOY_USER`, `DEPLOY_SSH_KEY` and `DEPLOY_HOST_KEY` (a known_hosts line; the host key is always checked).
  - Rules for all three: only GitHub-owned actions, pinned to a full commit SHA with the version in a comment; no expression from user input or a secret inside a `run:` script, pass it through `env:`; `permissions:` as small as the job allows; no floating image tags.
