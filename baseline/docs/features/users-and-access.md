# Users and access
covers: the roles in the system and what each person can do

## Users and access

The application has two user roles:

- **Anonymous visitor:** Anyone with a poll link (`/p/:id`). Visitors never create accounts or sign in, and voter pages hide all administrator navigation.
- **Administrator:** A single-tenant staff user provisioned in advance by a server operator (`bin/create_admins`). All signed-in administrators share access to every poll: any administrator can view the full list, post new polls, inspect live results regardless of visibility setting, and close any open poll.

| Capability | Anonymous visitor | Administrator |
|---|---|---|
| Open landing page (`/`) | Yes (sees sign-in button) | Yes (sees link to `/admin`) |
| Open a shared poll (`/p/:id`) and submit answers | Yes | Yes (without admin navigation on `/p/:id`) |
| See open poll results (`Everyone, live`) | Yes | Yes |
| See open poll results (`Only after answering`) | After submitting in this browser (last 50 polls) | Always on `/admin/polls/:id` |
| See open poll results (`Admins only until closed`) | No (`Results are not shown for this poll yet.`) | Always on `/admin/polls/:id` |
| See closed poll results | Yes | Yes |
| View all polls (`/admin`) | No (redirects to `/admins/log-in`) | Yes |
| Create or close any poll | No | Yes |
| Change own password (`/admins/settings`) | No | Yes (when recently authenticated) |
| Self-register or reset forgotten password online | No | No (operator runs `bin/create_admins` or `bin/reset_admin_password`) |
