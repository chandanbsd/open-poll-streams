# Creates the polls and their options.
defmodule OpenPollStreams.Repo.Migrations.CreatePolls do
  use Ecto.Migration

  def change do
    create table(:polls, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :question, :string, size: 300, null: false
      add :results_visibility, :string, null: false
      add :closes_at, :utc_datetime_usec
      add :closed_at, :utc_datetime_usec
      add :admin_id, references(:admins, type: :binary_id, on_delete: :restrict), null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:polls, [:admin_id])
    create index(:polls, [:inserted_at])

    create table(:poll_options) do
      add :poll_id, references(:polls, type: :binary_id, on_delete: :delete_all), null: false
      add :label, :string, size: 120, null: false
      add :position, :integer, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:poll_options, [:poll_id, :position])
  end
end
