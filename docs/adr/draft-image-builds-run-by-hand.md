# Image builds run by hand, not on every merge

Status: Draft

Date: 2026-11-25

Deciders: the Software Engineer (their words in the chat of 2026-11-25, quoted under "Decision")

## Context

This draft was written at the time of the decision, on 2026-11-25, and changes a decision that spec 4.5 recorded. Spec 4.5 picked a delivery pipeline in which every merge to `main` produces a stored image ("Every merge produces a stored image, and the one thing to notice is that nothing reaches the server until the Software Engineer presses the gate", the caption of the spec's delivery diagram), and `image.yml`, as built, runs on a push to `main` and on `workflow_dispatch`.

A **workflow** is a GitHub Actions file in `.github/workflows/` that GitHub runs on a **runner**, a machine it lends for one job. A **trigger** is what starts it: a push, a pull request, or `workflow_dispatch`, a button a person presses in GitHub. An **artifact** here is anything a run produces and stores for later use, such as the container image that `image.yml` pushes to **GHCR**, the GitHub Container Registry.

The Software Engineer was told, while reading the docs agent's report, that `image.yml` would leave a commit without an image if three merges came in quick succession (its concurrency group keeps one waiting run). Their answer was to accept that, and to go further: no image should be stored for every merge.

## Decision drivers

1. No artifact is stored for a merge nobody asked to build. (The Software Engineer: "let's not store artifacts for every merge".)
2. A person starts every run that builds an artifact or makes a release, and the checks that only validate keep running by themselves. (The Software Engineer: "all builds and releases ... Regular build and test are exempt".)
3. Nothing deploys until the Software Engineer presses the gate. (Spec 4.5; `AGENTS.md` rule 4. This holds in every option.)

## Options

### Option 1: Do nothing, so `image.yml` keeps running on every push to `main`

`image.yml` stays as built: a push to `main` builds the image and pushes `ghcr.io/chandanbsd/open-poll-streams:<git sha>`, and `:main` moves to it.

```mermaid
flowchart LR
    M["Merge to main"] --> B["image.yml builds and pushes the image"]
    B --> S["An image is stored for every merge"]
    S --> D["deploy.yml, by hand, deploys one of them"]
```
*Option 1 stores one image for each merge, and the one thing to notice is that most of them are never deployed.*

- **Pros:** An image already exists for any commit on `main` when the Software Engineer wants to deploy it, so the deploy needs no earlier step. It is the pipeline the spec describes.
- **Cons:** Against driver 1: an image is stored for every merge. The docs agent also found that with three quick merges the middle commit may get no image, because GitHub keeps one waiting run in a concurrency group and replaces an older waiting run with a newer one (documented behaviour; not run here), so a deploy of that commit would fail at the pull.
- **Evidence:** The workflow as built, `actionlint` clean. No evidence was gathered about how much the stored images cost or how long GHCR keeps them.

### Option 2: `image.yml` runs only when started by hand (chosen)

The `push` trigger is removed, so `workflow_dispatch` is the only trigger. A person chooses the branch in GitHub and presses the button; the run pushes the SHA tag, and moves `:main` only when the run is on `main` (as built).

```mermaid
flowchart LR
    M["Merge to main"] --> N["Nothing builds"]
    P["A person starts image.yml on a chosen commit"] --> B["The image is built and pushed"]
    B --> D["deploy.yml, by hand, deploys that tag"]
```
*Option 2 builds an image only when someone asks for one, and the one thing to notice is that a deploy needs an image run before it.*

- **Pros:** Meets drivers 1 and 2. No image is stored that nobody asked for. The two manual steps are separate runs, so the Software Engineer sees which commit gets an image before the deploy gate.
- **Cons:** An extra step before every deploy: a deploy of a SHA with no image fails at the server's pull, and `deploy.sh` says so, but nothing earlier warns. If two manual runs are started on one branch while one is running, GitHub keeps only the newest waiting run, so the earlier tag may never be built; the header of `image.yml` says to start the next run after the earlier one has finished.
- **Evidence:** The change is the removal of one trigger. `actionlint` and the workflow's tests are run after it (see the commit). No evidence was gathered about the cost saved.

### Option 3: Keep the automatic build and prune old images

`image.yml` keeps running on every push, and a second job or a registry setting deletes images that were never deployed after some time.

```mermaid
flowchart LR
    M["Merge to main"] --> B["image.yml builds and pushes"]
    B --> S["Image stored"]
    S --> R["A retention step deletes old, undeployed images"]
```
*Option 3 still builds for every merge and cleans up afterwards, and the one thing to notice is that it adds a deleting job whose rule is another thing to get wrong.*

- **Pros:** Every commit on `main` has an image for a while.
- **Cons:** Against driver 2: the build still starts by itself. A deleting job needs a rule for what counts as "deployed" and a token that may delete packages.
- **Evidence:** No evidence was gathered for this: no retention setting of GHCR or retention action was read or run.

## Comparison

| Option | 1. No artifact stored for a merge nobody asked to build | 2. Builds that make an artifact start by hand | 3. Nothing deploys until the gate is pressed |
|---|---|---|---|
| Option 1: do nothing (automatic on push to `main`) | No: one image for each merge | No | Yes: `deploy.yml` is manual |
| Option 2: by hand (chosen) | Yes | Yes | Yes |
| Option 3: automatic, then prune | Partly: stored until pruned | No | Yes |

## Decision

`image.yml` runs only by `workflow_dispatch` (Option 2). The Software Engineer's words, from the chat of 2026-11-25:

> let's not store artifacts for every merge. We want these to be workflow trigger. Let's make all builds and releases (by build i mean something that generates an artifact and no something that validates or tests and non arctifact and non deployment runs). Reguar build oand test are excempt

How the words are read here, as a ruling: a "workflow trigger" is `workflow_dispatch`; a "build" is a run that produces an artifact (today only `image.yml`); a "release" is a run that publishes one (there is none yet apart from the deploy, which is already manual); `ci.yml`, which only checks, keeps its automatic triggers. Cost if wrong: one trigger line in a workflow file.

## Consequences

**Easier.** Merging stores nothing. Each image in GHCR was asked for by a person, so the list of tags is the list of builds someone wanted.

**Harder.** A release is now two manual runs in order: `image.yml` on the commit, then `deploy.yml` with the tag it printed. A rollback needs no new run if the earlier image still exists. The deploy docs, the course lesson on the workflows and the system chapter on a release describe the earlier flow and need updating.

**Risks.** Nothing here has run on GitHub. A deploy of a commit with no image fails at the pull, with a clear message from `deploy.sh`.

```mermaid
flowchart LR
    D["Decision: image.yml runs only by hand"] --> E["Easier: no image stored for a merge nobody asked to build"]
    D --> H1["Harder: a release is two manual runs in order"]
    D --> H2["Harder: a deploy of a commit with no image fails at the pull"]
```
*The decision stores less and asks for one more manual step, and the one thing to notice is that the second step fails late, at the server's pull, when the first was skipped.*

## Revisit when

Signals the Software Engineer's words give: none. Plausible, and not recorded at the time:

- Releases become frequent enough that the extra manual step is a cost.
- More than one person starts runs, so two builds are started close together.
- A second environment needs images without a person present.

## Links

- Spec 4.5 (delivery pipeline) and its diagram.
- `.github/workflows/image.yml` and `.github/workflows/deploy.yml`.
- The ADR of the brainstorming decision on delivery, written by the docs agent from spec 4.5. This draft changes part of that decision and does not edit it.
