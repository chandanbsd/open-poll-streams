# The load test's small keep-alive HTTP client with a cookie jar.
if Code.ensure_loaded?(Mint.WebSocket) do
  defmodule OpenPollStreams.LoadTest.Http do
    @moduledoc """
    The small blocking HTTP/1.1 client the load test needs: one keep-alive
    connection, one request at a time, and a cookie jar. It sits on Mint in
    passive mode, so the process that owns the connection decides when to read.

    Compiled only where `mint_web_socket` is a dependency (dev and test), so
    the production release holds no load-test client (see
    `OpenPollStreams.LoadTest.Viewer`).

    `connect/2` refuses a URL the guard does not call local, unless the caller
    passes `allow_hosted: true`, which only the task does, and only after the
    guard has accepted `LOADTEST_ALLOW_HOSTED`. This is a second line behind
    the task's own check.
    """

    alias OpenPollStreams.LoadTest.Guard

    @type conn :: Mint.HTTP.t()
    @type response :: %{status: pos_integer, headers: [{String.t(), String.t()}], body: binary}

    @doc "Opens a passive HTTP/1 connection to the host and port of `url`."
    @spec connect(String.t(), keyword) :: {:ok, conn} | {:error, term}
    def connect(url, opts \\ []) do
      go = if Keyword.get(opts, :allow_hosted, false), do: Guard.go_value()

      case Guard.check(url, go) do
        {:error, _} ->
          {:error, :hosted_refused}

        _local_or_allowed ->
          %URI{scheme: scheme, host: host, port: port} = URI.parse(url)

          case Mint.HTTP.connect(String.to_existing_atom(scheme), host, port,
                 mode: :passive,
                 protocols: [:http1],
                 transport_opts: [timeout: Keyword.get(opts, :timeout, 15_000)]
               ) do
            {:ok, conn} -> {:ok, conn}
            {:error, reason} -> {:error, reason}
          end
      end
    end

    @doc """
    Sends one request and reads the whole response. A reply is returned with
    the connection, which can be used again.
    """
    @spec request(conn, String.t(), String.t(), [{String.t(), String.t()}], iodata | nil, timeout) ::
            {:ok, conn, response} | {:error, conn, term}
    def request(conn, method, path, headers, body \\ nil, timeout \\ 15_000) do
      case Mint.HTTP.request(conn, method, path, headers, body) do
        {:ok, conn, ref} -> await(conn, ref, timeout, %{status: nil, headers: [], body: []})
        {:error, conn, reason} -> {:error, conn, reason}
      end
    end

    defp await(conn, ref, timeout, acc) do
      case Mint.HTTP.recv(conn, 0, timeout) do
        {:ok, conn, responses} ->
          case Enum.reduce(responses, {:cont, acc}, &collect(&1, ref, &2)) do
            {:done, acc} ->
              {:ok, conn, %{acc | body: acc.body |> Enum.reverse() |> IO.iodata_to_binary()}}

            {:cont, acc} ->
              await(conn, ref, timeout, acc)
          end

        {:error, conn, reason, _responses} ->
          {:error, conn, reason}
      end
    end

    defp collect({:status, ref, status}, ref, {state, acc}), do: {state, %{acc | status: status}}

    defp collect({:headers, ref, headers}, ref, {state, acc}),
      do: {state, %{acc | headers: acc.headers ++ headers}}

    defp collect({:data, ref, data}, ref, {state, acc}),
      do: {state, %{acc | body: [data | acc.body]}}

    defp collect({:done, ref}, ref, {_state, acc}), do: {:done, acc}
    defp collect(_other, _ref, state), do: state

    @doc """
    Adds the cookies a response sets to the jar (a map of name to value).
    Only `name=value` is kept; a cookie set to an empty value is removed, which
    is how a server expires one.
    """
    @spec put_cookies(%{String.t() => String.t()}, [{String.t(), String.t()}]) :: %{
            String.t() => String.t()
          }
    def put_cookies(jar, headers) do
      for {name, value} <- headers, String.downcase(name) == "set-cookie", reduce: jar do
        jar ->
          [pair | _attributes] = String.split(value, ";", parts: 2)

          case String.split(pair, "=", parts: 2) do
            [cookie, ""] when cookie != "" ->
              Map.delete(jar, String.trim(cookie))

            [cookie, content] when cookie != "" ->
              Map.put(jar, String.trim(cookie), String.trim(content))

            _not_a_cookie ->
              jar
          end
      end
    end

    @doc "The `cookie` request header for a jar, or `nil` when the jar is empty."
    @spec cookie_header(%{String.t() => String.t()}) :: String.t() | nil
    def cookie_header(jar) when map_size(jar) == 0, do: nil

    def cookie_header(jar),
      do: Enum.map_join(jar, "; ", fn {name, value} -> name <> "=" <> value end)

    @doc "An `application/x-www-form-urlencoded` body for a list of pairs."
    @spec form_body([{String.t(), String.t()}]) :: String.t()
    def form_body(pairs), do: URI.encode_query(pairs, :www_form)
  end
end
