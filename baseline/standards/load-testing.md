# Load test locally, and gate hosted load tests by hand

## End result
Load tests (`mix poll.loadtest` and `deploy/loadtest/run.sh`) run only against local Podman containers (`localhost`, `127.0.0.1`, or `app`). `OpenPollStreams.LoadTest.Guard` rejects any hosted target unless the Software Engineer explicitly exports `LOADTEST_ALLOW_HOSTED=yes-the-software-engineer-said-go`.

## Snippets
```elixir
# app/lib/open_poll_streams/load_test/guard.ex
@local_hosts ["localhost", "127.0.0.1", "app"]
```

## Exceptions
A hosted load test approved explicitly by the Software Engineer setting `LOADTEST_ALLOW_HOSTED`.
