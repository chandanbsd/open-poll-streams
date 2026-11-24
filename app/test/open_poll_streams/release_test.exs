defmodule OpenPollStreams.ReleaseTest do
  use OpenPollStreams.DataCase, async: false

  import ExUnit.CaptureIO

  alias OpenPollStreams.Accounts
  alias OpenPollStreams.Release

  setup do
    previous = System.get_env("ADMIN_EMAILS")

    on_exit(fn ->
      if previous,
        do: System.put_env("ADMIN_EMAILS", previous),
        else: System.delete_env("ADMIN_EMAILS")
    end)
  end

  test "creates a confirmed admin per email and returns a 20-character one-time password" do
    [{"a@example.com", {:ok, pw}}] = Release.create_admins(["a@example.com"])
    assert String.length(pw) == 20
    assert Accounts.get_admin_by_email_and_password("a@example.com", pw)
  end

  test "an email that already has an admin is skipped" do
    Release.create_admins(["a@example.com"])

    assert [{"a@example.com", {:error, :already_exists}}] =
             Release.create_admins(["a@example.com"])
  end

  test "an invalid email creates nothing" do
    assert [{"nope", {:error, :invalid}}] = Release.create_admins(["nope"])
  end

  test "create_admins_from_env prints each new admin once" do
    Release.create_admins(["old@example.com"])
    System.put_env("ADMIN_EMAILS", " new@example.com, old@example.com ,, nope, ")

    output = capture_io(fn -> assert :ok = Release.create_admins_from_env() end)

    assert [[_, pw]] = Regex.scan(~r/^new@example\.com: (\S{20})$/m, output)
    assert Accounts.get_admin_by_email_and_password("new@example.com", pw)
    assert output =~ "old@example.com: skipped, already exists"
    assert output =~ "nope: skipped, invalid email"
    refute output =~ ~r/old@example\.com: \S{20}/
  end

  test "create_admins_from_env does nothing when ADMIN_EMAILS is unset or blank" do
    System.delete_env("ADMIN_EMAILS")
    assert "" == capture_io(fn -> assert :ok = Release.create_admins_from_env() end)
    System.put_env("ADMIN_EMAILS", "  , ")
    assert "" == capture_io(fn -> assert :ok = Release.create_admins_from_env() end)
  end
end
