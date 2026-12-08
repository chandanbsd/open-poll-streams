# Image builds run by hand, not on every merge

## Decision
Trigger `.github/workflows/image.yml` only via `workflow_dispatch` so container images are built and pushed to GHCR (`ghcr.io/chandanbsd/open-poll-streams:<sha>` and `:main` on `main`) only when started manually, leaving check-only workflows (`ci.yml`, `baseline.yml`) automatic.

## Why
Storing an image for every merge accumulates unrequested artifacts; manual dispatch builds only commits someone intends to deploy or inspect while `deploy.yml` stays a separate manual release step.

## Diagram or snippet
```mermaid
flowchart LR
    M["Merge to main"] --> C["ci.yml checks only (no artifact)"]
    P["Manual workflow_dispatch on chosen ref"] --> B["image.yml builds and pushes SHA tag"]
    B --> D["deploy.yml deploys chosen SHA tag"]
```
