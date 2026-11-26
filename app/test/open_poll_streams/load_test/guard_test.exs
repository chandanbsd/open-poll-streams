# Tests of the load test's host guard, including look-alike hosts.
defmodule OpenPollStreams.LoadTest.GuardTest do
  # The guard keeps the load test on this machine (standard load-testing.md).
  # These tests never put LOADTEST_ALLOW_HOSTED in the environment: the
  # unlocking value is handed to the pure `check/2` as an argument, and the
  # setup below fails the run if the variable is set by whoever starts it.
  use ExUnit.Case, async: true

  alias OpenPollStreams.LoadTest.Guard

  setup_all do
    assert System.get_env("LOADTEST_ALLOW_HOSTED") == nil,
           "LOADTEST_ALLOW_HOSTED is set in the environment; unset it before running these tests"

    :ok
  end

  describe "local?/1" do
    test "accepts localhost, 127.0.0.1 and app (the compose service name)" do
      assert Guard.local?("http://localhost:4000")
      assert Guard.local?("http://127.0.0.1:4000")
      assert Guard.local?("http://app:4000")
    end

    test "accepts the same hosts with a path, a query, another scheme case or no port" do
      assert Guard.local?("http://localhost")
      assert Guard.local?("http://app:4000/p/abc?x=1#frag")
      assert Guard.local?("HTTP://app:4000")
      assert Guard.local?("https://localhost:4443")
    end

    test "matches the host case-insensitively, because host names are" do
      assert Guard.local?("http://LOCALHOST:4000")
      assert Guard.local?("http://App:4000")
    end

    test "refuses a hosted URL" do
      refute Guard.local?("https://example.com")
      refute Guard.local?("http://203.0.113.10:4000")
      refute Guard.local?("https://vultr.example.net/p/abc")
    end

    test "refuses a hostile host that only contains a local name" do
      refute Guard.local?("http://localhost.evil.com")
      refute Guard.local?("http://127.0.0.1.evil.com")
      refute Guard.local?("http://app.evil.com")
      refute Guard.local?("http://evil-localhost.com")
      refute Guard.local?("http://myapp:4000")
    end

    test "refuses a name that only looks like a local one" do
      # A trailing dot, an encoded dot, a null byte, a tab, a look-alike letter.
      refute Guard.local?("http://localhost.:4000")
      refute Guard.local?("http://localhost%2e.evil.com")
      refute Guard.local?("http://localhost\0.evil.com")
      refute Guard.local?("http://local\thost")
      refute Guard.local?("http://ⓛocalhost")
      refute Guard.local?("http://localhost :4000")
    end

    test "refuses other spellings of the loopback address, which the plan does not list" do
      refute Guard.local?("http://[::1]:4000")
      refute Guard.local?("http://127.1")
      refute Guard.local?("http://0x7f.0.0.1")
      refute Guard.local?("http://[::ffff:127.0.0.1]")
      refute Guard.local?("http://0.0.0.0:4000")
    end

    test "refuses any URL with user information, so no parser can read the host differently" do
      # The parsed host is evil.com, and the exact-host rule refuses it.
      refute Guard.local?("http://localhost@evil.com")
      # The parsed host is localhost; the user information is evil.com. The
      # host rule alone would accept it. It is refused anyway: a load test
      # needs no credentials, and this is the classic confusion.
      refute Guard.local?("http://evil.com@localhost")
      refute Guard.local?("http://evil.com@localhost:4000")
      refute Guard.local?("http://app\\@evil.com")
      refute Guard.local?("http://evil.com\\@localhost")
    end

    test "refuses a URL where the local name is only in the fragment, the query or the path" do
      refute Guard.local?("http://evil.com#@localhost")
      refute Guard.local?("http://evil.com?@localhost")
      refute Guard.local?("http://evil.com/localhost")
      refute Guard.local?("http://evil.com/http://localhost")
    end

    test "refuses a port that is not a number, which the parser would silently drop" do
      refute Guard.local?("http://localhost:abc")
      refute Guard.local?("http://localhost:")
      refute Guard.local?("http://localhost:4000:5000")
    end

    test "refuses a URL with no host, a scheme other than http and https, or no scheme" do
      refute Guard.local?("http://")
      refute Guard.local?("http:///p")
      refute Guard.local?("ftp://localhost")
      refute Guard.local?("ws://localhost:4000")
      refute Guard.local?("file://localhost/etc/passwd")
      refute Guard.local?("//localhost")
      refute Guard.local?("localhost")
      refute Guard.local?("localhost:4000")
      refute Guard.local?("/p/abc")
    end

    test "refuses the empty string, whitespace, and what is not a string" do
      refute Guard.local?("")
      refute Guard.local?(" ")
      refute Guard.local?(" http://localhost")
      refute Guard.local?("http://localhost ")
      refute Guard.local?(nil)
      refute Guard.local?(:localhost)
      refute Guard.local?(~c"http://localhost")
    end
  end

  describe "check/2" do
    test "a local URL passes with or without the go value" do
      assert Guard.check("http://app:4000", nil) == :local
      assert Guard.check("http://localhost:4000", "") == :local
      assert Guard.check("http://127.0.0.1:4000", Guard.go_value()) == :local
    end

    test "a hosted URL is refused without the go value" do
      assert Guard.check("https://example.com", nil) == {:error, :hosted_without_go}
      assert Guard.check("http://localhost.evil.com", nil) == {:error, :hosted_without_go}
      assert Guard.check("http://evil.com@localhost", nil) == {:error, :hosted_without_go}
    end

    test "a hosted URL is allowed only with exactly the Software Engineer's go value" do
      assert Guard.go_value() == "yes-the-software-engineer-said-go"
      assert Guard.check("https://example.com", Guard.go_value()) == :hosted_allowed
    end

    test "anything near the go value is a refusal" do
      for near <- [
            "",
            "yes",
            "true",
            "1",
            "go",
            " " <> Guard.go_value(),
            Guard.go_value() <> " ",
            Guard.go_value() <> "\n",
            String.upcase(Guard.go_value()),
            String.slice(Guard.go_value(), 0..-2//1)
          ] do
        assert Guard.check("https://example.com", near) == {:error, :hosted_without_go},
               "accepted #{inspect(near)}"
      end
    end

    test "what is not a URL with a host is refused even with the go value" do
      for bad <- ["", "localhost", "example.com", "http://", "ftp://example.com", "//example.com"] do
        assert Guard.check(bad, Guard.go_value()) == {:error, :not_a_url},
               "accepted #{inspect(bad)}"
      end

      assert Guard.check(nil, Guard.go_value()) == {:error, :not_a_url}
    end
  end

  describe "the mix task" do
    alias Mix.Tasks.Poll.Loadtest

    @valid ~w(--poll 8c1f3a52-0b7e-4a5e-9d57-3f0b6a9d1e11 --viewers 10 --answers-per-second 2 --duration 5)

    test "refuses a hosted URL without the go variable" do
      error =
        assert_raise Mix.Error, fn ->
          Loadtest.run(["--url", "https://example.com"] ++ @valid)
        end

      assert error.message =~ "hosted"
      assert error.message =~ "LOADTEST_ALLOW_HOSTED"
    end

    test "checks the URL before anything else: a hosted URL is refused even when the other options are wrong" do
      for args <- [
            ["--url", "https://example.com"],
            ["--url", "https://example.com", "--viewers", "not a number"],
            ["--url", "http://localhost.evil.com:4000", "--duration", "-5"],
            ["--url", "http://evil.com@localhost:4000", "--poll", "x"],
            ["--url", "http://[::1]:4000"] ++ @valid
          ] do
        error = assert_raise Mix.Error, fn -> Loadtest.run(args) end
        assert error.message =~ "hosted", "wrong error for #{inspect(args)}: #{error.message}"
      end
    end

    test "refuses a URL that is not an http or https URL with a host" do
      for url <- ["", "localhost:4000", "ftp://localhost", "http://"] do
        error = assert_raise Mix.Error, fn -> Loadtest.run(["--url", url] ++ @valid) end
        assert error.message =~ "not an http", "wrong error for #{inspect(url)}: #{error.message}"
      end
    end

    test "needs --url" do
      error = assert_raise Mix.Error, fn -> Loadtest.run(@valid) end
      assert error.message =~ "--url"
    end

    test "rejects options it does not know and values it cannot use, for a local URL" do
      local = ["--url", "http://app:4000"]
      poll = ["--poll", "8c1f3a52-0b7e-4a5e-9d57-3f0b6a9d1e11"]

      assert_raise Mix.Error, ~r/--nope/, fn ->
        Loadtest.run(
          local ++ poll ++ ~w(--viewers 1 --answers-per-second 1 --duration 1 --nope 1)
        )
      end

      assert_raise Mix.Error, ~r/--poll/, fn ->
        Loadtest.run(
          local ++ ~w(--poll not-a-uuid --viewers 1 --answers-per-second 1 --duration 1)
        )
      end

      assert_raise Mix.Error, ~r/--viewers/, fn ->
        Loadtest.run(local ++ poll ++ ~w(--viewers 0 --answers-per-second 1 --duration 1))
      end

      assert_raise Mix.Error, ~r/--duration/, fn ->
        Loadtest.run(local ++ poll ++ ~w(--viewers 1 --answers-per-second 1))
      end

      assert_raise Mix.Error, ~r/--answers-per-second/, fn ->
        Loadtest.run(local ++ poll ++ ~w(--viewers 1 --answers-per-second -1 --duration 1))
      end

      assert_raise Mix.Error, ~r/--public-host/, fn ->
        Loadtest.run(
          local ++
            poll ++
            [
              "--viewers",
              "1",
              "--answers-per-second",
              "1",
              "--duration",
              "1",
              "--public-host",
              "a\r\nX: y"
            ]
        )
      end
    end

    test "loads the configuration only: it asks Mix for app.config and never for app.start" do
      # `mix poll.loadtest` runs in the loadtest compose service with MIX_ENV=dev.
      # If it started the application, the Repo would look for a dev database
      # that is not there. The task runs only these requirements first.
      assert Mix.Task.requirements(Loadtest) == ["app.config"]
    end
  end
end
