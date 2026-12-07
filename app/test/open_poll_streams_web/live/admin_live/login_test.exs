# Tests of the sign-in LiveView.
defmodule OpenPollStreamsWeb.AdminLive.LoginTest do
  use OpenPollStreamsWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import OpenPollStreams.AccountsFixtures

  describe "login page" do
    test "renders login page", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/admins/log-in")

      assert html =~ "Log in"
      refute html =~ "Sign up"
      refute html =~ "Register"
      refute html =~ "Log in with email"
      assert html =~ "Password"
    end
  end

  describe "admin login - password" do
    test "redirects if admin logs in with valid credentials", %{conn: conn} do
      admin = admin_fixture()

      {:ok, lv, _html} = live(conn, ~p"/admins/log-in")

      form =
        form(lv, "#login_form_password",
          admin: %{email: admin.email, password: valid_admin_password(), remember_me: true}
        )

      conn = submit_form(form, conn)

      assert redirected_to(conn) == "/admin"
    end

    test "redirects to login page with a flash error if credentials are invalid", %{
      conn: conn
    } do
      {:ok, lv, _html} = live(conn, ~p"/admins/log-in")

      form =
        form(lv, "#login_form_password", admin: %{email: "test@email.com", password: "123456"})

      render_submit(form, %{user: %{remember_me: true}})

      conn = follow_trigger_action(form, conn)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid email or password"
      assert redirected_to(conn) == ~p"/admins/log-in"
    end
  end

  describe "re-authentication (sudo mode)" do
    setup %{conn: conn} do
      admin = admin_fixture()
      %{admin: admin, conn: log_in_admin(conn, admin)}
    end

    test "shows login page with email filled in", %{conn: conn, admin: admin} do
      {:ok, _lv, html} = live(conn, ~p"/admins/log-in")

      assert html =~ "You need to reauthenticate"
      refute html =~ "Register"
      refute html =~ "Log in with email"

      assert html =~
               ~s(<input type="email" name="admin[email]" id="login_form_password_email" value="#{admin.email}")
    end
  end
end
