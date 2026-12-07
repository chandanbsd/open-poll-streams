# Start every run that stores an artifact or makes a release by hand

**Rule:** A GitHub Actions run that builds and stores an artifact (a container image, a package, a binary, anything kept for later use), or that makes a release, starts by hand, with a `workflow_dispatch` trigger and no automatic trigger. Runs that only check or test, such as formatting, compile, the tests and the dependency audit, and that store nothing, start by themselves on pull requests and pushes. A deploy starts by hand and waits for the required reviewers of its environment.

- **Reason:** "let's not store artifacts for every merge. We want these to be workflow trigger. Let's make all builds and releases (by build i mean something that generates an artifact and no something that validates or tests and non arctifact and non deployment runs). Reguar build oand test are excempt". (the Software Engineer)
- **Scope:** Every workflow in `.github/workflows/` of this project.
- **Date:** 2026-12-07
- **Source:** The conversation of 2026-11-25, where the Software Engineer stated the preference while answering the docs agent's report, and of 2026-12-07, where the agent proposed it as a rule and they answered yes. The first workflow it shaped is `image.yml`, and the decision is recorded in the ADR draft `docs/adr/draft-image-builds-run-by-hand.md`.
