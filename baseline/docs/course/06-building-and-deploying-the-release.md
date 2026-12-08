# Building and deploying the release
covers: multi-stage container builds, manual GHCR/SSH workflows, rootless Quadlet pods, backups, and restores

Follows [Big picture](../architecture/README.md#big-picture).

## The flow

```mermaid
flowchart LR
    PR["Pull Request"] -->|"ci.yml & baseline.yml"| CHK["test-deploy.sh, format,<br/>compile, test, hex.audit, check.py"]
    MAN1["Manual workflow_dispatch"] -->|"image.yml"| IMG["podman build app/Containerfile<br/>push ghcr.io/...:<sha>"]
    MAN2["Manual workflow_dispatch<br/>production env gate"] -->|"deploy.yml (StrictHostKeyChecking=yes)"| SSH["ssh ~/.local/bin/deploy.sh <sha>"]
    SSH -->|"pull, migrate, retag :deployed,<br/>restart app, wait /health"| POD["open-poll-streams.pod<br/>Caddy + App + PostgreSQL"]
    TIM["pg-backup.timer 03:15"] -->|"backup.sh"| BAK["~/.local/share/.../backups/<br/>+ BACKUP_COPY_COMMAND"]
```

Code merges pass automatic checks in `.github/workflows/ci.yml` without producing stored images. Building an image (`image.yml`) and deploying it (`deploy.yml`) are two separate manual `workflow_dispatch` runs; on the server, three rootless Podman Quadlet units share one `pasta` pod (`open-poll-streams.pod`) with separate environment files, nightly `backup.sh` dumps, and safe scratch-verified `restore.sh` recovery.

## Walkthrough

### 1. Multi-stage release container and boot guards

`app/Containerfile` builds the Elixir release on `hexpm/elixir:1.20.5-erlang-29.1.3-debian-trixie-20261123-slim` (`mix compile`, `mix assets.deploy`, `mix release`) and copies `/app/_build/prod/rel/open_poll_streams` into a slim `debian:trixie-20261123-slim` runtime image running as `USER nobody`.

At container start (`CMD ["/app/bin/server"]`), `app/config/prod.exs` activates `force_ssl` (`rewrite_on: [:x_forwarded_proto]`, excluding `/health`, `localhost`, and `127.0.0.1`), and `app/config/runtime.exs` fails closed before booting if `DATABASE_URL`, `PHX_HOST`, or a 64+ byte `SECRET_KEY_BASE` is missing:

```elixir
# app/config/runtime.exs
if byte_size(secret_key_base) < 64 do
  raise """
  environment variable SECRET_KEY_BASE is too short: it has #{byte_size(secret_key_base)} bytes and needs at least 64.
  ...
  """
end
```

### 2. CI checks vs. manual image and deploy workflows

Per standard [Start every run that stores an artifact or makes a release by hand](../../standards/artifact-workflows-by-hand.md) and [Image builds run by hand](../../adr/image-builds-run-by-hand.md):

- `.github/workflows/ci.yml` triggers on `pull_request` and `workflow_dispatch`, checks `deploy/server/test-deploy.sh`, starts a `podman system service` socket, starts `db` via `deploy/dev/compose.yaml`, and runs `deps.get --check-locked`, `format --check-formatted`, `compile --warnings-as-errors`, `test`, and `hex.audit` through `deploy/dev/mix.sh`.
- `.github/workflows/image.yml` triggers only on `workflow_dispatch`, builds `app/Containerfile` with versions sourced from `deploy/dev/versions.env`, pushes `ghcr.io/chandanbsd/open-poll-streams:<sha>`, and moves `:main` only when `GITHUB_REF == refs/heads/main`.
- `.github/workflows/deploy.yml` triggers only on `workflow_dispatch` inside the `production` GitHub environment, validates `image_tag` against `^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$`, writes mode-`600` key and `known_hosts` files from `DEPLOY_SSH_KEY` and `DEPLOY_HOST_KEY`, and invokes `~/.local/bin/deploy.sh $IMAGE_TAG` with `StrictHostKeyChecking=yes` ([Deploy by an SSH command with a pinned host key](../../adr/deploy-by-ssh-command-with-a-pinned-host-key.md)).

### 3. Rootless Quadlet pod, `Network=pasta`, and split env files

On the server (`deploy/server/`), systemd's Quadlet generator compiles `open-poll-streams.pod`, three `.volume` units, and three `.container` units for the unprivileged user `poll` (with `loginctl enable-linger poll` and `net.ipv4.ip_unprivileged_port_start=80` in `99-open-poll-streams.conf`):

```ini
# deploy/server/open-poll-streams.pod
[Pod]
PodName=open-poll-streams
Network=pasta
PublishPort=80:80
PublishPort=443:443

[Service]
Restart=always
```

As documented in [One pod with pasta networking](../../adr/one-pod-with-pasta-networking.md) and [One env file per container](../../adr/one-env-file-per-container.md):

- `Network=pasta` forwards TCP ports 80 and 443 while preserving the visitor's source IP (`443/udp` and HTTP/3 `protocols h1 h2` stay off).
- Inside the shared loopback, Caddy proxies to `127.0.0.1:4000`, PostgreSQL listens on `127.0.0.1:5432` (`Exec=-c listen_addresses=127.0.0.1`), and Caddy sets `admin off` so app/DB containers cannot hit port `2019`.
- `db.env`, `app.env`, and `web.env` isolate credentials per container (`deploy/server/test-backup.sh` enforces these invariants statically).

### 4. Zero-auto-update deploys, backups, and scratch-verified restores

`deploy/server/deploy.sh <tag>` takes an `flock` on `~/.local/state/open-poll-streams/deploy.lock`, pulls `ghcr.io/chandanbsd/open-poll-streams:<tag>`, runs `systemctl --user start open-poll-streams-db.service`, runs `/app/bin/migrate` in a one-off container inside the pod (`--pod open-poll-streams --env-file app.env`), retags `:deployed`, writes `deployed-tag`, runs `systemctl --user reset-failed` + `restart open-poll-streams-app.service`, waits for `podman healthcheck run open-poll-streams-app`, verifies the running container's image ID matches `:deployed`, and only then promotes `healthy-tag` / `previous-tag`.

Nightly at `03:15` local time (`pg-backup.timer`), `backup.sh` pipes `pg_dump --no-owner --no-privileges` into gzip (mode `600`), retains `BACKUP_KEEP` (`7`) dumps, and runs `BACKUP_COPY_COMMAND`. When restoring (`deploy/server/restore.sh DUMP_FILE [--yes]`), the script locks `deploy.lock`, restores the dump into `<db>_restoring` **before stopping the app**, stops `open-poll-streams-app.service`, saves a `pre-restore-<name>.sql.gz` safety dump, swaps databases (`DROP DATABASE ... WITH (FORCE)` + `ALTER DATABASE ... RENAME`), runs `/app/bin/migrate` on `:deployed`, and restarts the app.

## Alternatives and why this one

- **Quadlet pod with `Network=pasta` vs. private bridge network or host networking:** [One pod with pasta networking](../../adr/one-pod-with-pasta-networking.md) explains that rootless bridge networking replaced visitor IPs with `10.89.x.x` in Caddy, collapsing every admin login into one rate-limit bucket.
- **TCP only (`h1 h2`) vs. publishing `443/udp` (HTTP/3):** [One pod with pasta networking](../../adr/one-pod-with-pasta-networking.md) disables HTTP/3 because UDP IP preservation through `pasta` was unmeasured and could recreate the rate-limit lockout.
- **Three container `.env` files vs. one shared `app.env`:** [One env file per container](../../adr/one-env-file-per-container.md) removes `SECRET_KEY_BASE`, `DATABASE_URL`, and `POSTGRES_PASSWORD` from the internet-facing Caddy container.
- **Manual `image.yml` + pinned SSH `deploy.sh` vs. push-triggered builds or `AutoUpdate=registry`:** [Image builds run by hand](../../adr/image-builds-run-by-hand.md) and [Deploy by an SSH command with a pinned host key](../../adr/deploy-by-ssh-command-with-a-pinned-host-key.md) keep unrequested images out of GHCR and gate deploys on `production` environment reviewers plus verified SSH host keys.

## Pitfalls and failure modes

- **Stopping the three container units instead of the pod unit:** Because `open-poll-streams.pod` sets `Restart=always`, stopping the three `.container` services makes the pod exit and immediately restart all three containers within a second; always stop `open-poll-streams-pod.service` (`deploy/server/deploy.sh` header).
- **Non-backward-compatible migrations:** `deploy.sh` migrates *before* restarting the app container and never migrates down on rollback, so schema changes must remain compatible with the previous release (`expand, then contract`).
- **`db.env` and `DATABASE_URL` password drift:** PostgreSQL's password appears in both `db.env` and `app.env`'s `DATABASE_URL`, and `postgres` ignores `POSTGRES_PASSWORD` once the volume is initialized (`db.env.example`).
- **Two concurrent `image.yml` builds on one branch:** `image.yml` uses `concurrency: group: image-${{ github.ref }}, cancel-in-progress: false`, so GitHub keeps only one waiting run and drops any intermediate queued run if three are triggered rapidly.
- **`Caddyfile` changes require unit restart:** Because `admin off` disables port `2019`, `caddy reload` fails; run `systemctl --user restart open-poll-streams-web.service` (`deploy/server/Caddyfile`).
- **Pre-restore safety dump cleanup:** `restore.sh` renames safety dumps to `pre-restore-open-poll-streams-<time>.sql.gz`, which `backup.sh`'s retention never deletes and never copies off-server (`restore.sh`).

## Practice

1. Why does `deploy.sh` run `systemctl --user reset-failed "$APP_UNIT"` right before restarting the app unit?
   Expected answer: Starting `open-poll-streams-db.service` starts the whole pod (including `open-poll-streams-app.service`), so on a first deploy the app unit tries to start before `:deployed` exists and can hit systemd's start-limit (`deploy/server/deploy.sh` lines 228-231).
2. In `deploy/server/deploy.sh`, why is `previous-tag` updated only *after* `podman healthcheck run` and image-ID verification pass?
   Expected answer: If two bad releases deploy in a row, updating `healthy-tag`/`previous-tag` before health verification would point the rollback hint at the first bad tag instead of the last healthy release (`deploy/server/deploy.sh` lines 198-206 and 263-267).
3. Why does `deploy/server/Caddyfile` omit `trusted_proxies` and set `admin off`?
   Expected answer: Omitting `trusted_proxies` forces Caddy to replace client-supplied `X-Forwarded-For` with the real TCP peer IP from `pasta`, and `admin off` prevents the app or DB container in the shared pod network namespace from reconfiguring Caddy on `127.0.0.1:2019` (`deploy/server/Caddyfile` lines 13-17 and 65-70).
