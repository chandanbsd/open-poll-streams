# Tests of the release commands that create administrators and reset a password.
defmodule OpenPollStreams.ReleaseTest do
  use OpenPollStreams.DataCase, async: false

  import ExUnit.CaptureIO
  import ExUnit.CaptureLog
  import OpenPollStreams.AccountsFixtures

  alias OpenPollStreams.Accounts
  alias OpenPollStreams.Release

  @reset_script Path.expand("../../rel/overlays/bin/reset_admin_password", __DIR__)

  setup do
    saved = Map.new(["ADMIN_EMAILS", "RESET_ADMIN_EMAIL"], &{&1, System.get_env(&1)})

    on_exit(fn ->
      for {name, value} <- saved do
        if value, do: System.put_env(name, value), else: System.delete_env(name)
      end
    end)
  end

  defp stored_hash(admin), do: Accounts.get_admin!(admin.id).hashed_password

  # What reset_admin_password_from_env/1 calls in place of System.halt/1.
  defp halt_probe, do: fn status -> send(self(), {:halt, status}) end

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

  describe "reset_admin_password/1" do
    test "gives a new 20-character password that signs in, and the old one no longer does" do
      admin = admin_fixture(email: "a@example.com")
      old_hash = stored_hash(admin)

      assert {:ok, password} = Release.reset_admin_password("a@example.com")

      assert password =~ ~r/\A[A-Za-z0-9_-]{20}\z/
      refute Accounts.get_admin_by_email_and_password("a@example.com", valid_admin_password())
      assert Accounts.get_admin_by_email_and_password("a@example.com", password)

      new_hash = stored_hash(admin)
      assert new_hash != old_hash
      assert String.starts_with?(new_hash, "$2b$")
      assert Bcrypt.verify_pass(password, new_hash)
    end

    test "gives a different password each time" do
      admin_fixture(email: "a@example.com")

      {:ok, first} = Release.reset_admin_password("a@example.com")
      {:ok, second} = Release.reset_admin_password("a@example.com")

      assert first != second
    end

    test "ends every session of that admin and leaves the other admins alone" do
      admin = admin_fixture()
      other = admin_fixture()
      tokens = for _ <- 1..2, do: Accounts.generate_admin_session_token(admin)
      other_token = Accounts.generate_admin_session_token(other)
      other_hash = stored_hash(other)

      assert {:ok, _password} = Release.reset_admin_password(admin.email)

      for token <- tokens, do: refute(Accounts.get_admin_by_session_token(token))
      refute Repo.get_by(Accounts.AdminToken, admin_id: admin.id)

      assert Accounts.get_admin_by_session_token(other_token)
      assert stored_hash(other) == other_hash
      assert Accounts.get_admin_by_email_and_password(other.email, valid_admin_password())
    end

    test "finds the admin whatever the case of the email, as sign-in does" do
      admin_fixture(email: "a@example.com")

      assert {:ok, password} = Release.reset_admin_password("A@Example.COM")
      assert Accounts.get_admin_by_email_and_password("a@example.com", password)
    end

    test "changes nothing when no admin has the email" do
      admin = admin_fixture()
      token = Accounts.generate_admin_session_token(admin)
      hash = stored_hash(admin)
      count = Repo.aggregate(Accounts.Admin, :count)

      assert {:error, :not_found} = Release.reset_admin_password("nobody@example.com")

      assert Repo.aggregate(Accounts.Admin, :count) == count
      assert stored_hash(admin) == hash
      assert Accounts.get_admin_by_session_token(token)
    end
  end

  describe "reset_admin_password_from_env/1" do
    test "prints email: password once on standard output, and nothing on standard error" do
      admin_fixture(email: "a@example.com")
      System.put_env("RESET_ADMIN_EMAIL", "a@example.com")

      {{result, output}, errors} =
        with_io(:stderr, fn ->
          with_io(fn -> Release.reset_admin_password_from_env(halt_probe()) end)
        end)

      assert result == :ok
      assert [_, password] = Regex.run(~r/\Aa@example\.com: (\S{20})\n\z/, output)
      assert errors == ""
      assert Accounts.get_admin_by_email_and_password("a@example.com", password)
      refute_received {:halt, _}
    end

    test "with an unknown email prints one line on standard error and halts with status 1" do
      admin = admin_fixture(email: "a@example.com")
      hash = stored_hash(admin)
      System.put_env("RESET_ADMIN_EMAIL", "nobody@example.com")

      errors =
        capture_io(:stderr, fn ->
          assert "" ==
                   capture_io(fn -> Release.reset_admin_password_from_env(halt_probe()) end)
        end)

      assert errors == "nobody@example.com: no administrator has that email\n"
      assert_received {:halt, 1}
      assert stored_hash(admin) == hash
    end

    test "without an email prints the usage line and halts with status 2" do
      admin = admin_fixture()
      hash = stored_hash(admin)

      for value <- [nil, ""] do
        if value,
          do: System.put_env("RESET_ADMIN_EMAIL", value),
          else: System.delete_env("RESET_ADMIN_EMAIL")

        errors =
          capture_io(:stderr, fn -> Release.reset_admin_password_from_env(halt_probe()) end)

        assert errors == "usage: reset_admin_password <email>\n"
        assert_received {:halt, 2}
      end

      assert stored_hash(admin) == hash
    end

    # config/prod.exs sets the level to :info. Ecto logs a query, with its parameters (the
    # password's hash among them), at :debug only.
    test "logs neither the password nor its hash at the production log level" do
      level = Logger.level()
      Logger.configure(level: :info)
      on_exit(fn -> Logger.configure(level: level) end)

      admin = admin_fixture(email: "a@example.com")
      System.put_env("RESET_ADMIN_EMAIL", "a@example.com")

      {output, log} =
        with_log(fn ->
          capture_io(fn -> Release.reset_admin_password_from_env(halt_probe()) end)
        end)

      [_, password] = Regex.run(~r/: (\S{20})$/m, output)
      refute log =~ password
      refute log =~ stored_hash(admin)
      refute log =~ "$2b$"
    end
  end

  describe "bin/reset_admin_password" do
    test "is an executable shell script that hands the email over in the environment" do
      assert Bitwise.band(File.stat!(@reset_script).mode, 0o111) == 0o111

      script = File.read!(@reset_script)
      assert String.starts_with?(script, "#!/bin/sh\n# ")

      # The email is never written into the Elixir expression, so nothing in it is run.
      assert script =~
               "\nexec ./open_poll_streams eval OpenPollStreams.Release.reset_admin_password_from_env\n"
    end

    test "with no argument, an empty one or two prints the usage line and exits 2" do
      for args <- [[], [""], ["a@example.com", "b@example.com"]] do
        assert {"usage: reset_admin_password <email>\n", 2} =
                 System.cmd(@reset_script, args, stderr_to_stdout: true),
               "arguments: #{inspect(args)}"
      end
    end
  end
end
