# OpenPollStreams

Single-tenant, real-time polling web application built with Elixir, Phoenix, LiveView, and PostgreSQL, deployed in rootless Podman containers behind Caddy.

For the full project documentation, start at [baseline/docs/README.md](baseline/docs/README.md):

- [Architecture](baseline/docs/architecture/README.md) — components, data model, trust boundaries, and key flows
- [Features](baseline/docs/features/README.md) — roles, administrator workflows, and voter experience
- [Course](baseline/docs/course/README.md) — outcome-based walkthroughs of the codebase
- [Deployment](baseline/docs/deploy/README.md) — Podman/Quadlet topology, CI/CD, backups, and restores
- [Reference](baseline/docs/reference/file-map.md) — folder map and [glossary](baseline/docs/reference/glossary.md)

## Contributing

### 1. Prerequisites

Elixir and PostgreSQL run inside Podman containers via `deploy/dev/mix.sh` and `deploy/dev/compose.yaml`, so you do not need Elixir installed on the host.

- **Git** and **GitHub CLI (`gh` + `gh stack`)** for stacked pull requests
- **Podman** with `podman compose` (`docker-compose` provider; on macOS, `podman machine init --cpus 4 --memory 8192 && podman machine start`)
- **Python 3** (for `baseline/check.py` and `deploy/server/test-backup.sh`)
- **Mermaid CLI (`mmdc`)** *(optional)* for rendering Mermaid blocks locally (`npm install --global @mermaid-js/mermaid-cli@12`)

### 2. Set up and run tests locally

Clone the repository and verify the containerized toolchain and PostgreSQL database:

```bash
git clone git@github.com:chandanbsd/open-poll-streams.git && cd open-poll-streams
bash deploy/dev/check.sh
```

Run the Phoenix formatting, compilation, and test checks (identical to `.github/workflows/ci.yml`):

```bash
deploy/dev/mix.sh deps.get --check-locked
deploy/dev/mix.sh format --check-formatted
deploy/dev/mix.sh compile --warnings-as-errors
deploy/dev/mix.sh test
```

Or run the combined precommit alias (`compile --warnings-as-errors`, `deps.unlock --unused`, `format`, `test`):

```bash
deploy/dev/mix.sh precommit
```

Run the deployment, backup/restore, and load-test helper checks when touching `deploy/` or `.github/`:

```bash
bash deploy/server/test-deploy.sh
bash deploy/server/test-backup.sh
bash deploy/loadtest/test-cpu.sh
bash deploy/local/smoke.sh
bash deploy/server/test-proxy.sh
```

Validate baseline documentation, links, and Mermaid diagrams:

```bash
python3 baseline/check.py
```

### 3. Run the application locally

To start the Phoenix development server with port `4000` exposed on loopback:

```bash
podman compose --env-file deploy/dev/versions.env -f deploy/dev/compose.yaml \
  run --rm -p 127.0.0.1:4000:4000 mix phx.server
```

To build and test the production release container locally, use [deploy/local/smoke.sh](deploy/local/smoke.sh) or [deploy/local/compose.yaml](deploy/local/compose.yaml). See [baseline/docs/README.md](baseline/docs/README.md) for configuration variables and troubleshooting.

### 4. Project conventions and workflow

- **Baseline steering:** Before modifying code, read [AGENTS.md](AGENTS.md), [baseline/baseline.md](baseline/baseline.md), [baseline/adr/](baseline/adr/), and [baseline/standards/](baseline/standards/).
- **File header comments:** Every source file in `app/`, `deploy/`, and `.github/` that supports comments must start with a one-line plain-English summary ending with a period ([file-header-comments.md](baseline/standards/file-header-comments.md)).
- **Artifact & release workflows:** Only `ci.yml` and `baseline.yml` trigger automatically; `image.yml` and `deploy.yml` run via manual `workflow_dispatch` ([artifact-workflows-by-hand.md](baseline/standards/artifact-workflows-by-hand.md)).
- **Stacked PRs & commit hygiene:** Deliver logical changes as stacked PRs using `gh stack`, keep commits small with conventional prefixes, and never include co-author or generated-by attribution lines.
- **Documentation updates:** Descriptive docs under `baseline/docs/` follow the `baseline-documentation` skill and are verified with `python3 baseline/check.py`.

## Repository layout

```text
open-poll-streams/
├── README.md              Developer overview and contribution guide (this file)
├── AGENTS.md              Repository-wide agent rules and baseline pointer
├── app/                   Elixir/Phoenix application, migrations, ExUnit tests, Containerfile, release scripts
├── baseline/              Baseline v0.4.0 configuration, check.py, ADRs, standards, docs/, and flags/
├── deploy/                Podman Compose dev/local stacks, loadtest tooling, and production server scripts/units
├── docs/superpowers/      Phase 1 design specification and implementation plan
└── .github/workflows/     CI, manual image build, manual SSH deploy, and baseline check workflows
```
