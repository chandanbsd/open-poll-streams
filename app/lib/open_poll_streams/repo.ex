defmodule OpenPollStreams.Repo do
  use Ecto.Repo,
    otp_app: :open_poll_streams,
    adapter: Ecto.Adapters.Postgres
end
