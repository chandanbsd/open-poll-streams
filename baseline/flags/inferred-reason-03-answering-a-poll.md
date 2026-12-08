# Inferred design reasons in course chapter 03 need confirmation
kind: inferred-reason
about: baseline/docs/course/03-answering-a-poll.md

`baseline/docs/course/03-answering-a-poll.md` marks two `inferred` reasons under "Alternatives and why this one": why answering uses a plain HTTP POST (`/p/:id/answer`) rather than a LiveView event (session cookie writes + non-WebSocket fallback), and why unlimited anonymous answers are accepted without IP/cookie deduplication. Confirm or replace these reasons.
