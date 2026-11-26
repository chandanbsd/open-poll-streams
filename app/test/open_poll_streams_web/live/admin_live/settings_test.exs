# Tests of the password change LiveView.
defmodule OpenPollStreamsWeb.AdminLive.SettingsTest do
  use OpenPollStreamsWeb.ConnCase, async: true

  alias OpenPollStreams.Accounts
  import Phoenix.LiveViewTest
  import OpenPollStreams.AccountsFixtures

  describe "Settings page" do
    test "renders settings page", %{conn: conn} do
      {:ok, _lv, html} =
        conn
        |> log_in_admin(admin_fixture())
        |> live(~p"/admins/settings")

      refute html =~ "Change Email"
      assert html =~ "Save Password"
    end

    test "redirects if admin is not logged in", %{conn: conn} do
      assert {:error, redirect} = live(conn, ~p"/admins/settings")

      assert {:redirect, %{to: path, flash: flash}} = redirect
      assert path == ~p"/admins/log-in"
      assert %{"error" => "You must log in to access this page."} = flash
    end

    test "redirects if admin is not in sudo mode", %{conn: conn} do
      {:ok, conn} =
        conn
        |> log_in_admin(admin_fixture(),
          token_authenticated_at: DateTime.add(DateTime.utc_now(:second), -11, :minute)
        )
        |> live(~p"/admins/settings")
        |> follow_redirect(conn, ~p"/admins/log-in")

      assert conn.resp_body =~ "You must re-authenticate to access this page."
    end
  end

  describe "update password form" do
    setup %{conn: conn} do
      admin = admin_fixture()
      %{conn: log_in_admin(conn, admin), admin: admin}
    end

    test "updates the admin password", %{conn: conn, admin: admin} do
      new_password = valid_admin_password()

      {:ok, lv, _html} = live(conn, ~p"/admins/settings")

      form =
        form(lv, "#password_form", %{
          "admin" => %{
            "email" => admin.email,
            "password" => new_password,
            "password_confirmation" => new_password
          }
        })

      render_submit(form)

      new_password_conn = follow_trigger_action(form, conn)

      assert redirected_to(new_password_conn) == ~p"/admins/settings"

      assert get_session(new_password_conn, :admin_token) != get_session(conn, :admin_token)

      assert Phoenix.Flash.get(new_password_conn.assigns.flash, :info) =~
               "Password updated successfully"

      assert Accounts.get_admin_by_email_and_password(admin.email, new_password)
    end

    test "renders errors with invalid data (phx-change)", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/admins/settings")

      result =
        lv
        |> element("#password_form")
        |> render_change(%{
          "admin" => %{
            "password" => "too short",
            "password_confirmation" => "does not match"
          }
        })

      assert result =~ "Save Password"
      assert result =~ "should be at least 12 character(s)"
      assert result =~ "does not match password"
    end

    test "renders errors with invalid data (phx-submit)", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/admins/settings")

      result =
        lv
        |> form("#password_form", %{
          "admin" => %{
            "password" => "too short",
            "password_confirmation" => "does not match"
          }
        })
        |> render_submit()

      assert result =~ "Save Password"
      assert result =~ "should be at least 12 character(s)"
      assert result =~ "does not match password"
    end
  end
end
