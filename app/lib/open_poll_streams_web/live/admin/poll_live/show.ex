# An administrator's page of one poll: link, live results and the close button.
defmodule OpenPollStreamsWeb.Admin.PollLive.Show do
  @moduledoc """
  One poll for an admin: its voter link, its live results (always, whatever the
  results setting) and the button that closes it. Any admin may close any poll.
  """

  use OpenPollStreamsWeb, :live_view

  alias OpenPollStreams.{Polls, Tally}
  alias OpenPollStreams.Polls.Poll
  alias OpenPollStreamsWeb.PollLive.Show, as: VoterShow

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.link navigate={~p"/admin"} class="link text-sm">All polls</.link>

      <h1 class="text-2xl font-semibold break-words">{@poll.question}</h1>

      <p id="poll-status" class="text-sm opacity-70">
        <span :if={@open?}>Open</span>
        <span :if={!@open?}>Closed</span>
        <span :if={@poll.closes_at}>
          &middot; closes {Calendar.strftime(@poll.closes_at, "%Y-%m-%d %H:%M")} UTC
        </span>
      </p>

      <p id="results-setting" class="text-sm">
        Results shown: {visibility_words(@poll.results_visibility)}
      </p>

      <div id="voter-link" class="space-y-1">
        <label for="voter-link-input" class="label">Voter link</label>
        <input
          id="voter-link-input"
          type="text"
          class="input w-full"
          value={@voter_url}
          readonly
          onfocus="this.select()"
        />
        <p class="text-sm break-all">{@voter_url}</p>
      </div>

      <button
        :if={@open?}
        type="button"
        class="btn btn-error"
        phx-click="close"
        data-confirm="Close this poll? It cannot be reopened."
      >
        Close poll
      </button>

      <section id="results" aria-labelledby="results-heading" class="space-y-3">
        <h2 id="results-heading" class="text-lg font-semibold">Results</h2>
        <ol class="space-y-3">
          <li :for={option <- @poll.options} id={"result-#{option.id}"}>
            <% count = Map.get(@totals.counts, option.id, 0) %>
            <% percent = VoterShow.percent(count, @totals.total) %>
            <div class="flex justify-between gap-4">
              <span class="break-words min-w-0">{option.label}</span>
              <span class="whitespace-nowrap">{count} &middot; {percent}%</span>
            </div>
            <progress class="progress progress-primary w-full" value={percent} max="100">
              {percent}%
            </progress>
          </li>
        </ol>
        <p id="total" class="text-sm opacity-70">Total answers: {@totals.total}</p>
      </section>
    </Layouts.app>
    """
  end

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Polls.get_poll(id) do
      nil ->
        raise Ecto.NoResultsError, queryable: Poll

      %Poll{} = poll ->
        # The canonical id of the loaded poll, never the URL parameter, names
        # the topics. Subscribe before reading the totals so none is missed.
        if connected?(socket) do
          Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Polls.status_topic(poll.id))
          Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Tally.totals_topic(poll.id))
        end

        {:ok,
         socket
         |> assign(totals: Tally.current(poll.id), voter_url: url(~p"/p/#{poll.id}"))
         |> assign_poll(poll)}
    end
  end

  @impl true
  def handle_event("close", _params, socket) do
    case Polls.close_poll(socket.assigns.poll.id, DateTime.utc_now()) do
      {:ok, _poll} ->
        {:noreply, socket |> reload_poll() |> put_flash(:info, "Poll closed.")}

      {:error, :already_closed} ->
        {:noreply, socket |> reload_poll() |> put_flash(:info, "This poll is already closed.")}

      {:error, :not_found} ->
        {:noreply,
         socket
         |> put_flash(:error, "That poll no longer exists.")
         |> push_navigate(to: ~p"/admin")}
    end
  end

  @impl true
  def handle_info({:totals, poll_id, totals}, socket) do
    if poll_id == socket.assigns.poll.id do
      {:noreply, assign(socket, :totals, totals)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:poll_closed, poll_id}, socket) do
    if poll_id == socket.assigns.poll.id do
      {:noreply, reload_poll(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @doc "The results setting in words."
  def visibility_words(:everyone_live), do: "Everyone, live"
  def visibility_words(:after_answering), do: "Only after answering"
  def visibility_words(:admins_until_closed), do: "Admins only until closed"

  # Re-reads the poll from the database: the page never trusts a stale copy.
  defp reload_poll(socket) do
    case Polls.get_poll(socket.assigns.poll.id) do
      %Poll{} = poll -> assign_poll(socket, poll)
      nil -> push_navigate(socket, to: ~p"/admin")
    end
  end

  defp assign_poll(socket, poll) do
    assign(socket, poll: poll, open?: Polls.open?(poll, DateTime.utc_now()))
  end
end
