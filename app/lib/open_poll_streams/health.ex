# The database check behind GET /health.
defmodule OpenPollStreams.Health do
  @moduledoc """
  The application's health check: can it still reach its database?

  `check/0` runs `SELECT 1` through the repo set under the `:health_repo`
  application key (`OpenPollStreams.Repo` when unset; tests point it at
  stand-ins). It never raises or exits.

  The query gets two seconds, so a database that accepts the connection and
  then hangs cannot hang the caller. Waiting for a free connection is bounded
  by the pool's own queue settings instead (`:queue_target` and
  `:queue_interval`), not by this timeout: with the database down, the answer
  is an error after a few seconds.
  """

  @timeout_ms 2_000

  @doc """
  Returns `:ok` when the database answers, or `{:error, reason}` when it does
  not: the error the query returned, the exception it raised or the reason it
  exited with.
  """
  @spec check() :: :ok | {:error, term()}
  def check do
    case repo().query("SELECT 1", [], timeout: @timeout_ms) do
      {:ok, _result} -> :ok
      {:error, reason} -> {:error, reason}
    end
  rescue
    exception -> {:error, exception}
  catch
    :exit, reason -> {:error, reason}
  end

  defp repo, do: Application.get_env(:open_poll_streams, :health_repo, OpenPollStreams.Repo)
end
