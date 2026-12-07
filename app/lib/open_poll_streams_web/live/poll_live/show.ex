# The voter page: the question, the answer form and the results when allowed.
defmodule OpenPollStreamsWeb.PollLive.Show do
  @moduledoc """
  The voter page: the question, the answer form while the poll is open, and
  the results when this viewer may see them (spec 5.2 and 5.4).

  The totals are held only while `can_see?` is true, so a viewer who may not
  see results is never sent them. The page follows the totals topic only while
  it may see them, and re-checks when the poll closes.
  """

  use OpenPollStreamsWeb, :live_view

  alias OpenPollStreams.{PollCache, Polls, Tally}
  alias OpenPollStreams.Polls.{Poll, Visibility}
  alias OpenPollStreamsWeb.AnsweredPolls

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.voter flash={@flash}>
      <h1 class="text-2xl font-semibold break-words">{@poll.question}</h1>

      <p id="poll-status" class="text-sm opacity-70">
        <span :if={@open?}>Open</span>
        <span :if={!@open?}>Closed</span>
        <span :if={@open? and @poll.closes_at}>
          &middot; closes {Calendar.strftime(@poll.closes_at, "%Y-%m-%d %H:%M")} UTC
        </span>
      </p>

      <.form :if={@open?} for={%{}} id="answer-form" action={~p"/p/#{@poll.id}/answer"}>
        <fieldset class="space-y-2">
          <legend class="sr-only">Choose one answer</legend>
          <label
            :for={option <- @poll.options}
            class="flex items-center gap-3 rounded-box border border-base-300 p-3 cursor-pointer"
          >
            <input
              type="radio"
              class="radio"
              name="option_id"
              value={option.id}
              required
            />
            <span class="break-words min-w-0">{option.label}</span>
          </label>
        </fieldset>
        <button type="submit" class="btn btn-primary mt-4 w-full sm:w-auto">Submit</button>
      </.form>

      <section :if={@totals} id="results" aria-labelledby="results-heading" class="space-y-3">
        <h2 id="results-heading" class="text-lg font-semibold">Results</h2>
        <ol class="space-y-3">
          <li :for={option <- @poll.options} id={"result-#{option.id}"}>
            <% count = Map.get(@totals.counts, option.id, 0) %>
            <% percent = percent(count, @totals.total) %>
            <div class="flex justify-between gap-4">
              <span class="break-words min-w-0">{option.label}</span>
              <span class="whitespace-nowrap">{count} &middot; {percent}%</span>
            </div>
            <progress class="progress progress-primary w-full" value={percent} max="100">
              {percent}%
            </progress>
          </li>
        </ol>
        <p class="text-sm opacity-70">Total answers: {@totals.total}</p>
      </section>

      <p :if={!@totals} id="results-hidden" class="opacity-70">
        Results are not shown for this poll yet.
      </p>
    </Layouts.voter>
    """
  end

  @impl true
  def mount(%{"id" => id}, session, socket) do
    case PollCache.fetch(id) do
      nil ->
        raise Ecto.NoResultsError, queryable: Poll

      %Poll{} = poll ->
        # The canonical id from the cache, never the URL parameter, names the
        # topics: the Tally broadcasts on the canonical lowercase id.
        if connected?(socket),
          do: Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Polls.status_topic(poll.id))

        {:ok,
         socket
         |> assign(
           answered?: AnsweredPolls.answered?(session, poll.id),
           totals_subscribed?: false
         )
         |> assign_poll(poll)}
    end
  end

  @impl true
  def handle_info({:totals, poll_id, totals}, socket) do
    if socket.assigns.can_see? and poll_id == socket.assigns.poll.id do
      {:noreply, assign(socket, :totals, totals)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:poll_closed, poll_id}, socket) do
    # The cache entry is dropped before this message is sent, so this is fresh.
    with true <- poll_id == socket.assigns.poll.id,
         %Poll{} = poll <- PollCache.fetch(poll_id) do
      {:noreply, assign_poll(socket, poll)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @doc "Whole-number percentage of `count` in `total`; 0 when `total` is 0."
  @spec percent(non_neg_integer, non_neg_integer) :: 0..100
  def percent(_count, 0), do: 0
  def percent(count, total), do: min(100, round(count * 100 / total))

  defp assign_poll(socket, poll) do
    now = DateTime.utc_now()

    socket
    |> assign(
      poll: poll,
      open?: Polls.open?(poll, now),
      can_see?: Visibility.can_see_results?(poll, {:voter, socket.assigns.answered?}, now)
    )
    |> assign_totals()
  end

  # Follows the topic first, so no broadcast falls between the read and the
  # subscription. Totals are nil, never merely hidden, when not allowed.
  defp assign_totals(%{assigns: %{can_see?: true, poll: poll}} = socket) do
    socket
    |> subscribe_totals()
    |> assign(:totals, Tally.current(poll.id))
  end

  defp assign_totals(socket), do: assign(socket, :totals, nil)

  defp subscribe_totals(socket) do
    if connected?(socket) and not socket.assigns.totals_subscribed? do
      Phoenix.PubSub.subscribe(OpenPollStreams.PubSub, Tally.totals_topic(socket.assigns.poll.id))
      assign(socket, :totals_subscribed?, true)
    else
      socket
    end
  end
end
