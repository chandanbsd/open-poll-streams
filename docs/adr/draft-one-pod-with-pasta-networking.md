# One pod with pasta networking for the three containers

Status: Draft

Date: 2026-11-25

Deciders: the Software Engineer (the decision was taken as a ruling on their behalf by the build's controller; their merge of the stack accepts it)

## Context

This draft was written on 2026-11-25, after the decision, from the build's ledger (`progress.md`, the running log of the build) and its task reports, because the decision was taken as a ruling (a decision taken on the Software Engineer's behalf and recorded as "Ruling: what, why, cost if wrong") and no draft was written at the time. It adds no evidence the records did not hold. The ruling is `Task 14: Ruling (I1)` in the ledger (line 136), with its evidence in the Task 14 report (concern 1, then the fix round 1 sections F1 to F1.5). A later ruling, `Ruling: (I-2) remove HTTP/3` (ledger line 189) with item 5 of the final fix wave report, narrowed it. The ledger lines carry no date. The first ruling lies after commit `d80a2f7` (2026-11-24 22:23, the end of Task 14's first round) and before commit `32d781a` (2026-11-25 01:49), which carries it. The second lies after commit `9336fba` (2026-11-25 03:48) and before commit `0e13a40` (2026-11-25 07:08). The Date line is 2026-11-25, the day of the commits that carry the decision.

**What runs where.** Phase 1 runs on one Vultr server as three containers. A **container** is a program started from a packaged image so that it runs apart from the others. The three are PostgreSQL (the database), the Phoenix release (the app) and Caddy (the web server that ends HTTPS and passes each request on to the app). The spec fixes this shape: "One Vultr server running three Podman containers: the app, PostgreSQL and a web server for HTTPS" (spec 4.4). **Quadlet** is the part of Podman that turns small unit files into systemd services (the programs the server's init system starts and restarts), so the containers start on boot and restart if they stop (spec 4.4). The containers run **rootless**: an ordinary user account on the server starts them (the records call it `poll`), not root.

**What the plan said.** The plan (commit `8f9a805`, 2026-11-23), Task 14, says: "The app and database containers sit on the private network and only the web container publishes ports 80 and 443." A private network here is a Podman user-defined network: a virtual network of its own that the containers join so that they can find each other by name. A **published port** is a port that the server opens and forwards into a container.

**What Task 14 found.** Task 14 built it that way (commit `330ffa2`, 2026-11-24 22:23) and measured what the app would see. **X-Forwarded-For** is an HTTP header that a web server in front of an app adds to each request, naming the address the request came from. Caddy writes it and the app reads it. The app allows 5 admin sign-in attempts per minute per address (plan, Global Constraints: "5 admin sign-in attempts per minute per IP"; spec 5.5: "Rate limiting on the sign-in form exists so that guessing passwords is slow"). If every visitor reaches the app with the same address, that limit counts all visitors together. The Task 14 report, concern 1, measured exactly that on rootless Podman (Podman 6.1.4 in the Podman machine, the small Linux virtual machine in which Podman runs on the developer's Mac):

> - Container on a user-defined bridge network (the binding design), published port, request from the Mac through `127.0.0.1`: Caddy sees `10.89.1.2`, which is the container's own IP.
> - The same container, request from inside the VM to its network address `192.168.127.2`: still `10.89.1.2`.
> - Container on the default `podman` network: sees `10.88.0.2`, its own IP again.
> - Pod with `--network pasta` and a published port, request from the Mac: sees `192.168.127.1`, the real peer as the VM sees it. Request from the VM to its own address: `169.254.1.2`, pasta's address for host-local sources (a single container with `--network pasta` gave the same `169.254.1.2` from the VM).
> - The real units, run rootless in the VM (section 6): the access log shows `remote_ip` equal to the web container's own IP (`10.89.1.5`) for requests from `127.0.0.1` and from `192.168.127.2`.
>
> Consequence for the app: Caddy replaces `X-Forwarded-For` correctly (proved by `test-proxy.sh`), but with the value "Caddy's own address" for every visitor. The sign-in limit (5 per minute per address, a Global Constraint) therefore counts all visitors together: anyone can lock the admins out of sign-in by spending five attempts a minute.

**What the decision covers.** A **pod** is a group of containers that share one network space, meaning the same addresses and ports, so they reach each other on `127.0.0.1`, the machine's own loopback address. **pasta** is the helper program that rootless Podman uses to connect that network space to the machine's network (`podman info` in the report says `rootlessNetworkCmd: pasta`). The decision is where the three containers run (separate network spaces or one pod), how a visitor's address reaches the app, which ports face the internet, and, after the second ruling, whether HTTP/3 is served. **HTTP/3** is the newest version of the web protocol; it travels over UDP port 443 (UDP is a connection type other than TCP) and not over TCP.

## Decision drivers

The records do not rank the drivers. The order below follows the order in which the ruling argues them.

1. Each visitor keeps their own address up to the app, so the sign-in limit counts per visitor and not for everyone together. (Plan Global Constraints; spec 5.5; the ruling: "the spec's purpose wins".)
2. The shape the spec fixes stays: one server, three Podman containers under Quadlet. (Spec 4.4 and 5.7; the ruling: "the spec fixes only 'three Podman containers under Quadlet'".)
3. Only the web server's ports reach the outside. Spec 5.7's diagram caption says: "Browsers only ever reach the web server container, and the one thing to notice is that the database is reachable only from the app." The ruling asks for an outside probe of ports 4000 and 5432 to show they are refused.
4. The local checks and the production Caddyfile stay as they are. (The ruling: "the production Caddyfile is still used unmodified ... smoke.sh behaviour must not change", and no app-code change in the task.)
5. Added by the later ruling: no other path a visitor can take may bring the lockout back. That ruling names HTTP/3 over UDP.

## Options

### Option 1: The private user-defined network (the plan)

The three containers join one Quadlet network, `open-poll-streams`, and find each other by container name. Only the web container publishes ports (80, 443 and, as first built, 443/udp). The first build's web unit says why this loses the address: on a user-defined network rootless Podman serves a published port through a userspace proxy (a helper program that copies traffic from the port into the container), "and Caddy then sees every connection as coming from its own address on this network".

```mermaid
flowchart LR
    V["Visitor"] --> P["Published port 80 or 443"]
    P --> X["Userspace proxy of rootless Podman"]
    X --> C["Caddy on the private network<br/>sees its own address, 10.89.1.2 in the measurement"]
    C -->|"X-Forwarded-For: Caddy's own address"| A["App: one sign-in limit for everyone"]
    A --> D["PostgreSQL"]
```
*On the plan's network the visitor's address is lost at the published port, and the one thing to notice is that the app is told the same address for every visitor.*

- **Pros:** It is what the plan says. The containers sit on separate network addresses: the ruling lists "no network isolation between them" as a cost of the pod, which this option does not have. The access log "holds no visitor addresses (privacy-positive, forensics-negative)", in the report's words.
- **Cons:** The sign-in limit counts all visitors together: "anyone can lock the admins out of sign-in by spending five attempts a minute." The Task 14 review (opus) recorded it as Important: "per-IP sign-in limit is global in production (rootless bridge network + published ports: Caddy sees its own IP; plan-mandated topology ...)".
- **Evidence:** The measurements quoted in Context (`10.89.1.2`, `10.88.0.2`, `10.89.1.5`). The first build passed `test-backup.sh` (37 PASS), `test-proxy.sh` (14 PASS) and `smoke.sh`; the Quadlet generator's dry run exited 0 with 7 units; the real units ran rootless in the machine, with `podman port` empty for the database and app units and `127.0.0.1:4000` unreachable from the host (report sections 3, 5 and 6). `test-proxy.sh` "cannot prove address preservation" on this network. Under the network variant, killing the database container made the app unit go `deactivating` for about 12 s and then `failed`; the app came back by itself once the database was healthy again (report, concern 3).

### Option 2: One pod with `Network=pasta` (chosen)

One Quadlet `.pod` file, `open-poll-streams.pod`, holds the database, app and web containers. It sets `Network=pasta` and publishes the ports; the containers set no network or ports of their own. pasta forwards each published port into the pod and keeps the address the connection came from. Inside the pod the containers reach each other on `127.0.0.1`: Caddy proxies to the app on `127.0.0.1:4000`, and the app reaches PostgreSQL on `127.0.0.1:5432`. As first ruled, the pod also published `443:443/udp`; the later ruling removed that line (see Decision).

```mermaid
flowchart LR
    V["Visitor"] --> N["pasta forwards ports 80 and 443<br/>and keeps the visitor's address"]
    subgraph POD["One pod: one shared network space"]
        C["Caddy"] -->|"127.0.0.1:4000"| A["App"]
        A -->|"127.0.0.1:5432"| D["PostgreSQL"]
    end
    N --> C
```
*In the pod, pasta hands Caddy the visitor's own address, and the one thing to notice is that the three containers now share one network space.*

- **Pros:** In the machine the address survives: from the Mac, six sign-ins gave " 302 302 302 302 302 429" with `remote_ip=client_ip=192.168.127.1`, while two sign-ins made on the machine itself, from another address, were counted apart (limiter keys `192.168.127.1 hits=6` and `192.168.127.2 hits=2`). Nothing reaches the app or the database from outside the pod: ports 4000, 5432 and 2019 were refused from `192.168.127.2` and from loopback with the pod running. The local stack keeps `compose.yaml` byte-identical to before the task, `smoke.sh` is untouched and the Caddyfile is used unmodified. After a database kill under the pod, systemd stopped the app in 0.2 s (journal: "app Stopping" at 01:43:12.30, "app Stopped" at 01:43:12.52) and started it again when the database was healthy; the report says that under the network variant the stop "had taken about 12 s; here it was quick".
- **Cons:** The three containers share one network space: the ruling's cost is "no network isolation between them, only the pod's ports reach out". Caddy's admin API (its control interface) had to be turned off with `admin off`, because the app and the database could otherwise reach it; the cost the ruling names is that `caddy reload` no longer works and a Caddyfile change needs a unit restart. The app still listens on every address of the pod ("by ruling"), so the pod's published ports are the only guard. Starting the database unit now starts the whole pod: on a first deploy the app unit tried to start before its image existed ("three `image not known` failures in 0.6 s"), so `deploy.sh` runs `systemctl --user reset-failed` before it restarts the app. Stopping the unit of one container may restart the stack (finding N2): "NOT MEASURED and no doc tells operators". The spec 5.7 caption quoted under driver 3 says the database is reachable only from the app; in the pod, Caddy shares the loopback with PostgreSQL.
- **Evidence:** The report's fix round 1: `test-backup.sh` 47 PASS (run twice), `test-proxy.sh` 16 PASS, `smoke.sh` 32 PASS, the Quadlet dry run exit 0, mutation checks that fail as intended, and the real pod units run rootless in the machine (F1.1 to F1.5). The scoped re-review (opus) found: "I1 ADDRESSED (all sub-requirements ...)". Limits stated in F4: "the address a remote visitor gets (the machine's gvproxy only imitates one); an external port probe from another host ... the OS and Podman version of the Vultr server (Podman 5 with passt is assumed; pasta's behaviour with another version was not measured)". The same fix round measured that killing the pod's infra container made systemd restart the pod and all three containers within about 1 s, which is why the pod has `Restart=always`.

### Option 3: Caddy on host networking

The Task 14 report names it in one clause: "put Caddy on `Network=host` and publish the app on `127.0.0.1:4000` only."

```mermaid
flowchart LR
    V["Visitor"] --> C["Caddy on the host's own network<br/>Network=host"]
    C -->|"127.0.0.1:4000"| A["App, published on 127.0.0.1 only"]
```
*Option 3 as the records name it, and the one thing to notice is that the arrows show intent only: nothing about it was measured.*

- **Pros:** No evidence was gathered for this.
- **Cons:** No evidence was gathered for this.
- **Evidence:** No evidence was gathered for this. The records hold the clause above and no probe, test or reasoning about it.

### Option 4: Keep the private network and accept the global limit for the pilot

The same setup as Option 1, kept on purpose. The report names it: "accept the global limit for the pilot".

```mermaid
flowchart LR
    A1["Anyone makes five sign-in attempts in a minute"] --> C["Caddy passes its own address for all of them"]
    C --> L["The app counts them as one address"]
    L --> R["Admins who sign in that minute are locked out"]
```
*Accepting the limit keeps Option 1's setup, and the one thing to notice is that the lockout it accepts is open to anyone.*

- **Pros:** No evidence was gathered for this. The records name the option in one clause and weigh nothing for it.
- **Cons:** The lockout of Option 1: "anyone can lock the admins out of sign-in by spending five attempts a minute."
- **Evidence:** The Option 1 measurements apply unchanged. No evidence was gathered for how large the pilot would be or for what an attacker could do beyond that sentence.

### Option 5: Do nothing

Leave the plan's private network as it was first built (commit `330ffa2`) and act on nothing. In what runs, this is Option 1 and Option 4. The records separate them only by intent: Option 4 would be a decision taken knowingly, and this option is the state before the finding was acted on.

```mermaid
flowchart LR
    U["Units as built first, commit 330ffa2"] --> F["Finding reported as concern 1"]
    F --> N["No change is made"]
    N --> S["Sign-in limit stays one limit for everyone"]
```
*Doing nothing leaves the first build in place, and the one thing to notice is that the finding was already on record when it would have been left.*

- **Pros:** The first build needs no further work. No other pro was recorded.
- **Cons:** The Option 1 cons, and the review's Important finding stays open.
- **Evidence:** The Option 1 evidence applies unchanged.

## Comparison

| Option | 1. Limit per visitor | 2. Spec shape (three containers, Quadlet) | 3. Only web ports reach outside | 4. Local checks and Caddyfile unchanged | 5. No other path (HTTP/3) |
|---|---|---|---|---|---|
| Option 1: Private network (the plan) | No: Caddy saw its own address (`10.89.1.2`) for every request | Yes: dry run exit 0, real units run rootless | Yes in the machine: `podman port` empty, `127.0.0.1:4000` unreachable from the host | The first build added a `proxy` profile and a network alias to the local compose file (report section 2) | No evidence was gathered for UDP; the first build also published 443/udp |
| Option 2: One pod with pasta (chosen) | Yes for TCP, measured in the machine (sixth sign-in got 429) | Yes: dry run exit 0, real pod units run rootless | Yes in the machine: 4000, 5432 and 2019 refused; no probe from another host | Yes: `compose.yaml` byte-identical, `smoke.sh` untouched, Caddyfile unmodified | TCP only after the second ruling; UDP unmeasured |
| Option 3: Caddy on host networking | No evidence was gathered for this | No evidence was gathered for this | No evidence was gathered for this | No evidence was gathered for this | No evidence was gathered for this |
| Option 4: Accept the global limit | No: accepted on purpose | As Option 1 | As Option 1 | As Option 1 | As Option 1 |
| Option 5: Do nothing | No | As Option 1 | As Option 1 | As Option 1 | As Option 1 |

## Decision

One Quadlet pod with `Network=pasta` holds the database, app and web containers (Option 2). The ruling, copied from the ledger (line 136):

> Task 14: Ruling (I1): topology — the spec fixes only 'three Podman containers under Quadlet' and says sign-in rate limiting exists so password guessing is slow; the plan's sentence 'app and database containers sit on the private network' is plan-mandated and defeats the plan's own limit (5/min/IP), so the spec's purpose wins. Adopt ONE Quadlet .pod with Network=pasta holding db, app and web; PublishPort 80:80, 443:443, 443:443/udp on the .pod only; containers drop Network=/PublishPort and gain Pod=; Caddy upstream and DATABASE_URL host become 127.0.0.1; deploy.sh migrates with --pod; db gets -c listen_addresses=127.0.0.1; Caddyfile gets 'admin off' (shared namespace would let app/db reach Caddy's admin API; cost: caddy reload no longer works, a Caddyfile change needs a unit restart); app is NOT bound to loopback only (generated runtime.exs binds all interfaces and the local compose publishes the app port; no app-code change in this task); instead the fix report must show an external probe from the machine's network address to 4000 and 5432 being refused with the pod running. Local test parity: the production Caddyfile is still used unmodified (an env default is allowed, a fork is not); smoke.sh behaviour must not change. Cost if wrong: db/app/web share one network namespace (no network isolation between them, only the pod's ports reach out); pasta behaviour measured only on the Podman 6.1.4 machine, not on the real Vultr server.

Why it beats the others, as the ruling gives it: the plan's own sentence defeats the plan's own sign-in limit, and the spec's purpose, slow password guessing, wins over the plan's sentence. The records do not say why Option 3 and Option 4 were set aside: the ruling and the review go from the finding straight to the pod. The report ("Proposed fix") and the review ("fix = one Quadlet .pod with Network=pasta") both proposed the pod.

**The later ruling: no HTTP/3.** The pod as first ruled published `443:443/udp`, and Caddy advertised HTTP/3 through an `Alt-Svc` header (a response header that tells browsers a server also speaks another protocol, so they switch to it). The final whole-branch review (opus) found it Important: "(I-2) HTTP/3 (443/udp published, Caddy advertises Alt-Svc h3) may undo the per-IP sign-in limit: address preservation measured for TCP only". The controller ruled (ledger line 189):

> Ruling: (I-2) remove HTTP/3: delete PublishPort=443:443/udp from the pod, add 'servers { protocols h1 h2 }' to the Caddyfile global options, update the static port check in test-backup.sh and the 443/udp text in deploy.sh's header and deploy/AGENTS.md; UDP address preservation through pasta is unmeasured and a wrong answer re-creates the lockout the pod ruling removed; cost if wrong: no HTTP/3 (negligible for a polling page; websockets run on h1/h2).

- **Evidence (HTTP/3):** Unmeasured. The address preservation was measured for TCP only: the Task 14 report lists "HTTP/3 (UDP) address preservation through pasta not measured" among the points left out of scope, and the final fix wave report says "that pasta keeps the address for UDP stays unmeasured, which is why it is off". What was measured is that the pinned Caddy without the `servers` block answered with `alt-svc: h3=":443"; ma=2592000`, and with `servers { protocols h1 h2 }` sent no `alt-svc` header and still served HTTP/1.1. For the ruling's cost claim, "negligible for a polling page; websockets run on h1/h2", no evidence was gathered: the records hold no measurement of what HTTP/3 would have given.

## Consequences

**Easier.** The app's sign-in limit counts per address, and the address the app counts under is the one Caddy logged as `remote_ip` (checked in `test-proxy.sh` and in the machine run). The local compose stack and `smoke.sh` stay as they were.

**Harder.** The three containers share one network space ("no network isolation between them"). The Caddyfile's own comment gives the case it closes: the app and the database "could reach it and reconfigure Caddy", so Caddy's admin API is off. PostgreSQL is started with `-c listen_addresses=127.0.0.1`. A Caddyfile change needs a unit restart because `caddy reload` no longer works. A first deploy starts the app unit before its image exists, which `deploy.sh` now absorbs with `reset-failed`. Stopping one container's unit may restart the stack and nothing tells operators how to stop it (N2, not measured). There is no HTTP/3. The access log now holds the visitors' own addresses: the machine run reads `remote_ip` from Caddy's access log. How long they are kept was settled in a separate ruling (Task 14, I2), which this draft does not cover.

**Risks.** Everything was measured in the Podman machine with Podman 6.1.4. The records list as unverified: the address a remote visitor gets, an external port probe from another host, the real server's Podman and passt versions, boot ordering after a reboot, and the sysctl setting that lets a rootless user bind ports 80 and 443 (the machine run used ports 18080 and 18443).

```mermaid
flowchart LR
    D["Decision: one pod, Network=pasta,<br/>ports 80 and 443 over TCP only"]
    D --> E1["Easier: Caddy logs and forwards<br/>the visitor's own address"]
    E1 --> E2["The sign-in limit counts per address"]
    D --> H1["Harder: three containers share one network space"]
    H1 --> H2["Caddy admin off, database on 127.0.0.1,<br/>app reachable by Caddy and the database"]
    D --> H3["Harder: no HTTP/3"]
```
*The decision buys a per-address sign-in limit and pays with a shared network space and no HTTP/3, and the one thing to notice is that the benefit rests on measurements made for TCP in one machine only.*

## Revisit when

Signals the records or the spec mention:

- The real server behaves differently from the Podman machine. The ruling's cost says "pasta behaviour measured only on the Podman 6.1.4 machine, not on the real Vultr server", and the Task 14 report assumes "Podman 5 with passt" there.
- Address preservation through pasta is measured for UDP. That measurement is what the removal of HTTP/3 waits for.
- The database and the app move to separate servers. Spec 4.4 says "The app is built so the database and the app can move apart later", and the pod puts both on `127.0.0.1`. The records do not link the two.
- Finding N2 is measured. The ledger records how stopping one unit of the pod behaves as "NOT MEASURED".

Plausible from the records, and not recorded at the time:

- The need to change the Caddyfile often, since each change needs a unit restart.

## Links

- PRs: no PR yet.
- Course chapters: none yet.
- Superseded ADRs: none.
- Commits that carry the decision on branch `phase-1-build`:
  - `330ffa2` build(deploy): add the Quadlet units, web server config, backups and deploy script (the network as first built)
  - `d80a2f7` test(deploy): check the proxy trust model through a real Caddy
  - `32d781a` fix(deploy): run the three containers in one pod so Caddy sees each visitor's address
  - `0e13a40` fix(deploy): drop HTTP/3 so every visitor keeps their address
  - `a0ede4e` docs(web): state the X-Forwarded-For trust model in the endpoint comment
- The plan sentence being replaced: commit `8f9a805` (2026-11-23), Task 14, "Interfaces".
- Records (local, git-ignored, quoted above): `.superpowers/sdd/2026-11-23-open-poll-streams-phase-1/task-14-report.md` (concern 1; fix round 1, F1 to F4), `progress.md` (the lines `Task 14: Ruling (I1)`, `Task 14: review (opus)`, `Final review Important`, `Ruling: (I-2) remove HTTP/3`), `final-fix-wave-report.md` (item 5, section 4 on `alt-svc`, section 8).
- The spec: `docs/superpowers/specs/2026-11-23-open-poll-streams-phase-1-design.md`, sections 4.4, 5.5 and 5.7.
