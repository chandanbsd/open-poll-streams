# Starts the supervision tree: repo, PubSub, rate limiter, tally, cache, close timer and endpoint.
defmodule OpenPollStreams.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      OpenPollStreamsWeb.Telemetry,
      OpenPollStreams.Repo,
      {DNSCluster, query: Application.get_env(:open_poll_streams, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: OpenPollStreams.PubSub},
      OpenPollStreams.RateLimiter,
      OpenPollStreams.Tally,
      OpenPollStreams.PollCache,
      OpenPollStreams.CloseTimer,
      # Start a worker by calling: OpenPollStreams.Worker.start_link(arg)
      # {OpenPollStreams.Worker, arg},
      # Start to serve requests, typically the last entry
      OpenPollStreamsWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: OpenPollStreams.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    OpenPollStreamsWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
