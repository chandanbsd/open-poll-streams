# One env file per container

Status: Draft

Date: 2026-11-25

Deciders: the Software Engineer (the decision was taken as a ruling on their behalf by the build's controller; their merge of the stack accepts it)

## Context

This draft was written on 2026-11-25, after the decision, from the build's ledger (`progress.md`, the running log of the build) and its task reports, because the decision was taken as a ruling (a decision taken on the Software Engineer's behalf and recorded as "Ruling: what, why, cost if wrong") and no draft was written at the time. It adds no evidence the records did not hold. The ruling is `Ruling: (I-3)` in the ledger (line 190), raised by the final whole-branch review (ledger line 185) and carried out in item 4 of the final fix wave report. The same question first appeared as concern 4 of the Task 14 report and in the Task 14 review's deferred minors (ledger line 135). The ledger lines carry no date. The ruling lies after commit `9336fba` (2026-11-25 03:48) and before commit `e12417f` (2026-11-25 07:04), which carries it. The Date line is 2026-11-25.

**What the question is.** A container's settings, including its secrets (a secret key, a database password), reach it through its environment variables. On the server each container is described by a Quadlet unit file (Quadlet turns small unit files into systemd services, so the containers start on boot and restart if they stop; spec 4.4). A unit can name an **env file**: a text file of `KEY=value` lines that Podman reads into the container's environment (`EnvironmentFile=` in the unit). The question is which container gets which lines. The database container is PostgreSQL. The app container is the Phoenix release. The web container is Caddy, the program that ends HTTPS and faces the internet.

**What was built first.** The plan (commit `8f9a805`, 2026-11-23), Task 14, says: "`app.env.example` lists `DATABASE_URL`, `SECRET_KEY_BASE`, `PHX_HOST`, `ADMIN_EMAILS`, `SITE_ADDRESS` with no real values." Task 14 built one file, `app.env`, and all three units read it (commit `330ffa2`, 2026-11-24 22:23: each of the three container units has `EnvironmentFile=%h/.config/open-poll-streams/app.env`). The database container needs its own three names too, so the example file also held `POSTGRES_USER`, `POSTGRES_PASSWORD` and `POSTGRES_DB`. The file's own header said: "The three Quadlet units and deploy.sh read it, so each container sees the whole file."

**What the records said about it.** The Task 14 report, concern 4: "One env file for all three containers (the brief's design). Each container sees the whole `app.env`, so the database and web containers see `SECRET_KEY_BASE`, and the web container sees the database password. Splitting into three files is a small change if the controller wants it." The matching ruling in that report: "Ruling: one env file (`app.env`) is read by the db, app and web units, as the brief says — see concern 4 — cost if wrong: `SECRET_KEY_BASE` and the database password are visible to containers that do not need them." The Task 14 review's deferred minor: "Caddy (internet-facing) holds SECRET_KEY_BASE and the DB password — split into app.env/db.env/web.env is cheap (changes the brief's app.env.example interface; FINAL FIX WAVE candidate)". The final whole-branch review raised it as Important: "(I-3) one env file gives the internet-facing Caddy container SECRET_KEY_BASE, POSTGRES_PASSWORD and DATABASE_URL".

**What had changed in between.** The pod ruling (see the draft on one pod with pasta networking) put the three containers in one **pod**, a group of containers that share one network space. The commit message of the fix says: "Caddy shares the pod's loopback with PostgreSQL" (loopback is the machine's own address, `127.0.0.1`).

## Decision drivers

The records do not rank the drivers. The order below follows the order in which the review and the ruling argue them.

1. The internet-facing container holds only what it needs. The review names the secrets it should not hold: `SECRET_KEY_BASE`, `POSTGRES_PASSWORD` and `DATABASE_URL`.
2. Each container still gets every name it needs. The ruling lists them: `POSTGRES_*` for the database, `DATABASE_URL`, `SECRET_KEY_BASE`, `PHX_HOST` and `ADMIN_EMAILS` for the app, `SITE_ADDRESS` for the web server.
3. Few moving parts for the person who installs the server. The records call the split "small" and "cheap", and the ruling's cost is "one more file to install in the handover".

## Options

The standard asks for at least two real options plus "do nothing". The records name one real option, the three-file split. No third option was recorded at the time, and none is invented here.

### Option 1: Three env files, one for each container (chosen)

`db.env` holds `POSTGRES_USER`, `POSTGRES_PASSWORD` and `POSTGRES_DB`. `app.env` holds `DATABASE_URL`, `SECRET_KEY_BASE`, `PHX_HOST` and `ADMIN_EMAILS`. `web.env` holds `SITE_ADDRESS`. Each unit reads only its own file. Each has a placeholder-only `.example` file in the repository; the real files are not committed.

```mermaid
flowchart LR
    DB["db.env<br/>POSTGRES_USER, POSTGRES_PASSWORD, POSTGRES_DB"] --> DC["db container"]
    AP["app.env<br/>DATABASE_URL, SECRET_KEY_BASE,<br/>PHX_HOST, ADMIN_EMAILS"] --> AC["app container"]
    WE["web.env<br/>SITE_ADDRESS"] --> WC["web container, Caddy"]
```
*Each container reads one file with only its own names, and the one thing to notice is that the web container's file holds a single, non-secret setting.*

- **Pros:** The web container's environment has none of the three names the review listed. The commit message of the fix gives its reason: "A compromise of Caddy, or a leak of its environment through podman inspect or a crash dump, would have handed over the database and the cookie signing key." The database container no longer holds `SECRET_KEY_BASE`, `DATABASE_URL` or `PHX_HOST` either.
- **Cons:** One more file to install: the ruling's cost, "one more file to install in the handover". It "changes the Task 14 brief's one-file interface". The database password is written twice, in `db.env` and inside `DATABASE_URL` in `app.env`; the ruling says the examples "must say the two must agree", and the examples say so, together with the user and database name. No evidence was gathered for how likely a mismatch is.
- **Evidence:** A real rootless run of the three units in the Podman machine, twice (final fix wave report, section 5), with environment names read from `podman inspect` (values never printed):

  ```
  db  : GOSU_VERSION HOME HOSTNAME LANG PATH PGDATA PG_MAJOR PG_VERSION POSTGRES_DB POSTGRES_PASSWORD POSTGRES_USER container
  app : ADMIN_EMAILS DATABASE_URL HOME HOSTNAME LANG LANGUAGE LC_ALL MIX_ENV PATH PHX_HOST SECRET_KEY_BASE container
  web : CADDY_VERSION HOME HOSTNAME PATH SITE_ADDRESS XDG_CONFIG_HOME XDG_DATA_HOME container
  web (podman exec env): CADDY_VERSION HOME PATH SITE_ADDRESS XDG_CONFIG_HOME XDG_DATA_HOME container
  ```

  "A grep of the web container's environment names for `SECRET_KEY_BASE|POSTGRES_PASSWORD|DATABASE_URL|PASSWORD|PHX_HOST|ADMIN_EMAILS` found nothing (grep exit 1)." The database came up healthy with only `db.env`, the migration ran with `app.env` alone ("`migrate exit 0`, so `app.env` alone is enough"), and Caddy answered `/health` with 200 and body `ok` with only `web.env`. The static checks in `test-backup.sh`: on the old tree, "11 FAIL"; on the new tree, "exit 0, 67 PASS". With a `SECRET_KEY_BASE=change-me` line added to `web.env.example`: "exit 1" with "FAIL  web.env.example holds exactly the web server's setting (expected 'SITE_ADDRESS', got 'SITE_ADDRESS SECRET_KEY_BASE')" and "FAIL  web.env.example holds no SECRET_KEY_BASE, DATABASE_URL or PASSWORD". The scoped re-review (opus): "I-3 env split with real-unit proof" among the findings "ALL ... ADDRESSED".

### Option 2: Do nothing: keep the single shared `app.env`

Leave the three units reading one file, as built first (commit `330ffa2`).

```mermaid
flowchart LR
    F["app.env<br/>all of the names"] --> DC["db container"]
    F --> AC["app container"]
    F --> WC["web container, Caddy<br/>faces the internet"]
```
*Every container reads the same file, and the one thing to notice is that the container facing the internet receives the secrets too.*

- **Pros:** It is the plan's design ("the brief's design", in the report's words), and it needs one file to install and not three. The report's ruling for it: "as the brief says".
- **Cons:** The ones the records state: "the database and web containers see `SECRET_KEY_BASE`, and the web container sees the database password" (concern 4); "Caddy (internet-facing) holds SECRET_KEY_BASE and the DB password" (review); "gives the internet-facing Caddy container SECRET_KEY_BASE, POSTGRES_PASSWORD and DATABASE_URL" (final review). The ruling's cost: "`SECRET_KEY_BASE` and the database password are visible to containers that do not need them."
- **Evidence:** No listing of the containers' environments was recorded for this state. The statement rests on the three unit files and on the example file's header, which says each container "sees the whole file". No evidence was gathered for how likely any leak from the web container's environment is.

## Comparison

| Option | 1. The web container holds only what it needs | 2. Each container still has every name it needs | 3. Few moving parts to install |
|---|---|---|---|
| Option 1: Three env files (chosen) | Yes, measured in a real run: no `SECRET_KEY_BASE`, `POSTGRES_PASSWORD` or `DATABASE_URL`, only `SITE_ADDRESS` | Yes, measured: database healthy, migration exit 0, `/health` 200 | One more file to install; the password is written twice and must agree |
| Option 2: Do nothing (one shared file) | No: the web container sees every name (concern 4; review; units at `330ffa2`) | Yes: it was built and run that way (report sections 3 and 6) | One file |

## Decision

Three env files, one for each container (Option 1). The ruling, copied from the ledger (line 190):

> Ruling: (I-3) split the env file into db.env (POSTGRES_*), app.env (DATABASE_URL, SECRET_KEY_BASE, PHX_HOST, ADMIN_EMAILS) and web.env (SITE_ADDRESS), each unit reading only its own; this changes the Task 14 brief's one-file interface (app.env.example listing all five names); POSTGRES_PASSWORD appears in db.env and inside DATABASE_URL in app.env (the examples must say the two must agree); cost if wrong: one more file to install in the handover.

Why it beats the other option, as the records give it: the single file puts the secrets in the container that faces the internet, the split removes them from it, and the split is "small" and "cheap". The ruling gives no reason beyond its cost line; the first reason in the records is the review's.

## Consequences

**Easier.** The web container's environment is a single non-secret setting. A reader can see from the file names which container gets which names, and `test-backup.sh` checks it: each unit names only its own file, each example holds exactly the expected names, `web.env.example` holds no secret, the examples agree on the database and the domain, and `.gitignore` covers the real files (commit message of `e12417f`).

**Harder.** The handover installs four files with `install -m 600` (`db.env`, `app.env`, `web.env` and `backup.env`), where the first build had two (`app.env` and `backup.env`). The same password has to be typed in two places, and the examples are the only reminder. `deploy.sh` still reads `app.env` for its one-off migration container, and `backup.sh` reads none of the three, because it uses the database container's own environment (commit message of `e12417f`).

**Risks.** The split changes what each container's environment holds, not what the containers can reach: in the pod, Caddy still shares the loopback with PostgreSQL (the web unit's comment says so). The checks read the example files; the real files are not in the repository (final fix wave report, ruling 8). Everything above was run in the Podman machine, not on the real server.

```mermaid
flowchart LR
    D["Decision: three env files"] --> E["Easier: the web container's environment<br/>holds only SITE_ADDRESS"]
    D --> H1["Harder: one more file to install"]
    D --> H2["Harder: the database password is written twice,<br/>in db.env and inside DATABASE_URL in app.env"]
```
*The decision takes the secrets out of the internet-facing container and pays with one more file and a password written twice, and the one thing to notice is that the cost lands on the person installing the server.*

## Revisit when

Signals the records or the spec mention:

- A container needs a name it does not have, or the set of containers changes. The records list the names per container only for this set.

Plausible from the records, and not recorded at the time:

- A change in how secrets are kept on the server. The records do not discuss any way of passing secrets other than env files.
- A change to the database role. The Task 14 ruling says the role is the cluster's superuser and "a split needs a role setup step"; reversing that would change the user and password in `db.env` and `DATABASE_URL`. The records do not link the two decisions.
- The password in `db.env` and the one in `DATABASE_URL` drift apart. The records require them to agree and name no check on the real files.

## Links

- PRs: no PR yet.
- Course chapters: none yet.
- Superseded ADRs: none.
- Commits that carry the decision on branch `phase-1-build`:
  - `330ffa2` build(deploy): add the Quadlet units, web server config, backups and deploy script (the single shared file as built first)
  - `e12417f` fix(deploy): give each container only its own env file
  - `32d781a` fix(deploy): run the three containers in one pod so Caddy sees each visitor's address (the shared loopback)
- The plan's interface being changed: commit `8f9a805` (2026-11-23), Task 14.
- Records (local, git-ignored, quoted above): `.superpowers/sdd/2026-11-23-open-poll-streams-phase-1/task-14-report.md` (concern 4; section 11, the ruling on one env file), `progress.md` (the lines `Task 14: minor (deferred)`, `Final review Important`, `Ruling: (I-3)`), `final-fix-wave-report.md` (item 4, section 3 and section 5).
