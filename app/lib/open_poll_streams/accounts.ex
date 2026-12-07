# Administrators: look-up by email and password, creation, password change and session tokens.
defmodule OpenPollStreams.Accounts do
  @moduledoc """
  The Accounts context.
  """

  import Ecto.Query, warn: false
  alias OpenPollStreams.Repo

  alias OpenPollStreams.Accounts.{Admin, AdminToken}

  ## Database getters

  @doc """
  Gets a admin by email.

  The email column is case-insensitive, so the case of the email does not matter.

  ## Examples

      iex> get_admin_by_email("foo@example.com")
      %Admin{}

      iex> get_admin_by_email("unknown@example.com")
      nil

  """
  def get_admin_by_email(email) when is_binary(email), do: Repo.get_by(Admin, email: email)

  @doc """
  Gets a admin by email and password.

  ## Examples

      iex> get_admin_by_email_and_password("foo@example.com", "correct_password")
      %Admin{}

      iex> get_admin_by_email_and_password("foo@example.com", "invalid_password")
      nil

  """
  def get_admin_by_email_and_password(email, password)
      when is_binary(email) and is_binary(password) do
    admin = get_admin_by_email(email)
    if Admin.valid_password?(admin, password), do: admin
  end

  @doc """
  Gets a single admin.

  Raises `Ecto.NoResultsError` if the Admin does not exist.

  ## Examples

      iex> get_admin!(123)
      %Admin{}

      iex> get_admin!(456)
      ** (Ecto.NoResultsError)

  """
  def get_admin!(id), do: Repo.get!(Admin, id)

  ## Admin creation

  @doc """
  Creates an admin that is already confirmed, with a password.

  There is no sign-up: admins are created by the release command `bin/create_admins`.
  The email is never sent to, so there is nothing to confirm by email.

  ## Examples

      iex> create_admin_with_password(%{email: "a@example.com", password: "a-long-password-1"})
      {:ok, %Admin{}}

      iex> create_admin_with_password(%{email: "bad"})
      {:error, %Ecto.Changeset{}}

  """
  def create_admin_with_password(attrs) do
    %Admin{}
    |> Admin.email_changeset(attrs)
    |> Admin.password_changeset(attrs)
    |> Admin.confirm_changeset()
    |> Repo.insert()
  end

  ## Settings

  @doc """
  Checks whether the admin is in sudo mode.

  The admin is in sudo mode when the last authentication was done no further
  than 20 minutes ago. The limit can be given as second argument in minutes.
  """
  def sudo_mode?(admin, minutes \\ -20)

  def sudo_mode?(%Admin{authenticated_at: ts}, minutes) when is_struct(ts, DateTime) do
    DateTime.after?(ts, DateTime.utc_now() |> DateTime.add(minutes, :minute))
  end

  def sudo_mode?(_admin, _minutes), do: false

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the admin password.

  See `OpenPollStreams.Accounts.Admin.password_changeset/3` for a list of supported options.

  ## Examples

      iex> change_admin_password(admin)
      %Ecto.Changeset{data: %Admin{}}

  """
  def change_admin_password(admin, attrs \\ %{}, opts \\ []) do
    Admin.password_changeset(admin, attrs, opts)
  end

  @doc """
  Updates the admin password.

  Returns a tuple with the updated admin, as well as a list of expired tokens.

  ## Examples

      iex> update_admin_password(admin, %{password: ...})
      {:ok, {%Admin{}, [...]}}

      iex> update_admin_password(admin, %{password: "too short"})
      {:error, %Ecto.Changeset{}}

  """
  def update_admin_password(admin, attrs) do
    admin
    |> Admin.password_changeset(attrs)
    |> update_admin_and_delete_all_tokens()
  end

  ## Session

  @doc """
  Generates a session token.
  """
  def generate_admin_session_token(admin) do
    {token, admin_token} = AdminToken.build_session_token(admin)
    Repo.insert!(admin_token)
    token
  end

  @doc """
  Gets the admin with the given signed token.

  If the token is valid `{admin, token_inserted_at}` is returned, otherwise `nil` is returned.
  """
  def get_admin_by_session_token(token) do
    {:ok, query} = AdminToken.verify_session_token_query(token)
    Repo.one(query)
  end

  @doc """
  Deletes the signed token with the given context.
  """
  def delete_admin_session_token(token) do
    Repo.delete_all(from(AdminToken, where: [token: ^token, context: "session"]))
    :ok
  end

  ## Token helper

  defp update_admin_and_delete_all_tokens(changeset) do
    Repo.transact(fn ->
      with {:ok, admin} <- Repo.update(changeset) do
        tokens_to_expire = Repo.all_by(AdminToken, admin_id: admin.id)

        Repo.delete_all(
          from(t in AdminToken, where: t.id in ^Enum.map(tokens_to_expire, & &1.id))
        )

        {:ok, {admin, tokens_to_expire}}
      end
    end)
  end
end
