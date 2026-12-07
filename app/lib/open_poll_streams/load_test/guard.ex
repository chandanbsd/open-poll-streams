# Refuses any load-test target that is not localhost, 127.0.0.1 or app.
defmodule OpenPollStreams.LoadTest.Guard do
  @moduledoc """
  Keeps the load test on this machine (standard `load-testing.md`: a load test
  against a hosted server, such as one on Vultr, needs the Software Engineer's
  go, because it can cost money).

  A URL is local only when its parsed host is exactly `localhost`,
  `127.0.0.1` or `app` (the compose service name), compared without regard to
  ASCII case. The scheme must be `http` or `https`, the URL must carry no user
  information, and its port, if any, must be digits. Everything else is
  hosted, including other spellings of the loopback address, which the plan
  does not list.

  The one way to aim the tool at a hosted server is the environment variable
  `LOADTEST_ALLOW_HOSTED` set to `go_value/0`. Only the Software Engineer sets
  it. Nothing in this repository, no script, compose file or test, sets it.
  """

  @local_hosts ["localhost", "127.0.0.1", "app"]
  @go_value "yes-the-software-engineer-said-go"

  @typedoc """
  What the guard decides. `:local` is a URL on this machine, `:hosted_allowed`
  a hosted URL that the go value unlocked.
  """
  @type verdict ::
          :local
          | :hosted_allowed
          | {:error, :hosted_without_go}
          | {:error, :not_a_url}

  @doc "The value `LOADTEST_ALLOW_HOSTED` must have to unlock a hosted target."
  @spec go_value() :: String.t()
  def go_value, do: @go_value

  @doc """
  True only for an `http` or `https` URL whose host is `localhost`,
  `127.0.0.1` or `app`, without user information and with no port or a numeric
  one. The rule is an exact match on the parsed host, never a substring.
  """
  @spec local?(term) :: boolean
  def local?(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host, authority: authority, userinfo: nil}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        ascii_downcase(host) in @local_hosts and plain_authority?(authority, host)

      _ ->
        false
    end
  end

  def local?(_not_a_string), do: false

  @doc """
  Decides whether `url` may be used, given the value of `LOADTEST_ALLOW_HOSTED`
  (or `nil` when it is not set).

  A URL that is not an `http` or `https` URL with a host is refused whatever
  the value is, because there is nothing to connect to.
  """
  @spec check(term, String.t() | nil) :: verdict
  def check(url, allow_hosted_value) do
    cond do
      local?(url) -> :local
      not http_url_with_host?(url) -> {:error, :not_a_url}
      allow_hosted_value == @go_value -> :hosted_allowed
      true -> {:error, :hosted_without_go}
    end
  end

  # The authority must be the host and, if there is a port, only digits. The
  # parser drops a port it cannot read and parses "host:" and "host:a:b" as
  # a host, so a malformed authority is refused instead of guessed at.
  defp plain_authority?(authority, host) do
    authority == host or
      (String.starts_with?(authority, host <> ":") and
         digits?(
           binary_part(authority, byte_size(host) + 1, byte_size(authority) - byte_size(host) - 1)
         ))
  end

  defp digits?(""), do: false
  defp digits?(string), do: String.match?(string, ~r/\A[0-9]{1,5}\z/)

  defp http_url_with_host?(url) when is_binary(url) do
    match?(
      %URI{scheme: scheme, host: host}
      when scheme in ["http", "https"] and is_binary(host) and host != "",
      URI.parse(url)
    )
  end

  defp http_url_with_host?(_not_a_string), do: false

  # ASCII only: Unicode case folding must never turn a look-alike into a local name.
  defp ascii_downcase(host) do
    for <<char <- host>>, into: "", do: <<if(char in ?A..?Z, do: char + 32, else: char)>>
  end
end
