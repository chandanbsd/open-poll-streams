# Load test locally, and gate hosted load tests by hand

**Rule:** Run load tests locally, against Podman containers. A load test against a hosted server, such as one on Vultr, needs a manual gate: it waits for the Software Engineer's go.

- **Reason:** "Production load tests on hosted servers like vultrs need manual gates since it can lead to high costs." (the Software Engineer)
- **Scope:** The whole project.
- **Date:** 2026-11-23
- **Source:** The conversation of 2026-11-23, in the reply about where phase 1 runs. The Software Engineer stated it as an instruction, and the agent wrote it as a rule and reported that to them.
