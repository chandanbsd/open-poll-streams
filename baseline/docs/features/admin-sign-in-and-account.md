# Administrator sign-in and account
covers: how administrators sign in, stay signed in, and update their password

## What it is and why

Administrators manage polls from a protected workspace without exposing account creation or password reset forms to the public internet. Accounts are provisioned by an operator, and sign-in sessions are protected against password guessing and idle session hijacking.

## Who can use it

- Existing **administrators** whose accounts were created by an operator (`bin/create_admins`).

## What a person can do

```mermaid
flowchart LR
    A["Open / or /admins/log-in"] --> B["Enter email and password"]
    B --> C{"Stay logged in?"}
    C -->|"Log in and stay logged in"| D["Redirect to /admin<br/>14-day cookie"]
    C -->|"Log in only this time"| E["Redirect to /admin<br/>browser session only"]
    D --> F["Navigate /admin or Settings"]
    E --> F
    F --> G["Change password at /admins/settings<br/>within 10 min of sign-in"]
    F --> H["Click Log out"]
```

1. **Sign in:** Visit `/` and click **Administrator sign in**, or go directly to `/admins/log-in`. Enter email (case-insensitive) and password, then click **Log in and stay logged in →** (sets a 14-day remember-me cookie) or **Log in only this time** (session cookie only). On success, you see `"Welcome back!"` and land on `/admin` (or the protected page you originally requested).
2. **Navigate and switch theme:** Every admin page displays your email, **Settings**, **Log out**, and a three-way theme switch (system, light, dark) in the top bar.
3. **Change password:** Click **Settings** (`/admins/settings`), enter a new password (12 to 72 characters) and confirmation, and click **Save Password**. Saving updates the password, shows `"Password updated successfully!"`, and signs out all existing sessions.
4. **Log out:** Click **Log out** in the top bar to revoke your session and return to `/` with `"Logged out successfully."`.

## When things go wrong

- **Wrong email or password:** The page redirects back to `/admins/log-in` with `"Invalid email or password"` without revealing whether the email exists, keeping the entered email filled in.
- **Too many sign-in attempts:** More than 5 sign-in submissions from the same IP address within 60 seconds return HTTP `429` (`"Too many sign-in attempts. Please wait and try again."`). Wait up to one minute before retrying.
- **Old session when opening Settings:** Opening `/admins/settings` more than 10 minutes after signing in redirects to `/admins/log-in` with `"You must reauthenticate to perform sensitive actions on your account."` (submitting after 20 minutes shows `"You must re-authenticate to access this page."`). Sign in again with your current password.
- **Forgotten password:** There is no self-service password reset email. Ask an operator to run `bin/reset_admin_password <email>`, sign in with the one-time password, and change it in **Settings**.

## Limits today

- No self-service sign-up, email verification, or forgot-password email workflow exists.
- No page lists other administrators or lets an administrator edit their email address.
