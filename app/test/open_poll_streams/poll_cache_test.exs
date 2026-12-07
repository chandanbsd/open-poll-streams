# Tests of the poll cache: one read per poll, invalidation and races.
defmodule OpenPollStreams.PollCacheTest do
  # async: false: the PollCache process runs the query, so it has to share the
  # test's sandbox connection.
  use OpenPollStreams.DataCase, async: false

  import OpenPollStreams.AccountsFixtures
  import OpenPollStreams.PollsFixtures

  alias OpenPollStreams.PollCache
  alias OpenPollStreams.Polls
  alias OpenPollStreams.Polls.Poll

  setup do
    %{poll: poll_fixture(admin_fixture())}
  end

  # Counts every Repo query made by any process while the test runs.
  defp count_queries do
    test_pid = self()
    handler_id = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler_id,
      [:open_poll_streams, :repo, :query],
      fn _event, _measurements, _metadata, _config -> send(test_pid, :query) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)
  end

  defp drain_queries(acc \\ 0) do
    receive do
      :query -> drain_queries(acc + 1)
    after
      50 -> acc
    end
  end

  test "fetch/1 queries the database once per poll, then serves the cache", %{poll: poll} do
    count_queries()

    assert %Poll{id: id, options: [_, _]} = PollCache.fetch(poll.id)
    assert id == poll.id
    queries = drain_queries()
    assert queries > 0

    assert %Poll{id: ^id} = PollCache.fetch(poll.id)
    assert drain_queries() == 0
  end

  test "fetch/1 returns nil for a malformed id without a query" do
    count_queries()
    assert PollCache.fetch("not-a-uuid") == nil
    assert PollCache.fetch(nil) == nil
    assert drain_queries() == 0
  end

  test "fetch/1 returns nil for an unknown poll and does not cache it" do
    unknown = Ecto.UUID.generate()
    assert PollCache.fetch(unknown) == nil
    assert :ets.lookup(PollCache, unknown) == []
  end

  test "invalidate/1 makes the next fetch read the database again", %{poll: poll} do
    count_queries()
    assert %Poll{} = PollCache.fetch(poll.id)
    first = drain_queries()

    assert :ok = PollCache.invalidate(poll.id)
    assert %Poll{} = PollCache.fetch(poll.id)
    assert drain_queries() == first
  end

  test "simultaneous first fetches cause one database read, not one each", %{poll: poll} do
    count_queries()

    results =
      1..100
      |> Task.async_stream(fn _ -> PollCache.fetch(poll.id) end, max_concurrency: 100)
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.all?(results, &match?(%Poll{}, &1))
    single = drain_queries()
    assert single > 0

    PollCache.invalidate(poll.id)
    assert %Poll{} = PollCache.fetch(poll.id)
    # A single uncontended fetch costs the same as the 100 concurrent ones.
    assert drain_queries() == single
  end

  test "an invalidation during a fill is not undone by the fill", %{poll: poll} do
    test_pid = self()

    # A loader that reads the poll, then holds the fill open until released.
    Application.put_env(:open_poll_streams, :poll_cache_loader, fn id ->
      stale = Polls.get_poll(id)
      send(test_pid, {:read, self()})

      receive do
        :release -> stale
      end
    end)

    on_exit(fn -> Application.delete_env(:open_poll_streams, :poll_cache_loader) end)

    fill = Task.async(fn -> PollCache.fetch(poll.id) end)
    assert_receive {:read, loader}, 1000

    # The poll is closed after the fill read it, then the cache is invalidated.
    # The close is written directly: Polls.close_poll/2 would invalidate itself
    # and queue behind the held fill, which is what the test does by hand below.
    {1, _} =
      Repo.update_all(from(p in Poll, where: p.id == ^poll.id),
        set: [closed_at: DateTime.utc_now()]
      )

    invalidation = Task.async(fn -> PollCache.invalidate(poll.id) end)
    # Nothing waits for the invalidation here: it queues behind the fill.
    early = Task.yield(invalidation, 100)

    send(loader, :release)
    assert %Poll{closed_at: nil} = Task.await(fill)
    # Task.yield consumed the reply if the invalidation finished early.
    assert {:ok, :ok} = early || {:ok, Task.await(invalidation)}

    Application.delete_env(:open_poll_streams, :poll_cache_loader)
    assert %Poll{closed_at: %DateTime{}} = PollCache.fetch(poll.id)
  end
end
