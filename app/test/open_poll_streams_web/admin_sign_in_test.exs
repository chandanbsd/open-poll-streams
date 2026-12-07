# Tests of the sign-in rules: no sign-up page, the same message for a wrong email or password.
defmodule OpenPollStreamsWeb.AdminSignInTest do
  use OpenPollStreamsWeb.ConnCase, async: true

  alias OpenPollStreams.Accounts

  defp create_admin do
    {:ok, admin} =
      Accounts.create_admin_with_password(%{
        email: "a@example.com",
        password: "a-long-password-1"
      })

    admin
  end

  test "there is no sign-up page", %{conn: conn} do
    assert get(conn, "/admins/register") |> response(404)
  end

  test "a seeded admin signs in with the password", %{conn: conn} do
    admin = create_admin()

    conn =
      post(conn, "/admins/log-in", %{
        "admin" => %{"email" => "a@example.com", "password" => "a-long-password-1"}
      })

    assert redirected_to(conn) == "/admin"
    assert admin.confirmed_at
  end

  test "a wrong password and an unknown email give the same message", %{conn: conn} do
    create_admin()

    wrong_password =
      post(conn, "/admins/log-in", %{
        "admin" => %{"email" => "a@example.com", "password" => "not-the-password-1"}
      })

    unknown_email =
      post(build_conn(), "/admins/log-in", %{
        "admin" => %{"email" => "nobody@example.com", "password" => "not-the-password-1"}
      })

    message = Phoenix.Flash.get(wrong_password.assigns.flash, :error)
    assert message
    assert message == Phoenix.Flash.get(unknown_email.assigns.flash, :error)
    assert redirected_to(wrong_password) == redirected_to(unknown_email)
  end

  test "no emailed-link sign-in route exists", %{conn: conn} do
    assert get(conn, "/admins/log-in/some-token") |> response(404)
  end

  test "a token instead of a password does not sign anyone in", %{conn: conn} do
    conn = post(conn, "/admins/log-in", %{"admin" => %{"token" => "x"}})

    assert redirected_to(conn) == "/admins/log-in"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid email or password"
    refute get_session(conn, :admin_token)
  end
end
