# One pod with pasta networking for the three containers

## Decision
Run the PostgreSQL, Phoenix app, and Caddy containers in one rootless Podman Quadlet pod (`open-poll-streams.pod`) with `Network=pasta`, publishing only TCP ports `80` and `443`, with Caddy `admin off` and `servers { protocols h1 h2 }` (no HTTP/3 / `443/udp`), and PostgreSQL bound to `127.0.0.1`.

## Why
On a rootless user-defined bridge network, Podman's userspace proxy rewrites every connection source to the container's own IP, causing the per-IP admin sign-in limit (5 requests per minute) to treat all visitors as one bucket; `Network=pasta` preserves each visitor's IP on TCP (UDP address preservation is unmeasured, so HTTP/3 stays disabled).

## Diagram or snippet
```mermaid
flowchart LR
    V["Visitor (TCP 80/443)"] --> P["pasta forwards ports 80 and 443<br/>with visitor source IP"]
    subgraph POD["open-poll-streams.pod (shared loopback)"]
        W["Caddy (admin off, h1/h2)"] -->|"127.0.0.1:4000"| A["Phoenix release"]
        A -->|"127.0.0.1:5432"| D["PostgreSQL (listen_addresses=127.0.0.1)"]
    end
    P --> W
```
