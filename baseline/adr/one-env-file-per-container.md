# One env file per container

## Decision
Give each container unit its own environment file (`db.env` for PostgreSQL, `app.env` for the Phoenix release and one-off migration containers, and `web.env` holding only `SITE_ADDRESS` for Caddy), with placeholder-only `.example` files committed and real files kept off git on the server.

## Why
The three containers share one pod network namespace, so splitting environment files keeps `SECRET_KEY_BASE`, `DATABASE_URL`, and `POSTGRES_PASSWORD` out of the internet-facing Caddy container's environment (`podman inspect` or crash dumps).

## Diagram or snippet
```mermaid
flowchart LR
    DB["db.env<br/>POSTGRES_USER, POSTGRES_PASSWORD, POSTGRES_DB"] --> DC["open-poll-streams-db"]
    AP["app.env<br/>DATABASE_URL, SECRET_KEY_BASE, PHX_HOST, ADMIN_EMAILS"] --> AC["open-poll-streams-app"]
    WE["web.env<br/>SITE_ADDRESS"] --> WC["open-poll-streams-web (Caddy)"]
```
