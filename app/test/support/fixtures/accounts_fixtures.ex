# Test helpers that create administrators.
defmodule OpenPollStreams.AccountsFixtures do
  @moduledoc """
  This module defines test helpers for creating
  entities via the `OpenPollStreams.Accounts` context.
  """

  import Ecto.Query

  alias OpenPollStreams.Accounts
  alias OpenPollStreams.Accounts.Scope

  def unique_admin_email, do: "admin#{System.unique_integer()}@example.com"
  def valid_admin_password, do: "hello world!"

  def valid_admin_attributes(attrs \\ %{}) do
    Enum.into(attrs, %{
      email: unique_admin_email(),
      password: valid_admin_password()
    })
  end

  def admin_fixture(attrs \\ %{}) do
    {:ok, admin} =
      attrs
      |> valid_admin_attributes()
      |> Accounts.create_admin_with_password()

    admin
  end

  def admin_scope_fixture do
    admin = admin_fixture()
    admin_scope_fixture(admin)
  end

  def admin_scope_fixture(admin) do
    Scope.for_admin(admin)
  end

  def override_token_authenticated_at(token, authenticated_at) when is_binary(token) do
    OpenPollStreams.Repo.update_all(
      from(t in Accounts.AdminToken,
        where: t.token == ^token
      ),
      set: [authenticated_at: authenticated_at]
    )
  end

  def offset_admin_token(token, amount_to_add, unit) do
    dt = DateTime.add(DateTime.utc_now(:second), amount_to_add, unit)

    OpenPollStreams.Repo.update_all(
      from(ut in Accounts.AdminToken, where: ut.token == ^token),
      set: [inserted_at: dt, authenticated_at: dt]
    )
  end
end
