# Tests of what runtime.exs requires and defaults.
defmodule OpenPollStreams.RuntimeConfigTest do
  # The process environment is global, so this module runs alone (async: false) and puts every
  # variable that config/runtime.exs reads back exactly as it found it.
  use ExUnit.Case, async: false

  @runtime_exs Path.expand("../../config/runtime.exs", __DIR__)
  @env_names ~w(DATABASE_URL SECRET_KEY_BASE PHX_HOST PHX_SERVER PORT POOL_SIZE ECTO_IPV6 DNS_CLUSTER_QUERY)

  setup do
    saved = Map.new(@env_names, &{&1, System.get_env(&1)})

    on_exit(fn ->
      for {name, value} <- saved do
        if value, do: System.put_env(name, value), else: System.delete_env(name)
      end
    end)

    # Start from a bare environment, then give the production block what it always needs.
    Enum.each(@env_names, &System.delete_env/1)
    System.put_env("DATABASE_URL", "ecto://user:pass@127.0.0.1/open_poll_streams_prod")
    System.put_env("SECRET_KEY_BASE", String.duplicate("a", 64))

    :ok
  end

  defp read_runtime(env), do: Config.Reader.read!(@runtime_exs, env: env)

  defp endpoint_config(config) do
    config
    |> Keyword.fetch!(:open_poll_streams)
    |> Keyword.fetch!(OpenPollStreamsWeb.Endpoint)
  end

  describe "PHX_HOST in production" do
    test "unset raises, and the message says what is missing, what it is for and an example" do
      error = assert_raise RuntimeError, fn -> read_runtime(:prod) end

      assert error.message =~ "environment variable PHX_HOST is missing"
      assert error.message =~ "origin"
      assert error.message =~ "live updates"
      assert error.message =~ "For example: poll.example.com"
    end

    test "empty raises the same way" do
      System.put_env("PHX_HOST", "")

      error = assert_raise RuntimeError, fn -> read_runtime(:prod) end
      assert error.message =~ "environment variable PHX_HOST is missing"
    end

    test "only spaces raises the same way" do
      for blank <- ["   ", "\t", " \n "] do
        System.put_env("PHX_HOST", blank)

        error = assert_raise RuntimeError, fn -> read_runtime(:prod) end
        assert error.message =~ "environment variable PHX_HOST is missing"
      end
    end

    test "never falls back to example.com" do
      assert_raise RuntimeError, fn -> read_runtime(:prod) end
      System.put_env("PHX_HOST", "")
      assert_raise RuntimeError, fn -> read_runtime(:prod) end
    end

    test "set is used as the endpoint's host" do
      System.put_env("PHX_HOST", "poll.example.org")

      assert [host: "poll.example.org", port: 443, scheme: "https"] =
               read_runtime(:prod) |> endpoint_config() |> Keyword.fetch!(:url)
    end

    test "spaces around a value are not part of the host" do
      System.put_env("PHX_HOST", "  poll.example.org ")

      assert [host: "poll.example.org", port: 443, scheme: "https"] =
               read_runtime(:prod) |> endpoint_config() |> Keyword.fetch!(:url)
    end
  end

  describe "SECRET_KEY_BASE's length in production" do
    setup do
      System.put_env("PHX_HOST", "poll.example.org")
      :ok
    end

    test "63 bytes raises, and the message says the length, the minimum and how to make one" do
      short = "Zq9" <> String.duplicate("x", 60)
      System.put_env("SECRET_KEY_BASE", short)

      error = assert_raise RuntimeError, fn -> read_runtime(:prod) end

      assert error.message =~ "environment variable SECRET_KEY_BASE is too short"
      assert error.message =~ "it has 63 bytes and needs at least 64"
      assert error.message =~ "mix phx.gen.secret"
      assert error.message =~ "openssl rand -hex 32"
      refute error.message =~ "Zq9"
      refute error.message =~ "xxx"
    end

    test "empty raises as too short" do
      System.put_env("SECRET_KEY_BASE", "")

      error = assert_raise RuntimeError, fn -> read_runtime(:prod) end
      assert error.message =~ "it has 0 bytes and needs at least 64"
    end

    test "exactly 64 bytes is accepted" do
      key = String.duplicate("k", 64)
      System.put_env("SECRET_KEY_BASE", key)

      assert read_runtime(:prod) |> endpoint_config() |> Keyword.fetch!(:secret_key_base) == key
    end

    test "bytes are counted, not characters" do
      System.put_env("SECRET_KEY_BASE", String.duplicate("é", 32))
      assert %{} = Map.new(read_runtime(:prod))

      System.put_env("SECRET_KEY_BASE", String.duplicate("é", 31) <> "a")
      error = assert_raise RuntimeError, fn -> read_runtime(:prod) end
      assert error.message =~ "it has 63 bytes"
    end
  end

  describe "the other required production settings still raise" do
    test "SECRET_KEY_BASE" do
      System.put_env("PHX_HOST", "poll.example.org")
      System.delete_env("SECRET_KEY_BASE")

      error = assert_raise RuntimeError, fn -> read_runtime(:prod) end
      assert error.message =~ "environment variable SECRET_KEY_BASE is missing"
    end

    test "DATABASE_URL" do
      System.put_env("PHX_HOST", "poll.example.org")
      System.delete_env("DATABASE_URL")

      error = assert_raise RuntimeError, fn -> read_runtime(:prod) end
      assert error.message =~ "environment variable DATABASE_URL is missing"
    end
  end

  describe "dev and test" do
    test "need none of the production settings, PHX_HOST included" do
      for env <- [:dev, :test] do
        Enum.each(@env_names, &System.delete_env/1)
        assert %{} = Map.new(read_runtime(env))
      end
    end
  end
end
