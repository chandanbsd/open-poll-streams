# The settings common to every environment: sign-in limit, tally interval, endpoint and asset tools.
#
# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :open_poll_streams, :scopes,
  admin: [
    default: true,
    module: OpenPollStreams.Accounts.Scope,
    assign_key: :current_scope,
    access_path: [:admin, :id],
    schema_key: :admin_id,
    schema_type: :binary_id,
    schema_table: :admins,
    test_data_fixture: OpenPollStreams.AccountsFixtures,
    test_setup_helper: :register_and_log_in_admin
  ]

config :open_poll_streams,
  ecto_repos: [OpenPollStreams.Repo],
  generators: [timestamp_type: :utc_datetime]

# Admin sign-in attempts allowed per client IP in one fixed window.
config :open_poll_streams, :login_rate_limit, limit: 5, window_ms: 60_000

# Live totals are counted and pushed at most once per interval per poll.
config :open_poll_streams, :tally_interval_ms, 1000

# The close timer schedules the pending closes in the database when it starts.
config :open_poll_streams, :close_timer_rescan, true

# The local mailer adapter keeps mail in memory and sends nothing. The app has
# no email feature; the mailer exists only because the auth generator needs it.
config :open_poll_streams, OpenPollStreams.Mailer, adapter: Swoosh.Adapters.Local

# No API client: no sending adapter is used
config :swoosh, :api_client, false

# Configure the endpoint
config :open_poll_streams, OpenPollStreamsWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: OpenPollStreamsWeb.ErrorHTML, json: OpenPollStreamsWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: OpenPollStreams.PubSub,
  live_view: [signing_salt: "6HzSpj7n"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  open_poll_streams: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  open_poll_streams: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
