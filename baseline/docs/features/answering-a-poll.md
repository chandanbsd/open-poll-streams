# Answering a poll
covers: opening a poll link, submitting an answer without logging in, and viewing live results

## What it is and why

Anonymous visitors can answer a poll in seconds using a shared link—no account or sign-in required—and see live results as allowed by the poll's visibility setting.

## Who can use it

- **Anyone** with the poll's URL (`/p/:id`), including anonymous visitors and signed-in administrators (who see the same voter view with no admin links).

## What a person can do

```mermaid
flowchart LR
    O["Open /p/:id"] --> S{"Poll open?"}
    S -->|"Yes"| F["Pick one radio option<br/>and click Submit"]
    F --> R["Redirect to /p/:id<br/>flash: Your answer was recorded."]
    S -->|"No (Closed)"| C["No form shown<br/>Results shown"]
    R --> V{"Results allowed?"}
    V -->|"Yes"| L["Watch live Results & Total answers"]
    V -->|"No"| H["See: Results are not shown for this poll yet."]
```

1. **Open the poll (`/p/:id`):** See the poll question, status (`Open` with optional `closes YYYY-MM-DD HH:MM UTC`, or `Closed`), and—while open—radio buttons for each option plus a **Submit** button.
2. **Submit an answer:** Select one option and click **Submit**. The browser posts the choice, flashes `"Your answer was recorded."`, and reloads the poll page.
3. **View results:**
   - **Everyone, live:** Results and `Total answers` appear immediately and update about once a second as new answers arrive.
   - **Only after answering:** While open, results remain hidden (`"Results are not shown for this poll yet."`) until this browser submits an answer (remembered for the last 50 answered polls in the browser session); once closed, everyone sees results.
   - **Admins only until closed:** Results remain hidden to visitors while open, even after answering, and appear automatically on open pages as soon as the poll closes.

## When things go wrong

- **Cookies blocked or expired page:** Submitting without a valid session/CSRF cookie displays `"Nothing was saved"` explaining that the browser did not send the protecting cookie, with instructions to allow cookies and a **Back to the poll** link.
- **Poll closed before submit:** Submitting after a manual or scheduled close redirects back to `/p/:id` with `"This poll has closed."` and hides the form.
- **No option or invalid option submitted:** Redirects back to `/p/:id` with `"Please choose one of the options."`.
- **Unknown or malformed link:** Visiting `/p/<unknown>` returns a plain-text HTTP `404 Not Found` page without any admin links.

## Limits today

- Every submission counts; there is no limit preventing the same visitor or browser from submitting multiple answers.
- A browser remembers at most the 50 most recently answered polls for `"Only after answering"` visibility; clearing cookies or switching browsers hides open results again until answered there.
- Option percentages are rounded independently to whole integers and can sum to 99% or 101%.
- If a poll's automatic close time passes while a voter page is open and the server's timer cannot reach the database, the page can continue showing `Open` until refreshed, though any submitted answer is still refused.
