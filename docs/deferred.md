# Deferred decisions and things to circle back to

This file tracks decisions and requests the Software Engineer has set aside to come back to later. Each entry records what applies in the meantime, so the work can go on without the decision. It is kept by hand: the baseline has no mechanism for deferred requirements yet, and the Software Engineer has ideas for one, so this file is a stopgap.

## D1. Stopping repeat answers to a poll

- **Raised:** 2026-11-23, while scoping the first phase.
- **The question:** Can the same person answer a poll more than once? Voters are anonymous, so nothing identifies them.
- **Decided for now:** Option C, no limit. Every submission counts.
- **Deferred:** Any way of limiting repeat answers.
- **Why deferred:** "We'll circle back to this problem later. I have a lot of ideas" (the Software Engineer).
- **Options discussed:**
  - A. One answer per browser, remembered with a cookie.
  - B. Option A, plus a limit on answers per network address (IP).
  - C. No limit. Chosen for now.
  - Invite links or one-time codes, mentioned as a possible later phase.
- **Known consequence for now:** Anyone can inflate a poll's results by resubmitting, so the results are not a reliable count of distinct people.
- **Revisit when:** Not set by the Software Engineer yet.

## D2. The real number of simultaneous users

- **Raised:** 2026-11-23, while choosing the database.
- **The question:** How many people will use the application at the same time in each phase?
- **Known so far:** The Software Engineer's roadmap is 5 to 10 people in the pilot, 50 to 100 after phase 2, 50,000 at the wider launch, and millions of active users at general availability in phase 4. It is not yet known whether those are people connected at the same time or totals over a period.
- **Decided for now:** Design for 10,000 people connected at the same time. The agent reads this as all of them on one live poll, the hardest case. It is an assumption, not a measurement.
- **Deferred:** The real numbers for each phase, and whether they mean simultaneous or total users.
- **Why deferred:** "I actually do not known the number of simultaneous users. For now assuming that it should work with 10000 simultaneous users" (the Software Engineer).
- **Revisit when:** Not set by the Software Engineer yet.

## D3. Faster counting for large live polls

- **Raised:** 2026-11-23, while choosing how answers are stored and counted.
- **The question:** Should totals be kept as running totals in the database, or in memory on the app server, instead of being counted from the rows of answers?
- **Decided for now:** One row per answer, with totals counted from those rows and the live update sent at most once a second for each poll. The Software Engineer approved this.
- **Deferred:** Running totals for each option in the database, and totals kept in memory with batched saves.
- **Why deferred:** The agent recommended deciding after a load test, because no capacity numbers exist for this application yet. "Recommendation approved" (the Software Engineer).
- **Revisit when:** After a load test shows that counting from the rows cannot hold the design target in D2.

## D4. Follow-ups found while building phase 1

- **Raised:** 2026-11-25, at the end of the phase 1 build. Every task was reviewed and a final review of the whole branch judged each item below as safe to leave until after the first stack is opened. None changes what phase 1 promises.
- **The question:** Which of these should be done before the pilot, which with phase 2, and which never?
- **Decided for now:** Leave them as they are. They are listed so none is lost.
- **Why deferred:** The final review put each in "can wait": it cannot lose data, expose a secret, let a visitor lock others out or misreport results.
- **Revisit when:** Not set by the Software Engineer yet. A reasonable time is before the pilot opens to its first administrators.

**Tests that are missing**
- No test shows that the voter page does not subscribe to the totals topic when the viewer may not see results. The subscription and the guard in `handle_info` are tested together.
- Three of the twelve results-visibility cases have no LiveView-level test (a 27-case table of the rules covers them). No test submits the admin form with the "only after answering" setting, and no web-level test covers a poll that closes by time.

**App behaviour**
- The close timer's boot-time rescan raises if the database cannot be reached at boot, so the app restarts until the database answers. The unit ordering on the server hides this.
- Every unknown but valid poll link (`/p/<uuid>`) queues a database read through the one poll-cache process. A flood of random links could delay the refetch after a close. A short-lived "not found" cache would fix it.
- The generated admin settings controller crashes with a 500 on a direct POST with an invalid password (only for that admin's own request).
- A close by time can leave an open voter or admin page showing "Open" until a reload. The server still refuses a late answer. The admin page also words a hand-closed poll as "Closed · closes <time>".
- Admin pages: a double submit of the new-poll form can create two polls; forged LiveView events crash only the sender's own socket; the poll list has no paging and does not update live.
- Percentages are rounded per option, so a poll's percentages can sum to 99 or 101.
- Every 403 that goes through the error page now carries the "your browser did not send the cookie" text, including a cross-origin request for a script. A future 403 that is not about CSRF needs its own template.
- The sign-in limiter answers 500 if it is down, treats any POST to the sign-in path as an attempt, and does not group IPv6 addresses by network.
- `/health` takes 4 to 6 seconds to answer 503 when the database is down (it waits in the connection queue). That is fine for a readiness check.
- Leftovers from the generator: the unused mailer (Swoosh) dependency and config, a nullable `hashed_password` column and an unused `sent_to` field (a change needs a migration), stale docstrings, and an `images` entry in the static paths whose folder is empty.

**Server and delivery**
- Access-log retention is about 7 days on paper (a daily roll at 00:00 and rolled files kept 120 hours). It has not been seen on a real server, and what happens if Caddy is stopped at 00:00 was not measured.
- Restoring a backup into production is now a script (`deploy/server/restore.sh`), tested against the dev database and run for real on the three units. Not verified: a large database, a restore killed midway, a restore after a reboot, the typed-name prompt over `ssh -t` with a real unit, and `deploy.sh` started while a restore holds the lock (the lock is the same file and was seen to refuse a second restore). `restore.sh` reads the generic environment name `STATE_DIR`, so an operator shell that exports it would lock a different file than `deploy.sh`. A nightly backup with `BACKUP_KEEP=1` could delete the safety dump between its creation and its rename (the rename then fails and the database is left untouched), and `pg-backup.service` does not take the deploy lock. After a failed safety dump the database is untouched but the app stays stopped. The safety dump `pre-restore-open-poll-streams-<time>.sql.gz` stays on the server until it is deleted by hand.
- How to stop the server is measured and written in the header of `deploy.sh`: stopping the pod unit stops everything; stopping the three container units one at a time does not, because the pod restarts itself (`Restart=always`). Whether to keep that `Restart=always` is the Software Engineer's call.
- `deploy.sh` runs without its lock if `flock` is missing, and a failing `podman tag` or `podman inspect` exits without the script's own message. Pulled images accumulate on the server. The backup script's retention pattern also matches dumps placed by hand.
- The handover does not say how the service user gets read access to the copy of `deploy/server/` that root made.
- `deploy.yml`'s header names only "required reviewers" as the gate. Restricting deployments of the `production` environment to the `main` branch is written in the header of `deploy.sh`, not in the workflow, and a workflow run from another branch can push an image tag.
- The server's Podman version, its network and the real certificate have not been tried: no server exists yet.
- The workflows have never run. Whether the runner's Docker Compose works through `podman compose`, the Podman API service the CI starts, bind-mount permissions, the database health check without a systemd user session, the push to the container registry and the SSH deploy can only be proven on GitHub.

**Checks and the load-test tool**
- The unit checks in `test-backup.sh` do not catch `NetworkAlias=` or a port published through `PodmanArgs=`; `test-proxy.sh` shares its compose project name with `smoke.sh`, so one tears down the other's stack.
- The load test's host guard accepts `app` without checking what it resolves to (a resolver search domain could make it a different host). Its answer generator waits for each response, so a slow server lowers the offered rate; answers are numbered by when the response arrives, which matters above about 25 answers a second. The wrapper script's cleanup takes down the shared `open-poll-streams-local` project even if it never started anything, and `LOADTEST_RESET=1` removes the volume `smoke.sh` uses. The override is not visible in the report header.
- Result file names stop at the minute, so two runs in the same minute overwrite each other.
- The 10,000-viewer run was made on 2026-11-25 on a 4-CPU, 8 GiB machine (`deploy/loadtest/results/viewers-10000-20261125-092301.txt`). Everything joined and every answer was stored and shown, but the update-pace check failed: the shortest gap between a viewer's consecutive updates was 710 ms and 1,587 of 10,000 viewers had a gap under 900 ms, while every viewer got exactly 51 updates. Likely delivery spread inside one tick, not extra pushes, but the tick times were not measured on the server. Whether 900 ms is the right tolerance at this size is the Software Engineer's call. **Decided 2026-12-07 (the Software Engineer, "3 A"):** accept the result as a known limit of phase 1 and say so wherever the 10,000-viewer target is stated; the tolerance is not changed and the cause is not investigated now. Cost if wrong: a viewer at that size may see two updates less than a second apart, with nothing lost; revisit if a pilot shows it matters.
- `close_timer_test.exs` line 234 ("a close time already past fires immediately") failed once on 2026-12-07, receiving no message within 1,000 ms in a first `precommit` run on a heavily loaded machine (load average about 50 when checked afterwards). The same seed then passed three times, a second `precommit` passed, and the file passed 31 rounds. It has not been shown whether it also happens without the changes of that day.
