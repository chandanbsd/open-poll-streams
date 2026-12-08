# Course
covers: the course index, one chapter per outcome the system delivers

## Chapters
1. [Administrator sign-in and sessions](01-admin-sign-in-and-sessions.md), from provisioning admins via CLI to rate-limited sign-in, session cookies, and password updates
2. [Creating and closing polls](02-creating-and-closing-polls.md), from posting a poll form in UTC to scheduling automatic closure and closing manually
3. [Answering a poll](03-answering-a-poll.md), from opening `/p/:id` via ETS cache to atomic `INSERT ... SELECT` and signed visibility cookies
4. [Live tallies and results visibility](04-live-tallies-and-visibility.md), from tick-throttled counting in `Tally` to server-gated PubSub LiveView updates
5. [Load testing a poll](05-load-testing-a-poll.md), from the local host guard to simulated WebSocket viewers, diff reconstruction, and CPU/pace measurement
6. [Building and deploying the release](06-building-and-deploying-the-release.md), from multi-stage container builds and manual workflows to rootless Quadlet pods, backups, and restores
