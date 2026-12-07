# The administrator's list of polls.
defmodule OpenPollStreamsWeb.Admin.PollLive.Index do
  @moduledoc """
  The admin home: every poll, newest first. All admins see all polls.
  """

  use OpenPollStreamsWeb, :live_view

  alias OpenPollStreams.Polls
  alias OpenPollStreamsWeb.Admin.PollLive.Show

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.header>
        Polls
        <:actions>
          <.link navigate={~p"/admin/polls/new"} class="btn btn-primary">Post a new poll</.link>
        </:actions>
      </.header>

      <p :if={@polls == []} id="no-polls" class="opacity-70">No polls yet.</p>

      <ul id="polls" class="space-y-3">
        <li
          :for={poll <- @polls}
          id={"poll-#{poll.id}"}
          class="rounded-box border border-base-300 p-4 space-y-1"
        >
          <p class="font-semibold break-words">{poll.question}</p>
          <p class="text-sm opacity-70">
            {if Polls.open?(poll, @now), do: "Open", else: "Closed"} &middot; {Show.visibility_words(
              poll.results_visibility
            )}
          </p>
          <.link navigate={~p"/admin/polls/#{poll.id}"} class="link">Open poll page</.link>
        </li>
      </ul>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, polls: Polls.list_polls(), now: DateTime.utc_now())}
  end
end
