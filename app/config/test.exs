# Test settings: a sandboxed database, a fast tally interval and no timer rescan.
import Config

# Only in tests, remove the complexity from the password hashing algorithm
config :bcrypt_elixir, :log_rounds, 1

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :open_poll_streams, OpenPollStreams.Repo,
  username: "postgres",
  password: "postgres",
  hostname: System.get_env("DB_HOST", "localhost"),
  database: "open_poll_streams_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :open_poll_streams, OpenPollStreamsWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "VflCTqGvoTI98uY0jzHFUTMypmaD5ocwD7aTd6x4FYIIeIb8fl7/FpE7E2YPuX49",
  server: false

# A short tally interval keeps the tick tests fast.
config :open_poll_streams, :tally_interval_ms, 10

# The application's own close timer must not query outside the sandbox.
config :open_poll_streams, :close_timer_rescan, false

# In test we do not send emails
config :open_poll_streams, OpenPollStreams.Mailer, adapter: Swoosh.Adapters.Test

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
