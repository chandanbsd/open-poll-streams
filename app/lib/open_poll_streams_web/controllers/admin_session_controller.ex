# The sign-in post, log-out and the password update.
defmodule OpenPollStreamsWeb.AdminSessionController do
  use OpenPollStreamsWeb, :controller

  alias OpenPollStreams.Accounts
  alias OpenPollStreamsWeb.AdminAuth

  def create(conn, params), do: create(conn, params, "Welcome back!")

  defp create(
         conn,
         %{"admin" => %{"email" => email, "password" => password} = admin_params},
         info
       )
       when is_binary(email) and is_binary(password) do
    if admin = Accounts.get_admin_by_email_and_password(email, password) do
      conn
      |> put_flash(:info, info)
      |> AdminAuth.log_in_admin(admin, admin_params)
    else
      # In order to prevent user enumeration attacks, don't disclose whether the email is registered.
      conn
      |> put_flash(:error, "Invalid email or password")
      |> put_flash(:email, String.slice(email, 0, 160))
      |> redirect(to: ~p"/admins/log-in")
    end
  end

  # Anything without an email and a password gets the same answer as a wrong password.
  defp create(conn, _params, _info) do
    conn
    |> put_flash(:error, "Invalid email or password")
    |> redirect(to: ~p"/admins/log-in")
  end

  def update_password(conn, %{"admin" => admin_params} = params) do
    admin = conn.assigns.current_scope.admin
    true = Accounts.sudo_mode?(admin)
    {:ok, {_admin, expired_tokens}} = Accounts.update_admin_password(admin, admin_params)

    # disconnect all existing LiveViews with old sessions
    AdminAuth.disconnect_sessions(expired_tokens)

    conn
    |> put_session(:admin_return_to, ~p"/admins/settings")
    |> create(params, "Password updated successfully!")
  end

  def delete(conn, _params) do
    conn
    |> put_flash(:info, "Logged out successfully.")
    |> AdminAuth.log_out_admin()
  end
end
