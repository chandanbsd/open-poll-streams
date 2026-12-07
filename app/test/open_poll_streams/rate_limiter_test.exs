# Tests of the hit counter and its sweep.
defmodule OpenPollStreams.RateLimiterTest do
  # Not async: ConnCase setup calls reset_all/0, which would clear these keys mid-test.
  use ExUnit.Case, async: false

  alias OpenPollStreams.RateLimiter

  defp unique_key, do: {:test, System.unique_integer([:positive])}

  test "allows limit hits in a window and then refuses" do
    key = unique_key()
    for _ <- 1..5, do: assert(:ok = RateLimiter.hit(key, 5, 60_000, 0))
    assert {:error, :rate_limited, 59_999} = RateLimiter.hit(key, 5, 60_000, 1)
  end

  test "a new window allows again" do
    key = unique_key()
    for _ <- 1..5, do: assert(:ok = RateLimiter.hit(key, 5, 60_000, 0))
    assert {:error, :rate_limited, _} = RateLimiter.hit(key, 5, 60_000, 59_999)
    assert :ok = RateLimiter.hit(key, 5, 60_000, 60_000)
  end

  test "keys are independent" do
    a = unique_key()
    b = unique_key()
    for _ <- 1..5, do: assert(:ok = RateLimiter.hit(a, 5, 60_000, 0))
    assert {:error, :rate_limited, _} = RateLimiter.hit(a, 5, 60_000, 1)
    assert :ok = RateLimiter.hit(b, 5, 60_000, 1)
  end

  test "reset clears one key" do
    key = unique_key()
    for _ <- 1..5, do: assert(:ok = RateLimiter.hit(key, 5, 60_000, 0))
    assert :ok = RateLimiter.reset(key)
    assert :ok = RateLimiter.hit(key, 5, 60_000, 1)
  end

  test "the sweep deletes only expired keys" do
    expired = unique_key()
    live = unique_key()
    RateLimiter.hit(expired, 5, 1_000, 0)
    RateLimiter.hit(live, 5, 1_000_000, 0)
    assert :ok = RateLimiter.sweep(2_000)
    assert :ets.lookup(RateLimiter, expired) == []
    assert [_] = :ets.lookup(RateLimiter, live)
  end
end
