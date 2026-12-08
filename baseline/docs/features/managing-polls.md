# Managing polls
covers: listing polls, posting a new poll, sharing the voter link, watching live results, and closing a poll

## What it is and why

Administrators create single-question polls with clear visibility rules and optional closing schedules, copy a shareable link for voters, watch live answers accumulate, and close polls manually when ready.

## Who can use it

- Signed-in **administrators** ([Users and access](users-and-access.md)). Any administrator can view and close any poll in the system.

## What a person can do

```mermaid
flowchart LR
    L["Open /admin<br/>list newest first"] --> N["Click Post a new poll"]
    N --> F["Enter question, 2-20 options,<br/>Results shown, optional UTC close"]
    F -->|"Post poll"| S["/admin/polls/:id<br/>copy Voter link"]
    S --> W["Watch live Results & Total answers"]
    S -->|"Close poll + confirm"| C["Status becomes Closed<br/>cannot be reopened"]
```

1. **Browse polls (`/admin`):** See all polls ordered newest first, each showing its question, `Open` or `Closed` status, visibility rule, and an **Open poll page** link. If none exist yet, `"No polls yet."` is shown.
2. **Post a new poll (`/admin/polls/new`):**
   - Fill **Question** (up to 300 characters).
   - Fill between 2 and 20 **Options** (up to 120 characters each, distinct ignoring case; use **Add option** / **Remove** to adjust rows).
   - Choose **Results shown** (no default is pre-selected, and the choice is permanent once posted):
     - **Everyone, live**
     - **Only after answering**
     - **Admins only until closed**
   - Optionally pick **Closes automatically at (UTC)**.
   - Click **Post poll** to publish and open `/admin/polls/<id>` with `"Poll posted."`.
3. **Share and monitor (`/admin/polls/:id`):** Copy the full **Voter link** (clicking the read-only input selects the whole URL), watch per-option counts, whole-number percentages, progress bars, and `Total answers` update live (always visible to admins regardless of visibility setting).
4. **Close manually:** Click **Close poll** and confirm `"Close this poll? It cannot be reopened."`. The button disappears, status updates to `Closed`, `"Poll closed."` flashes, and open voter pages hide the answer form and unlock final results.

## When things go wrong

- **Validation errors on posting:** Missing question, blank **Results shown**, fewer than 2 or more than 20 options, blank rows between filled options, duplicate option labels, or a close time in the past display inline errors next to the fields; nothing is saved.
- **Two admins close the same poll at once:** The second click sees `"This poll is already closed."` and the page refreshes to `Closed`.
- **Closing a deleted poll:** Clicking close shows `"That poll no longer exists."` and navigates back to `/admin`.

## Limits today

- A poll's question, options, visibility setting, and close time cannot be edited after posting, and a closed poll cannot be reopened.
- `/admin` shows all polls on one page without pagination and does not refresh automatically when another admin posts or closes a poll.
- When a poll with a future automatic close time is closed early by hand, `/admin/polls/:id` displays `Closed · closes <time> UTC`.
- Option percentages round to whole numbers independently and can sum to 99% or 101%.
