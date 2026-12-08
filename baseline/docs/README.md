# OpenPollStreams
covers: the whole repository, how to run it and where things are

## What this is

`open-poll-streams` is a single-tenant, real-time polling web application built with Elixir, Phoenix, LiveView, and PostgreSQL, deployed in rootless Podman containers behind Caddy. Seeded administrators post polls with 2 to 20 options and configurable visibility rules, while anonymous visitors answer over standard HTML forms without signing in and watch live results update at most about once per second over WebSockets.

```mermaid
flowchart LR
    V["Anonymous Visitors"] -->|"HTTPS / WS"| C["Caddy (Web Proxy)"]
    A["Administrators"] -->|"HTTPS / WS"| C
    C -->|"127.0.0.1:4000"| P["Phoenix LiveView Release"]
    P -->|"127.0.0.1:5432"| D[("PostgreSQL 19.0")]
    OP["Operator / CI"] -->|"SSH + deploy.sh / Release CLI"| P
```

## Prerequisites

Elixir and PostgreSQL do **not** need to be installed directly on the host machine: development and tests run inside Podman containers via `deploy/dev/mix.sh` and `deploy/dev/compose.yaml`.

| Tool | Purpose | How to install | Checked version |
|---|---|---|---|
| **Git** | Clone repository and manage branches | OS package manager (`brew install git` / `apt install git`) | System `git` |
| **Podman + `podman compose`** | Run dev database, Elixir container, local release stack, and server containers | macOS: `brew install podman docker-compose` then `podman machine init --cpus 4 --memory 8192 && podman machine start`; Linux: distro Podman 5+ + `passt` | `podman version 6.1.4` (`4 CPUs`, `8 GiB` VM) |
| **Containerized Elixir / OTP / Postgres / Caddy** | Application runtime, database, and proxy | Pulled automatically by Podman from `deploy/dev/versions.env` | Elixir `1.20.5`, OTP `29` (`29.1.3`), PostgreSQL `19.0`, Caddy `2.11.9` |
| **Python 3** | Run `baseline/check.py` and TTY prompt checks in `test-backup.sh` | OS package manager (`python3`) | `Python 3.9.6` |
| **Mermaid CLI (`mmdc`)** *(optional)* | Render Mermaid diagrams in `baseline/check.py` | `npm install --global @mermaid-js/mermaid-cli@12` | `12.2.0` |

## Get it running

1. **Clone the repository and enter it:**
   ```bash
   git clone git@github.com:chandanbsd/open-poll-streams.git && cd open-poll-streams
   ```
   `not run` (already inside checked-out working tree at `3637a12`)

2. **Start the dev PostgreSQL container and verify Mix + DB connectivity:**
   ```bash
   bash deploy/dev/check.sh
   ```
   `ran on 3637a12: exited 0 (ok: elixir, ok: db)`

3. **Run formatting, compiler warning checks, and the Elixir test suite:**
   ```bash
   deploy/dev/mix.sh format --check-formatted
   deploy/dev/mix.sh compile --warnings-as-errors
   deploy/dev/mix.sh test
   ```
   `ran on 3637a12: format --check-formatted exited 0; compile --warnings-as-errors exited 0; test finished in 18.3s with 419 passed`

4. **Run the deployment, backup/restore, and CPU helper test suites:**
   ```bash
   bash deploy/server/test-deploy.sh
   bash deploy/server/test-backup.sh
   bash deploy/loadtest/test-cpu.sh
   ```
   `ran on 3637a12: test-deploy.sh 120 passed, 0 failed, 1 skipped (flock absent on macOS); test-backup.sh passed, 1 skipped (flock absent on macOS); test-cpu.sh 17 passed`

5. **Run the local release smoke test or start the dev Phoenix server:**
   ```bash
   bash deploy/local/smoke.sh
   ```
   `not run` (builds `app/Containerfile` and runs end-to-end HTTP checks on `http://127.0.0.1:4000`)

   Or run the dev Phoenix server interactively (note: `deploy/dev/compose.yaml` only starts `db` and ephemeral `mix` tasks without publishing port `4000`; publish port `4000` in a compose run or run the local release stack for browser access):
   ```bash
   podman compose --env-file deploy/dev/versions.env -f deploy/dev/compose.yaml run --rm -p 127.0.0.1:4000:4000 mix phx.server
   ```
   `not run`

6. **Validate documentation links and Mermaid diagrams:**
   ```bash
   python3 baseline/check.py
   ```
   `ran on 3637a12 (with baseline docs added): 0 errors, 1 notice (rendered 25 block(s) with mmdc)`

## Repo map

Start with [Architecture](architecture/README.md), [Features](features/README.md), [Course](course/README.md), [Deployment](deploy/README.md), [Glossary](reference/glossary.md), and the full [File map](reference/file-map.md).

```text
open-poll-streams/
├── README.md              Developer entry point, local setup, test commands, and baseline docs links
├── AGENTS.md              Repository-wide agent rules and baseline steering pointer
├── app/                   Phoenix application, Ecto schemas/migrations, tests, Containerfile, release scripts
├── baseline/              Baseline v0.4.0 configuration, check.py, ADRs, standards, docs/, and flags/
├── deploy/                Podman Compose dev/local stacks, loadtest runner/results, and production Quadlet/Caddy/backup scripts
├── docs/superpowers/      Design specification and implementation plan produced by superpowers skills
├── .github/workflows/     CI, manual image build, manual SSH deploy, and baseline check workflows
├── .agents/skills/        Installed baseline skills (baseline-begin, brainstorm, design-system, documentation, init, refactor)
└── .claude/skills/        Symlinks to .agents/skills/
```

## Configuration

For local development (`app/config/dev.exs`, `app/config/test.exs`, `deploy/dev/compose.yaml`), defaults work out of the box with `DB_HOST=db` inside the container (`localhost` on host). Production (`app/config/runtime.exs`, `deploy/server/*.env.example`) fails closed without required environment variables:

| Name | Purpose | Default | Where set | Secret? |
|---|---|---|---|---|
| `DB_HOST` | PostgreSQL hostname in dev/test | `localhost` (`db` in `deploy/dev/compose.yaml`) | Shell / `deploy/dev/compose.yaml` | No |
| `POSTGRES_USER` | Production database user | None (`open_poll_streams` in example) | `deploy/server/db.env` | No |
| `POSTGRES_PASSWORD` | Production database password (must match `DATABASE_URL`) | None | `deploy/server/db.env` | Yes |
| `POSTGRES_DB` | Production database name (must match `DATABASE_URL`) | None (`open_poll_streams_prod` in example) | `deploy/server/db.env` | No |
| `DATABASE_URL` | Production Ecto PostgreSQL URI (`127.0.0.1`) | None (required in `:prod`) | `deploy/server/app.env` | Yes |
| `SECRET_KEY_BASE` | Cookie signing/encryption key (`>= 64` bytes) | Dev/test literals; required in `:prod` | `deploy/server/app.env` / `SMOKE` | Yes |
| `PHX_HOST` | Public domain for URLs & WebSocket `check_origin` | `localhost` in dev; required in `:prod` | `deploy/server/app.env` | No |
| `ADMIN_EMAILS` | Comma-separated emails seeded by `bin/create_admins` | `""` | `deploy/server/app.env` | No |
| `SITE_ADDRESS` | Public domain served by Caddy | None (`poll.example.com` in example) | `deploy/server/web.env` | No |
| `BACKUP_COPY_COMMAND` | Off-server copy command receiving dump path as `$1` | None (required by `backup.sh`) | `deploy/server/backup.env` | Operational |
| `LOADTEST_ALLOW_HOSTED` | Safety unlock for non-local `mix poll.loadtest` targets | Unset (refused) | Shell only (engineer-set) | No |

## Troubleshooting

| Symptom | Check | Fix |
|---|---|---|
| `podman compose` cannot reach VM or daemon | Run `podman machine list` | Start Podman machine (`podman machine start`) on macOS or verify rootless socket on Linux. |
| `deploy/dev/mix.sh test` fails connecting to `db` | Run `bash deploy/dev/check.sh` | Ensure `open-poll-streams-dev-db-1` is healthy; restart with `podman compose --env-file deploy/dev/versions.env -f deploy/dev/compose.yaml up -d --wait db`. |
| `mix deps.get` or Hex errors on first container run | Inspect `deploy/dev/mix.sh deps.get` output | Ensure internet access on first run so Hex/rebar download into `hex-cache` / `mix-cache` volumes. |
| `deploy/loadtest/run.sh` refuses to start (`only X MiB available`) | Check `podman machine ssh free -m` | Free VM memory or increase Podman machine RAM (`>= 500 MiB` required; 8 GiB needed for 10,000 viewers). |
| `test-deploy.sh` or `test-backup.sh` prints `1 skipped` | Look at the `SKIP` line | Expected on macOS where `flock(1)` is absent; real lock checks pass inside Linux / Podman VM. |
