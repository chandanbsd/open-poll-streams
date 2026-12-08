# File map
covers: what each folder of the repository holds and which document explains it

## Folders
| Path | What it holds | Explained in |
|---|---|---|
| `.agents/skills/` | Baseline skill definitions, references, and migration scripts (`baseline-*`). | — |
| `.claude/skills/` | Symlinks exposing `.agents/skills/` to Claude Code. | — |
| `.github/workflows/` | GitHub Actions definitions (`ci.yml`, `image.yml`, `deploy.yml`, `baseline.yml`). | [Deployment](../deploy/README.md) |
| `app/` | Elixir/Phoenix project root (`mix.exs`, `Containerfile`, formatter/ignore files). | [Architecture](../architecture/README.md) |
| `app/assets/` | CSS (`app.css` Tailwind v4 + daisyUI), JS (`app.js` LiveView socket), and vendored Heroicons/topbar. | [Architecture](../architecture/README.md) |
| `app/config/` | Compile-time and runtime Phoenix/Ecto configuration (`config.exs`, `dev.exs`, `test.exs`, `prod.exs`, `runtime.exs`). | [Deployment](../deploy/README.md) |
| `app/lib/mix/tasks/` | Custom Mix task `poll.loadtest`. | [Load testing a poll](../course/05-load-testing-a-poll.md) |
| `app/lib/open_poll_streams/` | OTP application, Ecto Repo/schemas/contexts (`Accounts`, `Polls`), ETS caches/workers (`PollCache`, `Tally`, `CloseTimer`, `RateLimiter`), `Health`, `Release`, and `LoadTest`. | [Architecture](../architecture/README.md) |
| `app/lib/open_poll_streams_web/` | Phoenix Endpoint, Router, plugs, auth hooks, controllers, LiveViews, layouts, and UI components. | [Architecture](../architecture/README.md) |
| `app/priv/gettext/` | Gettext locale templates (`errors.pot`, `en`). | [Architecture](../architecture/README.md) |
| `app/priv/repo/` | PostgreSQL migrations (`migrations/`) and seed template (`seeds.exs`). | [Architecture](../architecture/README.md) |
| `app/priv/static/` | Static web files (`favicon.ico`, `robots.txt`). | [Architecture](../architecture/README.md) |
| `app/rel/overlays/bin/` | Production release wrapper scripts (`server`, `migrate`, `create_admins`, `reset_admin_password`). | [Deployment](../deploy/README.md) |
| `app/test/` | ExUnit tests mirroring `lib/` plus `support/` case helpers and fixtures. | [Architecture](../architecture/README.md) |
| `baseline/adr/` | Accepted/migrated architecture decision records in baseline v0.4.0 format. | [Architecture](../architecture/README.md) |
| `baseline/docs/` | Baseline documentation families (`architecture/`, `course/`, `features/`, `deploy/`, `reference/`). | [Architecture](../architecture/README.md) |
| `baseline/flags/` | Active documentation flags raised by the baseline documentation pass. | — |
| `baseline/interaction/` | Baseline standing agent interaction rules. | — |
| `baseline/standards/` | Migrated project standards in baseline v0.4.0 format. | — |
| `deploy/dev/` | Development Compose file (`postgres:19.0`, `mix` container), `mix.Containerfile`, `versions.env`, `mix.sh`, and `check.sh`. | [Deployment](../deploy/README.md) |
| `deploy/loadtest/` | Local load-test wrapper (`run.sh`), CPU test (`test-cpu.sh`), and recorded run logs (`results/`). | [Load testing a poll](../course/05-load-testing-a-poll.md) |
| `deploy/local/` | Local release Compose stack (`compose.yaml`, `compose.proxy.yaml`) and `smoke.sh`. | [Deployment](../deploy/README.md) |
| `deploy/server/` | Production Quadlet units, `Caddyfile`, sysctl drop-in, `.env.example` templates, backup/restore/deploy scripts, and unit/proxy/backup tests. | [Deployment](../deploy/README.md) |
| `docs/superpowers/` | Phase 1 design specification and implementation plan produced by superpowers skills. | — |
