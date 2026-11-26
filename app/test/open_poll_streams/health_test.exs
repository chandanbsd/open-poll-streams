# Tests of the health check with a working and a failing database.
defmodule OpenPollStreams.HealthTest do
  # async: false: the tests point the check at stand-in repos through the
  # application environment, which every test shares.
  use OpenPollStreams.DataCase, async: false

  alias OpenPollStreams.Health
  alias OpenPollStreams.HealthRepos

  describe "check/0" do
    test "is :ok when the database answers" do
      assert Health.check() == :ok
    end

    test "asks the configured repo for SELECT 1 and gives up quickly" do
      HealthRepos.put(HealthRepos.Ok)

      assert Health.check() == :ok

      assert_received {:health_query, "SELECT 1", [], opts}
      assert opts[:timeout] in 1..5_000
    end

    test "returns the reason when the query fails" do
      HealthRepos.put(HealthRepos.Error)

      assert Health.check() == {:error, :boom}
    end

    test "returns the exception instead of raising when the query raises" do
      HealthRepos.put(HealthRepos.Raising)

      assert {:error, %RuntimeError{message: "boom"}} = Health.check()
    end

    test "returns the exit reason instead of exiting when the query exits" do
      HealthRepos.put(HealthRepos.Exiting)

      assert Health.check() == {:error, :boom}
    end
  end
end
