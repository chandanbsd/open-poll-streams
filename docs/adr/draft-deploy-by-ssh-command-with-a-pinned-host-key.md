# Deploy by an SSH command with a pinned host key

Status: Draft

Date: 2026-11-23

Deciders: the Software Engineer (the decision was taken as a ruling on their behalf by the build's controller; their merge of the stack accepts it)

## Context

This draft was written on 2026-11-25, after the decision, from the build's ledger (`progress.md`, the running log of the build) and its task reports, because the decision was taken as a ruling (a decision taken on the Software Engineer's behalf and recorded as "Ruling: what, why, cost if wrong") and no draft was written at the time. It adds no evidence the records did not hold. The decision has two parts, and the records date them differently. The SSH command itself is prescribed in the plan, commit `8f9a805` (2026-11-23 17:38), in the interfaces of Task 14 and Task 15; the Date line carries that day. The ruling that pinned the server's host key is `Ruling: a fourth deploy secret DEPLOY_HOST_KEY` in the ledger line `Task 15: dispatched` (line 155), with the Task 15 report ("Decisions needed", item 2; the rulings; "HANDOVER", item 2) and the review that verified it (ledger line 158). The ledger lines carry no date. That ruling lies after commit `fc6b4b3` (2026-11-25 02:08) and before commit `c5b6cee` (2026-11-25 02:33), which carries it. The plan is open as PR #2, and the ledger says the user said yes to opening it (line 200); the records do not show whether the Software Engineer reviewed the deploy part of the plan.

**What the spec left open.** Spec 4.5 says the Software Engineer picked a pipeline in which "a deploy happens only when the Software Engineer presses a button". Spec 5.8 then says: "The manual gate and how the server pulls the image are chosen by the builder. Quadlet's registry update and a deploy command over SSH are both candidates, and neither was verified end to end." The images are stored in **GHCR**, the GitHub Container Registry (spec 4.5). **Quadlet** turns small unit files into systemd services on the server, and spec 4.4 says "a container can be updated from a registry with `AutoUpdate=registry`", which is the Quadlet candidate. **SSH** is a way to log in to a server, and to run a command on it, over an encrypted connection.

**What exists.** A **workflow** is a GitHub Actions file in `.github/workflows/` that GitHub runs on a **runner**, a machine it lends for one job. `deploy.yml` runs only when started by hand, takes the image tag as its input and uses a GitHub environment called `production`; the environment's required reviewers are the manual gate. The job connects to the server over SSH as the service user and runs `~/.local/bin/deploy.sh <image_tag>`. That script pulls `ghcr.io/chandanbsd/open-poll-streams:<image_tag>`, starts the database unit, runs the migrations in a one-off container, retags the image as `localhost/open-poll-streams:deployed`, restarts the app unit and waits for the app's health check (`GET /health`). No unit sets `AutoUpdate`. Rolling back means running the workflow again with an earlier tag (spec 5.8 and agent's call 11: "Rolling back means deploying an earlier image").

**The host key question.** Every SSH server has a **host key**, a key pair with which it proves who it is. A client keeps the public half of each server's key in a file called `known_hosts`, and a client set to check strictly (`StrictHostKeyChecking=yes`) refuses to connect unless the server's key is there and matches. **accept-new** is the setting that accepts a key it has never seen and remembers it, which is called trust on first use. The plan listed three secrets for the deploy job (`DEPLOY_HOST`, `DEPLOY_USER`, `DEPLOY_SSH_KEY`) and none for a host key. The build added a fourth, `DEPLOY_HOST_KEY`, holding the server's `known_hosts` line.

## Decision drivers

The records do not rank the drivers. The order below follows spec 4.5 and 5.8, then the ruling.

1. Nothing deploys until the Software Engineer presses the gate. (Spec 4.5; `AGENTS.md` rule 4: "Nothing merges, deploys or publishes unless the Software Engineer asks.")
2. Rolling back is deploying an earlier image. (Spec 5.8: "The image is tagged so an earlier one can be deployed again"; agent's call 11.)
3. The deploy job checks the server's identity before it sends the server a command. (The ruling: "accept-new on an ephemeral runner verifies nothing".)

## Options

### Option 1: Quadlet `AutoUpdate=registry`

Spec 5.8 names it as a candidate: "Quadlet's registry update". Spec 4.4 gives the only description in the records: "a container can be updated from a registry with `AutoUpdate=registry`".

```mermaid
flowchart LR
    R["New image in GHCR"] --> T["The server updates the container from the registry<br/>AutoUpdate=registry"]
    T --> U["The unit runs the new image"]
```
*Option 1 as spec 4.4 describes it, and the one thing to notice is that the records do not say where the manual gate would sit in this flow.*

- **Pros:** No evidence was gathered for this.
- **Cons:** No evidence was gathered for this. The plan says "Do not set `AutoUpdate` on any unit: `deploy.sh` is the only way an image changes", and the records give no reason for the rule.
- **Evidence:** Spec 5.8: "neither was verified end to end". The Podman documentation is cited in spec 4.4 for the sentence above, and nothing else was read or run for this option. The one auto-update command in the records was `podman auto-update --dry-run` against units that have no `AutoUpdate` line; it "printed nothing" (Task 14 report, section 6), which says nothing about the option.

### Option 2: An SSH command with a pinned host key (chosen)

`deploy.yml` writes the deploy key and the `DEPLOY_HOST_KEY` line to files that only the job's user can read, then runs `ssh` with `StrictHostKeyChecking=yes`, `BatchMode=yes` (no prompts), `UserKnownHostsFile` pointing at the `DEPLOY_HOST_KEY` file and `GlobalKnownHostsFile=/dev/null`. The remote command is the constant `~/.local/bin/deploy.sh` plus the checked tag. The job exits with the script's exit status (0 deployed, 1 failed, 2 bad usage, 255 for a failure of ssh itself). An `if: always()` step removes the key files.

```mermaid
flowchart LR
    G["Required reviewers approve<br/>the production environment"] --> W["deploy.yml runs with an image_tag"]
    W -->|"ssh, StrictHostKeyChecking=yes<br/>known_hosts from DEPLOY_HOST_KEY"| S["Server runs deploy.sh with the tag"]
    S --> P["Pull from GHCR, migrate in a one-off container,<br/>retag deployed, restart the app unit"]
    P --> H["Wait for the health check"]
```
*Option 2 puts the gate in front of one workflow run, and the one thing to notice is that the server's key comes from a secret that was checked by another route and not from the connection itself.*

- **Pros:** Each step was run before the server existed. In the Podman machine, `deploy.sh` deployed a first tag in 8.6 s (9.2 s under the pod), recorded the previous tag, refused a bad tag with exit 2, refused a missing tag with exit 1 without changing anything, left the running app untouched when a migration failed, exited 1 with "did not become healthy" and a rollback hint when the health check failed, and "deploying the previous tag is the rollback" (Task 14 report, sections 6 and F1.3). In Task 15 the tag check in the workflow and the one in `deploy.sh` agreed on all 23 test inputs, and a stand-in `ssh` showed the exact arguments: key and `known_hosts` files of mode 600 in a folder of mode 700, `StrictHostKeyChecking=yes`, and hostile host or user values staying single arguments after `-l` and `--`. The review (opus) verified: "host key pinned with StrictHostKeyChecking=yes and no accept-new, key file 600 removed in if: always(), ssh exit status propagated, GHCR token never on argv".
- **Cons:** It cannot be proven off GitHub. The Task 15 report lists as not verified: "`deploy.yml`: the real ssh connection, the host key format, `deploy.sh` running from a non-interactive ssh session (it needs the user's systemd session; PAM normally provides it), the environment's required reviewers, and the concurrency queue". There are four secrets to set and keep on the `production` environment. The `known_hosts` line "must name exactly DEPLOY_HOST" (ledger line 159). The handover warns: "GitHub-hosted runners use changing address ranges. If the Vultr firewall limits port 22 by address, the deploy job cannot connect; open 22 for the deploy (or use a self-hosted runner) and decide that yourself." A branch-built image can be deployed: `image.yml` "pushes :<sha> from any branch dispatch; deploy.yml cannot tell it from a main build; only environment reviewers stand between", so the handover asks to limit the environment's deployment branches to `main`. `deploy.sh` migrates before it restarts the app, "so the old app code runs briefly against the new schema", and "a rollback never reverts the schema" (Task 14 report, concern 5; ledger line 135).
- **Evidence:** The measurements above; `actionlint` 1.7.12 exits 0 on the workflows, and a deliberate typo made it fail with `property "image_tagg" is not defined` (Task 15 report, TDD evidence). The tag regex equals the set `deploy.sh` accepts (`^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$`). The handover for the host key (Task 15 report, "HANDOVER", item 2): "one known_hosts line whose first field is exactly the text in `DEPLOY_HOST`, for example the output of `ssh-keyscan -t ed25519 <host>`. Compare its fingerprint with the server's by another route (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` on the server, or the Vultr console) before saving it." No real connection, and no GitHub run, exists. The spec itself says "No evidence was gathered for: GitHub's manual-approval feature for deploys" (spec 4.5), and the Task 15 report did not close that.

### Option 3: The same SSH command, with `accept-new` instead of a pinned key

The workflow would run the same `ssh` command and set `StrictHostKeyChecking=accept-new`, so the first key the runner sees is accepted and no `DEPLOY_HOST_KEY` secret exists.

```mermaid
flowchart LR
    W["deploy.yml on a fresh runner"] -->|"ssh, accept-new"| S["The server's key is seen for the first time"]
    S --> K["The key is accepted with nothing to compare it against"]
```
*Option 3 trusts the first key it sees, and the one thing to notice is that on a runner made for one job every connection is a first connection.*

- **Pros:** The plan's three secrets would be enough, since the plan lists none for a host key. The records record no other pro.
- **Cons:** The ruling's reason: "accept-new on an ephemeral runner verifies nothing". The workflow's own header says what pinning replaces: "An ephemeral runner has no earlier connection to compare, so the connection fails closed instead of accepting a new key." (Ephemeral means made for one job and discarded.)
- **Evidence:** No evidence was gathered for this. The records hold the one-line reason above and no test, measurement or documentation about `accept-new`.

### Option 4: Do nothing

Build no deploy mechanism. The records name no manual-pull alternative, and no evidence was gathered for one. What the spec does say is that acceptance item 6 reads "The application is deployed to the pilot server by the manual gate, once the Software Engineer has provided the server" (spec section 6).

```mermaid
flowchart LR
    A["New image in GHCR"] --> B["No pull or deploy mechanism is built"]
    B --> C["Acceptance item 6 has no manual gate to run"]
```
*Doing nothing builds no deploy path, and the one thing to notice is that the spec's acceptance item 6 names a manual gate, which would then not exist.*

- **Pros:** No evidence was gathered for this.
- **Cons:** No evidence was gathered for this, beyond the spec's acceptance item 6 quoted above.
- **Evidence:** No evidence was gathered for this.

## Comparison

| Option | 1. Nothing deploys until the gate is pressed | 2. Rollback is deploying an earlier image | 3. The server's identity is checked first |
|---|---|---|---|
| Option 1: `AutoUpdate=registry` | No evidence was gathered for this | No evidence was gathered for this | No evidence was gathered for this |
| Option 2: SSH command, pinned host key (chosen) | By design: `workflow_dispatch` plus `environment: production` with required reviewers. Not proven on GitHub | Yes in the machine: deploying the previous tag is the rollback. The workflow takes the earlier tag as input | Yes by design: `StrictHostKeyChecking=yes` and `DEPLOY_HOST_KEY`; stand-in `ssh` arguments checked and the review verified them. No real connection made |
| Option 3: SSH command, `accept-new` | As Option 2: the gate is the workflow's environment, which this choice does not touch | As Option 2 | No: "verifies nothing" on an ephemeral runner (the ruling) |
| Option 4: Do nothing | No gate exists (spec section 6, item 6) | No evidence was gathered for this | No evidence was gathered for this |

## Decision

An SSH command from a manual-gate workflow, with the server's host key pinned (Option 2). The first part comes from the plan and is carried out in commit `330ffa2` (`deploy.sh`) and commit `c5b6cee` (`deploy.yml`). The records give no comparison of it with Option 1: the plan states the SSH command and the rule "Do not set `AutoUpdate` on any unit", and no reason. The second part is the controller's ruling, from the ledger (line 155):

> Ruling: a fourth deploy secret DEPLOY_HOST_KEY (known_hosts line, StrictHostKeyChecking=yes) because accept-new on an ephemeral runner verifies nothing; deploy calls ~/.local/bin/deploy.sh <tag>

The Task 15 report presented it as a decision for the Software Engineer ("Decisions needed", item 2): "The fourth secret `DEPLOY_HOST_KEY` and the host-key-always-checked ruling are a trust-boundary decision. Recommended: write a short ADR draft for it (`adrs.md` lists security or trust boundary as a decision of impact), because the plan text still says three secrets. Other option: leave it as a recorded ruling."

Why Option 2 beats Option 3, as the records give it: pinning gives the job something to compare the server's key with, and `accept-new` on a one-job runner has nothing to compare. Why it beats Option 1 and Option 4: the records do not say.

## Consequences

**Easier.** One workflow run is one release or one rollback: the handover says "Rollback is the same run with the earlier tag". The Software Engineer's gate is the required reviewers of the `production` environment. The job's result is the script's exit status, so a failed health check or migration shows as a failed job, with a message naming the status.

**Harder.** Four secrets live on the `production` environment (`DEPLOY_HOST`, `DEPLOY_USER`, `DEPLOY_SSH_KEY`, `DEPLOY_HOST_KEY`), and the host key line has to be compared with the server by another route before it is saved. The environment needs two settings made by hand on GitHub: required reviewers, and deployment branches limited to `main`. Where the records say this: `deploy.yml`'s own header lists only the reviewers, and the main-only note is in the `deploy.sh` header and `deploy/AGENTS.md` (final fix wave report, section 9). The server needs `podman login ghcr.io` with a token that can read packages, unless the package is public (handover, item 3; a new package is private by default). A comment in the workflow's ssh step says ssh is told "to fail on an unknown or changed host key"; the records do not discuss what a rebuilt server does to the secret, and no evidence was gathered for this.

**Risks.** Nothing here has run on GitHub or against a server. The Task 15 report lists the unproven points: the real ssh connection, the host key format, `deploy.sh` in a non-interactive ssh session, the environment's required reviewers and the concurrency queue.

```mermaid
flowchart LR
    D["Decision: deploy by an SSH command,<br/>server host key pinned"] --> E["Easier: one workflow run for a release or a rollback,<br/>gated by the production environment"]
    D --> H1["Harder: four secrets to set and keep"]
    D --> H2["Harder: the runner must reach the server's SSH port"]
    D --> H3["Unproven: the first run on GitHub"]
```
*The decision gives a single gated run for each release or rollback and pays with four secrets and an open SSH path, and the one thing to notice is that none of it has run on GitHub yet.*

## Revisit when

Signals the records or the spec mention:

- The first run on GitHub fails at the ssh connection, the host key format or the non-interactive session. The Task 15 report lists each as unverified.
- The Vultr firewall limits port 22 by address. The handover says the deploy job then cannot connect, and names two ways out: open the port for the deploy, or use a self-hosted runner.
- A stricter key on the server is wanted. The handover offers "Optional hardening: prefix that authorized_keys line with `restrict` and a forced `command=`", and the ledger notes that "-o HostKeyAlias=deploy-target decouples" the `known_hosts` line from `DEPLOY_HOST`.
- Spec 5.8 says neither candidate "was verified end to end". A first real deploy would be the first end-to-end evidence for Option 2, and the records have none for Option 1.

Plausible from the records, and not recorded at the time:

- The server is rebuilt or its host key changes, so the pinned line no longer matches.
- More than one server. Spec 4.4 mentions separate servers later; the deploy workflow has one `DEPLOY_HOST`.

## Links

- PRs: no PR yet. The plan is open as PR #2.
- Course chapters: none yet.
- Superseded ADRs: none.
- Commits that carry the decision on branch `phase-1-build`:
  - `8f9a805` docs: add the phase 1 implementation plan (2026-11-23; the SSH command and the three secrets)
  - `330ffa2` build(deploy): add the Quadlet units, web server config, backups and deploy script (`deploy.sh`)
  - `c5b6cee` ci: add the check, image and deploy workflows (`deploy.yml` with `DEPLOY_HOST_KEY`)
  - `2031187` docs(deploy): fix the server handover steps (the `authorized_keys` step and the production environment note)
- Records (local, git-ignored, quoted above): `.superpowers/sdd/2026-11-23-open-poll-streams-phase-1/task-15-report.md` ("Decisions needed", the rulings, "What could NOT be verified", "HANDOVER"), `task-14-report.md` (sections 2, 6 and F1.3; concern 5), `progress.md` (the lines `Task 15: dispatched`, `Task 15: review (opus)`, `Task 15: minor (deferred)`, `Task 15: re-review`), `final-fix-wave-report.md` (items 6 and 9).
- The spec: `docs/superpowers/specs/2026-11-23-open-poll-streams-phase-1-design.md`, sections 4.4, 4.5, 5.8 and 6.
