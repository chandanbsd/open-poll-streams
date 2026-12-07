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
