# Deployment
covers: how the system is configured, built, deployed, backed up, restored, rolled back and troubleshot

## Topology

```mermaid
flowchart TB
    USR["Browsers (Voters & Admins)"] -->|"TCP 80 / 443<br/>TLS + HTTP/1.1 & HTTP/2"| FW["Server Firewall<br/>80/tcp, 443/tcp, 22/tcp open<br/>443/udp closed"]
    CI["GitHub Actions Runner<br/>deploy.yml (production env)"] -->|"SSH 22/tcp<br/>StrictHostKeyChecking=yes"| FW
    ADM["Operator"] -->|"SSH 22/tcp<br/>as user poll"| FW
    FW -->|"pasta forwards 80 & 443<br/>preserving peer IP"| POD
    subgraph POD["Rootless Podman Pod: open-poll-streams.pod (Network=pasta)"]
        WEB["open-poll-streams-web<br/>Caddy 2.11.9<br/>web.env, admin off"] -->|"127.0.0.1:4000"| APP["open-poll-streams-app<br/>Phoenix Release<br/>app.env, nofile=65536"]
        APP -->|"127.0.0.1:5432"| DB["open-poll-streams-db<br/>PostgreSQL 19.0<br/>db.env, listen_addresses=127.0.0.1"]
    end
    WEB --- V1[("open-poll-streams-caddy<br/>open-poll-streams-caddy-logs")]
    DB --- V2[("open-poll-streams-db")]
    DB -->|"pg-backup.timer 03:15"| BAK["backup.sh -> BACKUP_COPY_COMMAND"]
```

Three rootless Podman containers run under user `poll` in a single Quadlet pod ([One pod with pasta networking](../../adr/one-pod-with-pasta-networking.md)). Only Caddy faces the internet; Caddy's admin API (`2019`) is off, PostgreSQL binds `127.0.0.1`, and secrets stay split across separate `.env` files ([One env file per container](../../adr/one-env-file-per-container.md)).

## Environments

| Environment | How it runs | Purpose | Key differences from production |
|---|---|---|---|
| **Local dev** | `deploy/dev/compose.yaml` (`db`, profile `tools` `mix`) via `deploy/dev/mix.sh` | Development and ExUnit tests | Uses `postgres:19.0` with `postgres`/`postgres` on bridge network, code reloading, `check_origin: false`, dev `secret_key_base`, no Caddy. |
| **Local release & proxy** | `deploy/local/compose.yaml` (`smoke.sh`, `loadtest/run.sh`) + `deploy/local/compose.proxy.yaml` (`test-proxy.sh`) | Release image smoke tests, local load testing, and Caddy `X-Forwarded-For` checks | Runs release `app/Containerfile` on bridge network (`127.0.0.1:4000` or `:8080` with `SITE_ADDRESS=http://:8080`); `force_ssl` active except `/health` and `localhost`/`127.0.0.1`. |
| **CI** | `.github/workflows/ci.yml` and `baseline.yml` on `ubuntu-24.04` | Automated PR checks (`test-deploy.sh`, format, compile, ExUnit, `hex.audit`, `baseline/check.py`) | Ephemeral runner starting `podman system service` socket and dev `compose.yaml`; no registry push or deploy. |
| **Production** | Rootless Podman Quadlet on a single Linux host (`deploy/server/`) | Serves live traffic over HTTPS | Uses `Network=pasta`, TLS certs in `open-poll-streams-caddy` volume, split `db.env`/`app.env`/`web.env`, GHCR `:sha` images, nightly `pg-backup.timer`. |

## Configuration and secrets

### Runtime environment files (`~/.config/open-poll-streams/*.env`)

| Name | Purpose | Default | Where set | Secret? |
|---|---|---|---|---|
| `POSTGRES_USER` | PostgreSQL role created on first start (must match `DATABASE_URL`) | None (`open_poll_streams` in example) | `db.env` | No |
| `POSTGRES_PASSWORD` | PostgreSQL password (letters/digits only; must match `DATABASE_URL`) | None | `db.env` | Yes |
| `POSTGRES_DB` | PostgreSQL database name created on first start (must match `DATABASE_URL`) | None (`open_poll_streams_prod` in example) | `db.env` | No |
| `DATABASE_URL` | Ecto PostgreSQL connection string (`ecto://USER:PASS@127.0.0.1/DB`) | None (required at boot in prod) | `app.env` | Yes |
| `SECRET_KEY_BASE` | Signs/encrypts session cookies (`>= 64` bytes; `openssl rand -hex 32`) | None (required at boot in prod) | `app.env` | Yes |
| `PHX_HOST` | Public domain for URLs and LiveView WebSocket `check_origin` (matches `SITE_ADDRESS`) | None (required at boot in prod) | `app.env` | No |
| `ADMIN_EMAILS` | Comma-separated emails read by `bin/create_admins` | Empty string `""` | `app.env` | No |
| `PORT` | HTTP listen port inside app container (leave unset for unit `HealthCmd` on 4000) | `4000` (`runtime.exs`) | `app.env` (unset) | No |
| `POOL_SIZE` | Ecto PostgreSQL connection pool size | `10` (`runtime.exs`) | `app.env` (optional) | No |
| `ECTO_IPV6` | Set `true` or `1` to enable IPv6 DB sockets | Unset (disabled) | `app.env` (optional) | No |
| `DNS_CLUSTER_QUERY` | DNS clustering query (`:ignore` when unset) | Unset | `app.env` (optional) | No |
| `SITE_ADDRESS` | Public domain name Caddy serves and obtains TLS certificates for | None (`poll.example.com` in example) | `web.env` | No |
| `BACKUP_COPY_COMMAND` | Shell command receiving dump path as `$1` to copy off-server (required by `backup.sh`) | None (fails if unset) | `backup.env` | Operational |
| `BACKUP_KEEP` | Number of local `open-poll-streams-*.sql.gz` dumps kept | `7` | `backup.env` (optional) | No |
| `BACKUP_DIR` | Local backup storage directory | `~/.local/share/open-poll-streams/backups` | `backup.env` (optional) | No |
| `DB_CONTAINER` | Container name for `pg_dump` / `psql` | `open-poll-streams-db` | `backup.env` / env | No |

### Build versions and CI secrets

| Name | Purpose | Default | Where set | Secret? |
|---|---|---|---|---|
| `ELIXIR_VERSION` / `OTP_VERSION` / `DEBIAN_VERSION` | Pinned Elixir, Erlang/OTP, and Debian Trixie base image tags | `1.20.5` / `29.1.3` / `trixie-20261123` | `deploy/dev/versions.env` | No |
| `POSTGRES_VERSION` / `CADDY_VERSION` | Pinned PostgreSQL and Caddy tags (checked against Quadlet units by `test-backup.sh`) | `19.0` / `2.11.9` | `deploy/dev/versions.env` & `.container` units | No |
| `DEPLOY_HOST` | Server hostname/IP matching `DEPLOY_HOST_KEY` | None | GitHub `production` env | Yes |
| `DEPLOY_USER` | Rootless SSH service user (`poll`) | None | GitHub `production` env | Yes |
| `DEPLOY_SSH_KEY` | Passphrase-less Ed25519 private key matching `~poll/.ssh/authorized_keys` | None | GitHub `production` env | Yes |
| `DEPLOY_HOST_KEY` | Verified `known_hosts` line (`ssh-keyscan -t ed25519 <host>`) | None | GitHub `production` env | Yes |
| `GITHUB_TOKEN` | Scoped `packages: write` token used by `image.yml` to push to GHCR | Auto-provided by GitHub Actions | `image.yml` | Yes |

## Pipeline

```mermaid
flowchart LR
    PR["Pull Request"] -->|"automatic"| CI["ci.yml<br/>test-deploy.sh, format, compile, test, hex.audit"]
    PR -->|"automatic"| BL["baseline.yml<br/>baseline/check.py + mmdc"]
    DISP1["Manual workflow_dispatch<br/>chosen ref"] --> IMG["image.yml<br/>build app/Containerfile -> push :<sha><br/>push :main if ref is main"]
    IMG -->|"image tag = git SHA"| GATE["GitHub production env<br/>required reviewers + main branch only"]
    DISP2["Manual workflow_dispatch<br/>image_tag input"] --> GATE
    GATE --> DEP["deploy.yml<br/>validate tag, ssh StrictHostKeyChecking=yes<br/>~/.local/bin/deploy.sh <tag>"]
```

- **Version selection and promotion:** Commits are never built into stored images on push ([Image builds run by hand](../../adr/image-builds-run-by-hand.md)). An operator triggers `image.yml` manually on a commit (`<git sha>`), waits for it to push `ghcr.io/chandanbsd/open-poll-streams:<sha>`, and then triggers `deploy.yml` with `image_tag=<sha>`. Because `image.yml` can push SHA tags from any branch while `deploy.yml` runs from `main`, the GitHub `production` environment requires both **Required reviewers** and **Deployment branches limited to `main`**.

## Infrastructure as code

The repository holds declarative server configuration in `deploy/server/` (no remote state backend or Terraform exists; files are copied to the server by hand):

- **Quadlet units:** `open-poll-streams.pod`, `open-poll-streams-db.volume`, `open-poll-streams-caddy.volume`, `open-poll-streams-caddy-logs.volume`, `open-poll-streams-db.container`, `open-poll-streams-app.container`, `open-poll-streams-web.container` -> installed to `~/.config/containers/systemd/`.
- **Web server & OS config:** `Caddyfile` -> `~/.config/open-poll-streams/Caddyfile`; `99-open-poll-streams.conf` -> `/etc/sysctl.d/99-open-poll-streams.conf`.
- **Backup units & scripts:** `pg-backup.service`, `pg-backup.timer` -> `~/.config/systemd/user/`; `deploy.sh`, `backup.sh`, `restore.sh` -> `~/.local/bin/`.

## Deploying and rolling back

### Local pre-deploy checks

1. Verify workflow syntax (`actionlint` 1.7.12):
   `podman run --rm -v "$PWD":/repo -w /repo docker.io/rhysd/actionlint:1.7.12` — `not run`
2. Verify Quadlet unit syntax inside the Podman VM (excluding macOS `._` files):
   `COPYFILE_DISABLE=1 tar -C deploy/server -cf - *.pod *.volume *.container | podman machine ssh 'rm -rf /tmp/quadlet-check && mkdir -p /tmp/quadlet-check && tar -C /tmp/quadlet-check -xf - && QUADLET_UNIT_DIRS=/tmp/quadlet-check /usr/libexec/podman/quadlet -dryrun -user'` — `not run`
3. Run the deployment script unit test suite:
   `bash deploy/server/test-deploy.sh` — `ran on 3637a12: 120 passed, 0 failed, 1 skipped (flock(1) absent on macOS)`
4. Run the backup, restore, and unit/Caddyfile consistency suite:
   `bash deploy/server/test-backup.sh` — `ran on 3637a12: passed, 1 skipped (flock(1) absent on macOS)`
5. Run the local end-to-end release smoke test:
   `bash deploy/local/smoke.sh` — `not run`
6. Run the local Caddy proxy trust-model test:
   `bash deploy/server/test-proxy.sh` — `not run`

### One-time server handover (`deploy/server/deploy.sh` header)

As `root` on the server (Podman 5+ with `passt`, systemd, firewall open on `80/tcp`, `443/tcp`, `22/tcp`, and `443/udp` closed):

1. Create the lingering service user and verify subuid/subgid ranges:
   `useradd --create-home --shell /bin/bash poll && loginctl enable-linger poll && grep '^poll:' /etc/subuid /etc/subgid` — `not run`
2. Install both the operator SSH key and the dedicated CI deploy public key into `~poll/.ssh/authorized_keys` (`mode 600` in `mode 700` `~poll/.ssh`) — `not run`
3. Install the unprivileged port sysctl drop-in:
   `install -m 644 deploy/server/99-open-poll-streams.conf /etc/sysctl.d/ && sysctl --system` — `not run`

As `poll` (signed in over SSH so `systemctl --user` has a user manager session):

4. Copy unit files, Caddyfile, backup units, and scripts into `~/.config/containers/systemd/`, `~/.config/open-poll-streams/`, `~/.config/systemd/user/`, and `~/.local/bin/` — `not run`
5. Install and populate `db.env`, `app.env`, `web.env`, and `backup.env` (`install -m 600`), ensuring `POSTGRES_USER`, `POSTGRES_PASSWORD`, and `POSTGRES_DB` in `db.env` match `DATABASE_URL` in `app.env` — `not run`
6. Authenticate to GHCR if the image package is private:
   `podman login ghcr.io` — `not run`
7. Reload systemd and enable nightly backups:
   `systemctl --user daemon-reload && systemctl --user enable --now pg-backup.timer` — `not run`
8. Configure GitHub `production` environment required reviewers, `main`-only deployment branch policy, and secrets (`DEPLOY_HOST`, `DEPLOY_USER`, `DEPLOY_SSH_KEY`, `DEPLOY_HOST_KEY`) — `not run`

### Deploying a release

1. Run GitHub Actions **Image** workflow (`.github/workflows/image.yml`) on `main` and note the pushed `<git_sha>` — `not run`
2. Run GitHub Actions **Deploy** workflow (`.github/workflows/deploy.yml`) with `image_tag=<git_sha>` and approve the `production` environment gate — `not run` (under the hood on the server, `deploy.yml` runs `~/.local/bin/deploy.sh <git_sha>`, which pulls the image, starts `open-poll-streams-db.service`, runs `/app/bin/migrate` in a one-off pod container, tags `:deployed`, resets failed state and restarts `open-poll-streams-app.service`, waits up to `HEALTH_TIMEOUT` (`90` s) for `podman healthcheck run`, verifies running image ID, and records `healthy-tag` / `previous-tag`).
3. On first deploy, seed the configured admin accounts and check health:
   `podman exec open-poll-streams-app bin/create_admins` — `not run`
   `curl -fsS https://<domain>/health` — `not run`

### Rolling back and what cannot be undone

- **Rolling back the app image:** Re-run `.github/workflows/deploy.yml` (or `~/.local/bin/deploy.sh <previous_tag>`) using the earlier healthy SHA tag (printed by `deploy.sh` on failure from `~/.local/state/open-poll-streams/healthy-tag` or `previous-tag`) — `not run`.
- **What cannot be undone by rollback:** `deploy.sh` never runs `Ecto.Migrator` down migrations; schema migrations must stay backward-compatible with the previous release (`expand, then contract`). Restoring an earlier database state via `restore.sh` permanently discards writes after the dump timestamp (`pre-restore-open-poll-streams-<time>.sql.gz` is saved before dropping the DB).

## Operations

- **Start / stop / restart units (`deploy.sh` header):**
  - Stop everything cleanly: `systemctl --user stop open-poll-streams-pod.service` — `not run`
  - Start everything: `systemctl --user start open-poll-streams-pod.service` — `not run`
  - Restart app only: `systemctl --user restart open-poll-streams-app.service` — `not run`
  - Restart Caddy after editing `Caddyfile`: `systemctl --user restart open-poll-streams-web.service` — `not run` (`caddy reload` does not work with `admin off`).
  - **Never** stop the three `.container` units directly to take the site down: stopping all containers causes the pod to exit and `Restart=always` brings all three back within ~1 s.
- **Logs & health:**
  - App / unit logs: `journalctl --user -u open-poll-streams-app.service -n 50` — `not run`
  - Caddy JSON access logs (rolled at `00:00` UTC and `10MiB`, kept `120h` / `30` files): `podman exec open-poll-streams-web tail -n 20 /var/log/caddy/access.log` — `not run`
  - Health probe: `podman healthcheck run open-poll-streams-app` — `not run`
- **Admin CLI (`app/rel/overlays/bin/`):**
  - Add new admins from `ADMIN_EMAILS`: `podman exec open-poll-streams-app bin/create_admins` — `not run`
  - Reset a forgotten password (revokes all sessions): `podman exec open-poll-streams-app bin/reset_admin_password <email>` — `not run`
- **Backup and restore:**
  - Manual backup: `~/.local/bin/backup.sh` (loads `~/.config/open-poll-streams/backup.env` when triggered via `systemctl --user start pg-backup.service`) — `not run`
  - Restore database: `~/.local/bin/restore.sh ~/.local/share/open-poll-streams/backups/open-poll-streams-<time>.sql.gz` — `not run` (takes `deploy.lock`, validates dump in `<db>_restoring` first, stops app, creates `pre-restore-open-poll-streams-<time>.sql.gz` in mode `600`, swaps DBs, migrates with `:deployed`, restarts app, and leaves `pre-restore-*` on disk until copied off and removed manually).

## Security and hardening

- Rootless `poll` user with `net.ipv4.ip_unprivileged_port_start=80` (`99-open-poll-streams.conf`) so ports 80/443 bind without root containers.
- `Network=pasta` over TCP `80`/`443` only; `443/udp` stays closed and Caddy enforces `protocols h1 h2` so client IPs are not lost across unmeasured UDP forwarding.
- Caddy omits `trusted_proxies` (replaces client `X-Forwarded-For`), disables `admin off`, and reads only `web.env` (`SITE_ADDRESS`).
- PostgreSQL listens exclusively on `127.0.0.1` (`listen_addresses=127.0.0.1`) inside the pod.
- `deploy.yml` passes `DEPLOY_HOST_KEY` via `UserKnownHostsFile` with `StrictHostKeyChecking=yes` and `GlobalKnownHostsFile=/dev/null`, removing key files in `if: always()`.

## Troubleshooting

| Symptom | Check | Fix |
|---|---|---|
| `deploy.sh` fails at `podman pull` | Verify commit had a completed `image.yml` run and server `podman login ghcr.io` | Run `image.yml` on the commit first or authenticate `podman login ghcr.io` as `poll`. |
| `deploy.sh` fails at `cannot reach this user's systemd` | Check `loginctl show-user poll -p Linger` and whether `su` was used instead of `ssh poll@...` | Enable `loginctl enable-linger poll` as root and connect via `ssh poll@<host>`. |
| App container fails immediately after deploy | Check `journalctl --user -u open-poll-streams-app.service -n 50` for `runtime.exs` errors | Ensure `DATABASE_URL`, `PHX_HOST`, and a 64+ byte `SECRET_KEY_BASE` are in `app.env` and `db.env` password matches `DATABASE_URL`. |
| LiveView updates fail while POSTing works | Compare browser URL host against `PHX_HOST` in `app.env` and `SITE_ADDRESS` in `web.env` | Set `PHX_HOST` in `app.env` to match the exact public domain (`SITE_ADDRESS`) and restart `open-poll-streams-app.service`. |
| Stopping app/db/web units restarts everything | Check `systemctl --user status open-poll-streams-pod.service` (`Restart=always`) | Stop the pod unit (`systemctl --user stop open-poll-streams-pod.service`) instead of individual containers. |
| Caddy answers `502` | Check `systemctl --user status open-poll-streams-app.service` and `podman healthcheck run open-poll-streams-app` | Inspect app unit logs and verify `open-poll-streams-db.service` is healthy. |
| `backup.sh` exits non-zero complaining of `BACKUP_COPY_COMMAND` | Inspect `~/.config/open-poll-streams/backup.env` | Set `BACKUP_COPY_COMMAND='...'` in `backup.env` (`mode 600`), then test `systemctl --user start pg-backup.service`. |
| `restore.sh` fails midway leaving app stopped | Read the final banner printed by `restore.sh` | Run the printed `restore.sh <pre-restore-safety-dump> --yes` command to restore prior DB state, then `systemctl --user start open-poll-streams-app.service`. |
