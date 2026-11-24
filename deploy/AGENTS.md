# Deploy

Compose files, Containerfiles, scripts and CI for running the app. Everything runs in Podman containers; nothing is installed on the host.

## Commands

Compose commands use `podman compose` (docker-compose is the provider) with the version file and compose file given explicitly:

- `podman compose --env-file deploy/dev/versions.env -f deploy/dev/compose.yaml up -d --wait db` starts the dev database and waits until it is healthy.
- The same command with `down` stops it and keeps the data in the `db-data` volume; with `down -v` it also deletes the data.
- `deploy/dev/mix.sh <mix args>` runs mix in the `mix` service (profile `tools`) with `app/` mounted at `/work`.
- `deploy/dev/check.sh` brings the database up and requires that mix and the database both answer; it exits 0 only then.

Set `PODMAN_COMPOSE_WARNING_LOGS=false` to silence the provider warning (the scripts already do).

## Layout

- `dev/compose.yaml` has the `db` and `mix` services and the named volumes `db-data`, `hex-cache` and `mix-cache`.
- `dev/versions.env` holds the Elixir, OTP, Debian and PostgreSQL versions, with the evidence for them.
- `dev/mix.Containerfile` builds the `mix` image: the hexpm Elixir image plus git.
- `dev/mix.sh` and `dev/check.sh` are the wrappers above.
- `.github/workflows/` (at the repository root) holds the CI workflows.
