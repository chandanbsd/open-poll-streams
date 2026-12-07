# The commands that run in a release without Mix: migrate, create administrators, reset a password.
defmodule OpenPollStreams.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.
  """
  @app :open_poll_streams

  alias OpenPollStreams.Accounts

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  @doc """
  Creates a confirmed admin for each email, each with a one-time password.

  Returns one `{email, result}` per email, where result is `{:ok, password}`,
  `{:error, :already_exists}` or `{:error, :invalid}`. Needs a started repo.

  `on_result` is called with each `{email, result}` right after it is produced,
  before the next email is attempted.
  """
  def create_admins(emails, on_result \\ fn _ -> :ok end) do
    Enum.map(emails, fn email ->
      entry = {email, create_admin(email)}
      on_result.(entry)
      entry
    end)
  end

  @doc """
  Creates an admin for each email in `ADMIN_EMAILS` (comma separated).

  Prints `email: password` once per new admin. Skipped or invalid emails
  print a line naming the email and the reason, never a password.
  """
  def create_admins_from_env do
    load_app()

    emails =
      "ADMIN_EMAILS"
      |> System.get_env("")
      |> String.split(",")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    for repo <- repos() do
      {:ok, _, _} =
        Ecto.Migrator.with_repo(repo, fn _repo ->
          create_admins(emails, fn {email, result} -> report(email, result) end)
        end)
    end

    :ok
  end

  @doc """
  Gives the admin with `email` a new random password and ends all of their sessions.

  Returns `{:ok, password}`, or `{:error, :not_found}` when no admin has the email, in
  which case nothing is changed. Needs a started repo.
  """
  def reset_admin_password(email) do
    case Accounts.get_admin_by_email(email) do
      nil ->
        {:error, :not_found}

      admin ->
        password = generate_password()
        # Stores the hash and deletes the admin's session tokens in one transaction.
        {:ok, _} = Accounts.update_admin_password(admin, %{password: password})
        {:ok, password}
    end
  end

  @doc """
  Resets the password of the admin whose email is in `RESET_ADMIN_EMAIL`.

  `bin/reset_admin_password` sets that variable. Prints `email: password` once. With no
  such admin it prints one line on standard error and calls `halt` with 1; with no email
  it prints the usage line and calls `halt` with 2.
  """
  def reset_admin_password_from_env(halt \\ &System.halt/1) do
    case System.get_env("RESET_ADMIN_EMAIL", "") do
      "" ->
        IO.puts(:stderr, "usage: reset_admin_password <email>")
        halt.(2)

      email ->
        load_app()

        for repo <- repos() do
          {:ok, result, _} =
            Ecto.Migrator.with_repo(repo, fn _repo -> reset_admin_password(email) end)

          case result do
            {:ok, _password} ->
              report(email, result)

            {:error, :not_found} ->
              IO.puts(:stderr, "#{email}: no administrator has that email")
              halt.(1)
          end
        end

        :ok
    end
  end

  defp create_admin(email) do
    password = generate_password()

    case Accounts.create_admin_with_password(%{email: email, password: password}) do
      {:ok, _admin} -> {:ok, password}
      {:error, changeset} -> {:error, error_reason(changeset)}
    end
  end

  # 20 URL-safe characters, 120 random bits.
  defp generate_password, do: :crypto.strong_rand_bytes(15) |> Base.url_encode64()

  defp error_reason(changeset) do
    errors = Keyword.get_values(changeset.errors, :email)

    if Enum.any?(errors, fn {_message, opts} ->
         opts[:constraint] == :unique or opts[:validation] == :unsafe_unique
       end),
       do: :already_exists,
       else: :invalid
  end

  defp report(email, {:ok, password}), do: IO.puts("#{email}: #{password}")
  defp report(email, {:error, :already_exists}), do: IO.puts("#{email}: skipped, already exists")
  defp report(email, {:error, :invalid}), do: IO.puts("#{email}: skipped, invalid email")

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # Many platforms require SSL when connecting to the database
    Application.ensure_all_started(:ssl)
    Application.ensure_loaded(@app)
  end
end
