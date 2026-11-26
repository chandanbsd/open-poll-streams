# Tests of the release command that creates administrators.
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

  test "an email differing only in case counts as already existing" do
    Release.create_admins(["a@example.com"])

    assert [{"A@Example.com", {:error, :already_exists}}] =
             Release.create_admins(["A@Example.com"])
  end

  test "an invalid email creates nothing" do
    before_count = Repo.aggregate(Accounts.Admin, :count)
    assert [{"nope", {:error, :invalid}}] = Release.create_admins(["nope"])
    assert Repo.aggregate(Accounts.Admin, :count) == before_count
  end

  test "each result is handed to the callback before the next email is attempted" do
    parent = self()

    reporter = fn {email, result} ->
      send(parent, {:reported, email, result})
      if email == "b@example.com", do: raise("database went away")
    end

    assert_raise RuntimeError, "database went away", fn ->
      Release.create_admins(["a@example.com", "b@example.com", "c@example.com"], reporter)
    end

    assert_received {:reported, "a@example.com", {:ok, pw}}
    assert Accounts.get_admin_by_email_and_password("a@example.com", pw)
    refute_received {:reported, "c@example.com", _}
    refute Repo.get_by(Accounts.Admin, email: "c@example.com")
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
