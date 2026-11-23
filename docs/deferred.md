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
