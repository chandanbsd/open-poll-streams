# The mailer module the sign-in generator needs. The app sends no email.
defmodule OpenPollStreams.Mailer do
  use Swoosh.Mailer, otp_app: :open_poll_streams
end
