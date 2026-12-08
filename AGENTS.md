# Instructions for working in open-poll-streams

## Who and what

`open-poll-streams` is a single-tenant, real-time polling web application built with Elixir and Phoenix. Seeded administrators post polls with 2 to 20 options; anonymous visitors answer without logging in and watch live results over LiveView WebSockets. The application runs in rootless Podman containers behind Caddy and is delivered through GitHub Actions workflows.

The Software Engineer is Chandan. If the Software Engineer specifies something different in the conversation, the conversation wins for that task.

## Repository rules

1. **Keep one repository per project.** Anything published separately lives in a folder within this repository.
2. **Nothing merges, deploys, or publishes unless the Software Engineer asks.**
3. **Add no attribution lines to commits or PR descriptions:** no co-author trailer and no "generated with" line.
4. **Propose new standards before writing them:** state the rule, the Software Engineer's reason, and its scope, and write it under `baseline/standards/` only after explicit approval.
5. **Each technology folder keeps its own short `AGENTS.md`** with local commands and layout ([app/AGENTS.md](app/AGENTS.md), [deploy/AGENTS.md](deploy/AGENTS.md)).

## Baseline

Before you generate code, read `baseline/adr/` and `baseline/standards/`, and before UI code also `baseline/design-system/` if it exists.
The rest of the baseline's instructions are in `baseline/baseline.md`. Read it before your first task.
