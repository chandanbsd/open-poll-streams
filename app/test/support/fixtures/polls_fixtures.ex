# Test helpers that create polls.
defmodule OpenPollStreams.PollsFixtures do
  @moduledoc """
  This module defines test helpers for creating
  entities via the `OpenPollStreams.Polls` context.
  """

  alias OpenPollStreams.Polls

  def valid_poll_attributes(attrs \\ %{}) do
    Enum.into(attrs, %{
      question: "Which day suits you?",
      option_labels: ["Tuesday", "Wednesday"],
      results_visibility: :everyone_live
    })
  end

  def poll_fixture(admin, attrs \\ %{}, now \\ DateTime.utc_now()) do
    {:ok, poll} = Polls.create_poll(admin, valid_poll_attributes(attrs), now)
    poll
  end
end
