# Deploy by an SSH command with a pinned host key

## Decision
Deploy from `.github/workflows/deploy.yml` (manual `workflow_dispatch` gated by the `production` GitHub environment) over SSH using `StrictHostKeyChecking=yes`, `BatchMode=yes`, and a pinned `DEPLOY_HOST_KEY` secret to run `~/.local/bin/deploy.sh <image_tag>`, with no `AutoUpdate` on any Quadlet unit.

## Why
Using `StrictHostKeyChecking=accept-new` on an ephemeral CI runner verifies nothing on first connection, whereas pinning `DEPLOY_HOST_KEY` verifies the server before running `deploy.sh`, and passing an earlier tag rolls back via the same gated workflow.

## Diagram or snippet
```mermaid
flowchart LR
    G["production environment<br/>required reviewers"] --> W["deploy.yml validates image_tag"]
    W -->|"ssh StrictHostKeyChecking=yes<br/>known_hosts from DEPLOY_HOST_KEY"| S["Server runs deploy.sh <tag>"]
    S --> M["Pull image, migrate, retag :deployed,<br/>restart app unit, wait /health"]
```
