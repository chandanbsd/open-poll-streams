# Stand-in repos that make the health check succeed, fail or hang.
defmodule OpenPollStreams.HealthRepos do
  @moduledoc """
  Stand-ins for the repo behind the health check.

  `put/1` points the check at one of them for the rest of the test. The
  setting lives in the application environment, which every test shares, so a
  test that uses it must not be async.
  """

  @key :health_repo

  @doc "Uses `repo` for the health check until the test ends, then restores the old setting."
  def put(repo) do
    previous = Application.fetch_env(:open_poll_streams, @key)
    Application.put_env(:open_poll_streams, @key, repo)

    ExUnit.Callbacks.on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:open_poll_streams, @key, value)
        :error -> Application.delete_env(:open_poll_streams, @key)
      end
    end)
  end
end

defmodule OpenPollStreams.HealthRepos.Ok do
  @moduledoc "Answers like a healthy database and tells the test process what it was asked."

  def query(sql, params, opts) do
    send(self(), {:health_query, sql, params, opts})
    {:ok, %{rows: [[1]], num_rows: 1}}
  end
end

defmodule OpenPollStreams.HealthRepos.Error do
  @moduledoc "Returns an error result, like a database that refuses the query."

  def query(_sql, _params, _opts), do: {:error, :boom}
end

defmodule OpenPollStreams.HealthRepos.Raising do
  @moduledoc "Raises, like a repo that is not configured or a driver that crashes."

  def query(_sql, _params, _opts), do: raise("boom")
end

defmodule OpenPollStreams.HealthRepos.Exiting do
  @moduledoc "Exits, like a call to a pool that is down or does not answer."

  def query(_sql, _params, _opts), do: exit(:boom)
end
