# Start every run that stores an artifact or makes a release by hand

## End result
Every GitHub Actions workflow in `.github/workflows/` that builds a stored artifact (such as a container image) or performs a release uses `workflow_dispatch` with no automatic triggers, and deployments require environment reviewers. Workflows that only validate, lint, compile, test, or audit keep automatic pull-request or push triggers.

## Snippets
```yaml
# Artifact or release workflow (e.g., .github/workflows/image.yml)
on:
  workflow_dispatch:

# Check-only workflow (e.g., .github/workflows/ci.yml)
on:
  pull_request:
  workflow_dispatch:
```

## Exceptions
Check-only workflows (formatting, compilation, tests, dependency audit, baseline checks) run automatically without storing artifacts.
