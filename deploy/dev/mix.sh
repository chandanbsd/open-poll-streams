#!/usr/bin/env bash
# Runs a Mix task in the Mix container.
cd "$(dirname "${BASH_SOURCE[0]}")/../.." && PODMAN_COMPOSE_WARNING_LOGS=false exec podman compose --env-file deploy/dev/versions.env -f deploy/dev/compose.yaml run --rm mix "$@"
