# open-poll-streams: phase 1 design

Date: 2026-11-23

Status: approved by the Software Engineer on 2026-11-23

Software Engineer: Chandan

This document says what phase 1 of `open-poll-streams` is, why, and how it will be built. It is written so that a builder who cannot ask questions could plan from it. Plain words are used on purpose: the Software Engineer is new to the whole stack. Where something is the agent's call and not the Software Engineer's pick, it says so, and section 8 lists those calls together so they can be checked in one place.

## 1. Intent and why

`open-poll-streams` is a single-tenant, real-time polling web application. Administrators, seeded into the database, post polls. A poll is a question with n options. Anonymous visitors answer without logging in, and each answer is recorded and shown in real time.

It is a real production project, not a practice one. It starts as a small pilot and is meant to grow to a wider launch and then to general availability. It is also the first real project built on the baseline framework, so the way it is delivered (stacks of pull requests, decision records, documents written by a fresh docs agent) is part of what is being proven.

The Software Engineer's roadmap, in their numbers:

| Stage | Expected scale |
|---|---|
| Initial pilot (phase 1) | 5 to 10 people |
| After phase 2 | 50 to 100 people |
| Wider launch | 50,000 people |
| Phase 4, general availability | Millions of active users |

It is not yet known whether those numbers mean people connected at the same time or totals over a period (deferred item D2 in `docs/deferred.md`). Until it is known, the design target is **10,000 people connected at the same time, read as all of them watching one live poll**, the hardest case. This is an assumption, not a measurement.

Phase 1 has no login for voters. Later phases are not designed here.

## 2. Goals, non-goals and anti-goals

### Goals of phase 1

1. An administrator can sign in, post a poll, close it, and always see its results.
2. An anonymous visitor can open a poll, pick one option and submit, with no login.
3. Results update live, at most about a second behind, wherever the poll's setting lets someone see them.
4. The application runs in Podman containers, is delivered through CI/CD pipelines on GitHub, and is hosted on Vultr for the pilot.
5. It is built for the design target of 10,000 simultaneous viewers on one poll, and a local load test reports how close it gets.
6. A beginner can follow the code and the documents: it follows the official Elixir and Phoenix documentation and avoids clever tricks.

### Non-goals of phase 1

- Login or accounts for voters.
- Any limit on repeat answers (deferred item D1: every submission counts for now).
- Multiple-choice answers. An answer picks exactly one option.
- Editing or deleting a poll after it is posted, drafts, a scheduled start, or reopening a closed poll.
- Admin self sign-up, emailed sign-in links, password reset by email, or any sending of email.
- More than one tenant.
- Running more than one app server. The design must not block it, but it is not built.
- Production load tests on hosted servers. They need a manual gate (standard `load-testing.md`).
- Infrastructure as code, managed Kubernetes, data export, analytics, themes and translations.

### Anti-goals

These would make the project a failure even if everything else worked.

- Showing results to someone whom the poll's setting says may not see them. Their browser must never be sent the totals, not just hidden from view.
- Losing an answer after telling the voter it was recorded.
- Changing a poll's results setting after the poll is open.
- Deploying, or spending money on a hosted server, without the Software Engineer's go.
- Secrets in the repository or in a container image.
- Code that only the agent that wrote it can maintain.

## 3. Constraints

- **Stack:** Elixir, Phoenix, Phoenix LiveView, Ecto and PostgreSQL. Podman for containers. Vultr for hosting. GitHub, GitHub Actions on GitHub-hosted runners and the GitHub Container Registry for delivery.
- **Standards in `docs/standards/`:** follow the official documentation of Elixir, Phoenix, LiveView and Ecto; keep this project's context isolated; log baseline gaps in Notion; put everything for review on GitHub with links, and push review branches without asking; run load tests locally and gate hosted ones by hand; never modify `baseline-framework`.
- **Baseline process:** work is delivered as a stack of pull requests, one kind per PR. Nothing merges, deploys or publishes without the Software Engineer's yes. Descriptive documents are written only by the fresh docs agent after the build.
- **Machine:** Elixir and Erlang are not installed on the development machine. Podman is, with a machine of 4 CPUs and 2 GiB of memory. Everything is built, run and tested inside Podman containers. A load test of 10,000 simulated viewers may need more memory for the Podman machine, and the Software Engineer is asked before it is changed.
- **Review:** the Software Engineer can only read what is on GitHub.
- **Accounts, secrets, domains and billing** are the Software Engineer's. The agent hands over exact steps for each (section 9).

## 4. Approaches

Each decision below records the options, the trade-offs, the pick and why. Sources are in section 11. The docs agent writes an ADR (architecture decision record) for each decision in this section from it, as the baseline's ADR playbook says. Where there is no evidence for something, it says so.

### 4.1 Database. Picked by the Software Engineer: PostgreSQL

| Option | Trade-offs |
|---|---|
| **PostgreSQL from day one** (picked) | It is the default database of a new Phoenix project, so the official docs are written around it. It has no single-writer limit and can be shared by several app servers, which the wider launch and general availability will need. The cost is one more service to run. |
| SQLite for phases 1 and 2, then switch before the wider launch | Cheaper to run at first. The cost is a live data migration, with real users, later, and two setups to learn. |
| SQLite throughout | Not suited to the roadmap. |

Evidence. The Phoenix generator accepts `postgres`, `mysql`, `mssql` and `sqlite3`, and `postgres` is the default. SQLite's own documentation says it allows one writer at any instant and recommends a client/server database for many clients over a network and for high-volume websites on several servers. Ecto SQL's built-in adapters are PostgreSQL, MySQL and MSSQL, and the SQLite adapter is a separate project.

No evidence was gathered for: the limitations page of the SQLite adapter, and what Vultr offers as a managed database.

Why: the roadmap needs more than one server, a SQLite file cannot be shared between servers, and switching later costs more than starting now.

### 4.2 Real-time updates. The agent's call: LiveView with PubSub

There is one sensible way, so it is stated and not offered as a choice. Phoenix LiveView draws the pages on the server. When an answer is saved, the server tells everyone watching that poll, and their pages update on their own. Phoenix PubSub delivers those messages, and its documentation says a broadcast reaches subscribers across a whole cluster of servers, so the same code works on one server or several.

The others do not fit. Phoenix Channels with hand-written JavaScript needs a separate front end, which the Software Engineer would have to build and maintain, and LiveView is the path the official docs teach. Refreshing or polling the page is not real time.

No evidence was gathered for: how much memory one connected LiveView uses. The LiveView documentation says all of a LiveView's data lives in its socket, and it gives no figure.

### 4.3 How answers are stored and counted. Picked by the Software Engineer

| Option | Trade-offs |
|---|---|
| **One row per answer, totals counted from the rows, live update at most once a second per poll** (picked) | Exact, and it can always be recounted. The update is limited to once a second because sending one to 10,000 watchers after every answer would not hold: a burst of 2,000 answers in 10 seconds would mean 20 million page updates, against 100,000 at one a second. Those numbers are an illustration, not a measurement. The cost is that results can trail by up to a second. |
| A running total for each option in the database | Faster to read, but at very high answer rates every answer to one poll competes for the same few rows. Deferred (D3). |
| Totals kept in memory on the app server, saved in batches | Fastest for huge live polls, but it has more moving parts, a crash can lose a few seconds of answers, and it is harder across several servers. Deferred (D3). |

Why: it is the simplest approach that can work at the design target, and no capacity numbers exist yet to justify more. All answer-saving goes through one place in the code, so a faster way of counting can replace this one without touching the pages.

### 4.4 Where phase 1 runs. Picked by the Software Engineer

| Option | Trade-offs |
|---|---|
| **One Vultr server running three Podman containers: the app, PostgreSQL and a web server for HTTPS** (picked) | The cheapest and simplest, and it fits 5 to 100 people. Podman Quadlet turns each container into a systemd unit, so the containers start on boot and restart if they stop. If the server dies, the service is down until it is restored. |
| Separate servers for the app and the database from day one | Safer for data, but twice the servers to look after and no benefit at 5 to 10 people. |
| Vultr's managed Kubernetes | Built for many servers. Heavy for a beginner, and not needed until the later phases. |

Evidence. The Podman documentation says Quadlet generates systemd units from `.container`, `.volume` and `.network` files, and that a container can be updated from a registry with `AutoUpdate=registry`.

No evidence was gathered for: what Vultr offers (its pages did not load), how Caddy is configured, or how much one server holds for LiveView.

The app is built so the database and the app can move apart later: it keeps no files on its own disk, finds the database by its network address and takes its settings from environment variables.

### 4.5 Delivery. Picked by the Software Engineer

| Option | Trade-offs |
|---|---|
| **GitHub Actions on GitHub-hosted runners checks every PR. After a merge it builds the image with Podman and pushes it to the GitHub Container Registry. The Vultr server pulls the stored image, and a deploy happens only when the Software Engineer presses a button** (picked) | Matches the baseline rule that nothing deploys unless the Software Engineer asks. |
| The same, with an automatic deploy on every merge | Faster, but nothing stops a bad merge from reaching users. |

Evidence. GitHub's Ubuntu 24.04 runners list Podman 4.9.3, Buildah 1.33.7 and Skopeo 1.13.3. The GitHub Container Registry stores OCI images, and a workflow can publish with the built-in `GITHUB_TOKEN`.

No evidence was gathered for: GitHub's manual-approval feature for deploys, and Podman building the Dockerfile that Phoenix generates.

### 4.6 Load testing. Picked by the Software Engineer

Load tests run locally against Podman containers. A load test against a hosted server needs a manual gate, because it can lead to high costs. The local result reports numbers and is not a release gate for phase 1 (the agent's call). It is indicative only: the load generator and the application share one machine, so it does not prove how the Vultr server will behave.

### 4.7 How administrators sign in. Picked by the Software Engineer on 2026-11-23: passwords, no email

| Option | Trade-offs |
|---|---|
| **Password login, administrators seeded already confirmed, public sign-up page removed, no email in phase 1** (picked) | No email service to set up, and the least to look after for a handful of admins. It uses the password support of the official `mix phx.gen.auth` generator. The cost is that a forgotten password is reset by the operator with a command, and some of the generated code is removed. |
| Emailed magic links, the generator's default | The most standard path, with no passwords to store. It needs a real email service, which is a third-party account, a cost and DNS records, all the Software Engineer's to set up. |
| A shared secret or HTTP basic authentication for the admin area | Simplest, but weak, and it does not identify which admin did what. |

Evidence. The `mix phx.gen.auth` page for Phoenix 1.8.17 says login with magic links is the default and password authentication is opt-in, that the generated code only logs emails to the terminal and does not send them, that it generates a public registration page with account confirmation by email, and that it describes no switch to turn registration off.

No evidence was gathered for: whether the generated login page accepts a password for an account that was never confirmed by email, and whether `mix phx.new --no-mailer` still works with the generator. The builder checks both. If the generated page does not fit, a small password form is written in the style of the generated code, and if `--no-mailer` does not work, the mailer stays with its local adapter and sends nothing.

## 5. The design

### 5.1 People

- **Administrator.** Signs in. All administrators are equal: any of them can post, close and see any poll (the agent's call, because the project is single tenant). Administrators are created by the operator, never by a sign-up page.
- **Voter.** Anonymous. Has no account, is never asked to log in, and is identified by nothing.

### 5.2 Poll rules

- A poll is a question with at least two options. The administrator posts it and it is open at once. There are no drafts and no scheduled start.
- An answer picks exactly one option. Answers carry no identity. The application stores no voter data with an answer.
- A poll closes in one of two ways: the administrator presses a close button, or an optional close time set when posting is reached. A closed poll accepts no more answers and cannot be reopened. An answer that arrives after the poll has closed is refused, and the voter is told the poll has closed.
- Whether a poll is closed is decided by comparing its close time with the clock whenever the poll is read or answered, so a restart of the server cannot skip a close. A timer only wakes the watchers.
- The administrator chooses who sees the results, once, when posting. The choice is required, has no default and cannot change afterwards.

| Setting | Open poll, voter has not answered | Open poll, voter has answered in this browser | Closed poll |
|---|---|---|---|
| Everyone, live | Sees live results | Sees live results | Sees the final results |
| Only after answering | Sees no results | Sees live results | Sees the final results (the agent's call) |
| Admins only until closed | Sees no results | Sees no results | Sees the final results |

- Administrators always see the results, live, whatever the setting.
- A voter's browser remembers which polls it has answered, only so that the second setting can show it results. This is not a limit on answers, and clearing it changes nothing but what the browser may see. A browser can fake this memory to see results early, and that is accepted, because answers are not limited anyway.
- Results show the count and the percentage for each option.
- A voter reaches a poll through its own link, which cannot be guessed from another poll's link. There is no public list of polls in phase 1 (the agent's call). Administrators share the link.
- Close times are entered and shown in UTC, with the zone written on the screen (the agent's call).

### 5.3 Data

```mermaid
erDiagram
    ADMIN ||--o{ POLL : posts
    POLL ||--|{ POLL_OPTION : has
    POLL ||--o{ ANSWER : receives
    POLL_OPTION ||--o{ ANSWER : "is chosen in"
    ADMIN {
        string email
        string password_hash
    }
    POLL {
        string question
        string status
        datetime closes_at
        datetime closed_at
        string results_visibility
    }
    POLL_OPTION {
        string label
        int position
    }
    ANSWER {
        datetime answered_at
    }
```

*An answer belongs to one poll and one option and holds nothing about the voter, and the one thing to notice is that the voter has no table at all.*

The builder decides the exact column types, identifiers and indexes. The totals query needs an index on the poll and option of each answer. Limits on the length of a question and of an option exist to keep pages readable, and the builder chooses them.

### 5.4 Live updates

```mermaid
sequenceDiagram
    participant V as Voter browser
    participant S as App server
    participant D as PostgreSQL
    participant W as Everyone watching
    V->>S: Submit an answer
    S->>D: Save one row
    S-->>V: Thank you, and the results if the setting allows
    Note over S: At most once a second for each poll
    S->>D: Count the rows by option
    S-->>W: Push the new totals to those allowed to see them
```

*The server saves every answer at once but counts and pushes at most once a second for each poll, and the one thing to notice is that only those allowed to see results are ever sent them.*

- A page that may see results holds only the question, the options and the totals, never the list of answers.
- A viewer who opens or joins a poll gets the most recent counted totals that the server holds in memory, not a fresh count, so 10,000 people arriving at once do not cause 10,000 database queries. The question and options never change after posting, so they can be held in memory too.
- When a poll closes, everyone watching is told, and the final totals are shown according to the table in 5.2.
- The exact mechanism for counting once a second is left to the builder.

### 5.5 Administrator accounts

- Administrators are created by a command run by the operator, using the release's own commands, and the initial list comes from the environment at deploy time. Nothing in the repository or the image holds a password.
- The command prints a one-time password for each new administrator, once, for the operator to hand over, and the administrator changes it on the generated settings page. This is the agent's call, and the builder checks that the generator's settings page allows it.
- Passwords are stored hashed through the library the official generator uses. Which of the supported hashing libraries to use is the builder's call, following the generator's page.
- The generated sign-up page and anything that lets someone create an account are removed.
- Rate limiting on the sign-in form exists so that guessing passwords is slow (the agent's call). It does not apply to voters, because of D1.

### 5.6 Security basics

- HTTPS for everything, with the certificate handled by the web server container.
- Phoenix's own protections stay on: secure and signed cookies, protection against forged form submissions, and Phoenix's default security headers.
- Secrets come from the environment at run time and are never committed or baked into an image.
- Dependencies are checked for known problems in CI. Which tool is the builder's call, following the official docs where they name one.
- The server's access logs may hold IP addresses. How long they are kept is the builder's call, and it should be short.

### 5.7 Packaging and running

```mermaid
flowchart LR
    U["Browsers"] --> C["Web server container<br/>HTTPS"]
    C --> A["App container<br/>Phoenix release"]
    A --> P["PostgreSQL container<br/>data on a volume"]
    P --> B["Nightly backup<br/>copied off the server"]
```

*Browsers only ever reach the web server container, and the one thing to notice is that the database is reachable only from the app.*

- The app is a Phoenix release in a container image, using the Dockerfile that `mix phx.gen.release --docker` generates. Podman builds it. Migrations run from the release's own migrate command, which the Phoenix releases guide describes.
- Podman Quadlet files describe each container as a systemd unit.
- The open-file limit is raised for the app and the server. In Phoenix's own 2015 test, the default limit of 1024 capped the first run at about 1,000 connections.
- The app has a health check address that the web server and CI can call.
- PostgreSQL's data lives on a volume. A nightly dump is copied off the server. Where it goes is the Software Engineer's to choose (section 9).
- The app is stateless: it keeps no files, finds the database by its network address and reads its settings from environment variables.

### 5.8 Delivery pipeline

```mermaid
flowchart LR
    PR["Pull request"] --> CK["Checks on GitHub-hosted runners"]
    CK --> M["Merge to main"]
    M --> IMG["Build the image with Podman"]
    IMG --> R["Push to the GitHub Container Registry"]
    R --> G{"Manual deploy gate"}
    G --> V["Vultr server pulls the image and restarts"]
```

*Every merge produces a stored image, and the one thing to notice is that nothing reaches the server until the Software Engineer presses the gate.*

- Checks on every PR: formatting, compiling with warnings as errors, tests, and the dependency check. The builder chooses the exact commands from the official docs.
- The image is tagged so an earlier one can be deployed again. Rolling back means deploying an earlier image (the agent's call).
- The manual gate and how the server pulls the image are chosen by the builder. Quadlet's registry update and a deploy command over SSH are both candidates, and neither was verified end to end.

### 5.9 Repository layout

The baseline names no place for infrastructure or CI files (gaps G8 and G9 in the gap log), so this is the agent's call.

- `app/` is the Phoenix project, with its own `README.md` and `AGENTS.md`.
- `deploy/` holds the Podman and systemd files and the deploy scripts, with its own `README.md` and `AGENTS.md`.
- `.github/workflows/` holds the GitHub Actions workflows.
- `baseline.yml` lists `app`, `deploy` and `.github` under `stack_folders`, so changes to them count as code.

### 5.10 Load testing

- A local load test simulates 10,000 viewers watching one poll while answers arrive, against the Podman containers, and reports numbers such as how late the updates are and how much memory and CPU are used.
- It is a deliverable of phase 1 and not a release gate. A poor result is reported, not hidden.
- The test tool is the builder's choice.

## 6. Acceptance for phase 1

Phase 1 is done when all of these are true.

1. An administrator can sign in, post a poll with each of the three results settings, and close it by hand. A poll with a close time closes itself.
2. A voter can answer a poll without logging in, and every answer is saved.
3. Live results follow section 5.2 in all three settings, and the totals are never sent to a browser that may not see them. A test proves that.
4. The local load test has run and its numbers are reported.
5. The containers build and run locally with Podman, CI passes on GitHub, and the image is in the GitHub Container Registry.
6. The application is deployed to the pilot server by the manual gate, once the Software Engineer has provided the server.
7. The standards in `docs/standards/` are followed, and the docs agent has written the descriptive documents.

## 7. Left to the builder

- Exact versions. The Phoenix docs read for this design were for Phoenix 1.8.17 and LiveView 1.2.15, and Phoenix needs Elixir 1.17 or later and Erlang 25 or later. The builder uses the newest Elixir and Erlang pair that the official docs support, and the newest PostgreSQL major version with an official container image, and records the exact versions and the evidence in the plan.
- Module, file and table names, column types, identifiers and indexes.
- Limits on question and option length.
- The password hashing library, the dependency check tool and the load test tool.
- The web server configuration, the backup tool, and how the server pulls the image.
- Layout, styling and accessibility details. The pages should work on a phone and be usable with a keyboard (the agent's call).

## 8. The agent's calls, approved with the design on 2026-11-23

1. Administrators sign in with a password, with no email in phase 1 (section 4.7). The Software Engineer confirmed it: passwords only.
2. All administrators are equal.
3. A poll opens at once, with no drafts or scheduled start, and cannot be edited or reopened.
4. A poll needs at least two options.
5. After a poll closes, everyone sees the final results, including under "Only after answering".
6. Voters reach a poll through its own unguessable link, and there is no public list.
7. Close times are in UTC.
8. Sign-in attempts are rate limited, and voters' answers are not.
9. The local load test reports numbers and is not a release gate.
10. The repository layout and the `stack_folders` list in section 5.9.
11. Rolling back means deploying an earlier image.
12. The command that creates administrators prints a one-time password for each, and they change it themselves.
13. A browser can fake the memory that unlocks results under "Only after answering", and that is accepted.

## 9. Needed from the Software Engineer before the first deploy

These are the Software Engineer's to provide. The agent hands over exact steps for each when its time comes.

- A Vultr account and a server for the pilot, and the billing that goes with it.
- A domain name for the pilot, so the web server can get an HTTPS certificate.
- A place for the nightly database backups, and the access to it.
- The initial list of administrators.
- The server size. The agent recommends one from the local load test, and the Software Engineer decides.
- The manual approval setting for deploys on GitHub.

## 10. Risks and what is unverified

- The design target of 10,000 is an assumption, and no capacity figure for LiveView at that size was found. The local load test is the first real evidence.
- The Phoenix 2015 test that held 2 million websocket connections on one large machine used Channels, not LiveView, and says nothing about memory per connection.
- The Vultr and Caddy details, the manual-approval feature of GitHub, Podman building the generated Dockerfile, and the behaviour of the generated login page without email are all unverified.
- Not every LiveView guide was read.

## 11. Sources

- Phoenix `mix phx.new`: https://phoenix.hexdocs.pm/Mix.Tasks.Phx.New.html
- Phoenix installation: https://phoenix.hexdocs.pm/installation.html
- Phoenix `mix phx.gen.auth`: https://phoenix.hexdocs.pm/mix_phx_gen_auth.html
- Phoenix releases: https://phoenix.hexdocs.pm/releases.html
- Phoenix PubSub: https://phoenix-pubsub.hexdocs.pm/Phoenix.PubSub.html
- LiveView assigns: https://phoenix-live-view.hexdocs.pm/assigns-eex.html
- LiveView deployments: https://phoenix-live-view.hexdocs.pm/deployments.html
- Ecto SQL: https://github.com/elixir-ecto/ecto_sql
- SQLite, appropriate uses: https://sqlite.org/whentouse.html
- Phoenix, the road to 2 million websocket connections: https://www.phoenixframework.org/blog/the-road-to-2-million-websocket-connections
- Podman Quadlet: https://docs.podman.io/en/latest/markdown/podman-systemd.unit.5.html
- GitHub Ubuntu 24.04 runner image: https://github.com/actions/runner-images/blob/main/images/ubuntu/Ubuntu2404-Readme.md
- GitHub Container Registry: https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry
