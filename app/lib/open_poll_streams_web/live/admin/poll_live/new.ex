# The form that posts a poll.
defmodule OpenPollStreamsWeb.Admin.PollLive.New do
  @moduledoc """
  The form that posts a poll. The results setting has no default and cannot be
  changed afterwards; the close time is read as UTC.
  """

  use OpenPollStreamsWeb, :live_view

  alias OpenPollStreams.Polls
  alias OpenPollStreams.Polls.Poll
  alias OpenPollStreamsWeb.Admin.LocalDatetime

  @min_options 2
  @max_options 20

  @visibility_options [
    {"Everyone, live", "everyone_live"},
    {"Only after answering", "after_answering"},
    {"Admins only until closed", "admins_until_closed"}
  ]

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.header>Post a new poll</.header>

      <.form for={@form} id="poll-form" phx-change="validate" phx-submit="save">
        <.input field={@form[:question]} type="text" label="Question" maxlength="300" />

        <fieldset class="fieldset mb-2">
          <legend class="label mb-1">Options</legend>
          <div :for={{label, index} <- Enum.with_index(@labels)} class="flex gap-2 mb-2">
            <input
              type="text"
              id={"option-#{index}"}
              name="poll[option_labels][]"
              value={label}
              maxlength="120"
              aria-label={"Option #{index + 1}"}
              class="input w-full"
            />
            <button
              :if={length(@labels) > @min_options}
              type="button"
              id={"remove-option-#{index}"}
              class="btn"
              phx-click="remove_option"
              phx-value-index={index}
            >
              Remove
            </button>
          </div>
          <button
            :if={length(@labels) < @max_options}
            type="button"
            class="btn btn-sm"
            phx-click="add_option"
          >
            Add option
          </button>
          <p
            :for={msg <- option_errors(@form, @submitted?)}
            class="mt-1.5 flex gap-2 items-center text-sm text-error"
          >
            <.icon name="hero-exclamation-circle" class="size-5" />
            {msg}
          </p>
        </fieldset>

        <.input
          field={@form[:results_visibility]}
          type="select"
          label="Results shown"
          prompt="Choose..."
          options={@visibility_options}
        />

        <.input
          field={@form[:closes_at]}
          type="datetime-local"
          label="Closes automatically at (UTC)"
        />

        <.button variant="primary" phx-disable-with="Posting...">Post poll</.button>
      </.form>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       labels: List.duplicate("", @min_options),
       submitted?: false,
       min_options: @min_options,
       max_options: @max_options,
       visibility_options: @visibility_options
     )
     |> assign_form(Polls.change_poll(%Poll{}))}
  end

  @impl true
  def handle_event("validate", %{"poll" => params}, socket) do
    {:noreply, socket |> assign_labels(params) |> validate(params)}
  end

  def handle_event("add_option", _params, socket) do
    if length(socket.assigns.labels) < @max_options,
      do: {:noreply, update(socket, :labels, &(&1 ++ [""]))},
      else: {:noreply, socket}
  end

  def handle_event("remove_option", %{"index" => index}, socket) do
    labels = socket.assigns.labels

    with {i, ""} <- Integer.parse(index),
         true <- length(labels) > @min_options and i >= 0 and i < length(labels) do
      {:noreply, assign(socket, :labels, List.delete_at(labels, i))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("save", %{"poll" => params}, socket) do
    socket = socket |> assign_labels(params) |> assign(:submitted?, true)

    case LocalDatetime.to_utc(params["closes_at"]) do
      {:ok, closes_at} ->
        attrs = Map.put(params, "closes_at", closes_at)
        admin = socket.assigns.current_scope.admin

        case Polls.create_poll(admin, attrs) do
          {:ok, poll} ->
            {:noreply,
             socket
             |> put_flash(:info, "Poll posted.")
             |> push_navigate(to: ~p"/admin/polls/#{poll.id}")}

          {:error, changeset} ->
            {:noreply, assign_form(socket, with_raw(changeset, params))}
        end

      :error ->
        {:noreply, validate(socket, params)}
    end
  end

  # Builds the form from the changeset, with the clock-and-parse errors the
  # changeset cannot know about. Always shows errors (action is set).
  defp validate(socket, params) do
    changeset =
      case LocalDatetime.to_utc(params["closes_at"]) do
        {:ok, closes_at} ->
          Polls.change_poll(%Poll{}, Map.put(params, "closes_at", closes_at))

        :error ->
          %Poll{}
          |> Polls.change_poll(Map.delete(params, "closes_at"))
          |> Ecto.Changeset.add_error(:closes_at, "is not a valid date and time")
      end

    assign_form(socket, with_raw(changeset, params))
  end

  # The browser's own text stays in the input, not the converted DateTime.
  defp with_raw(changeset, params) do
    changeset = %{changeset | action: :validate}
    %{changeset | params: Map.put(changeset.params || %{}, "closes_at", params["closes_at"])}
  end

  defp assign_form(socket, changeset), do: assign(socket, :form, to_form(changeset, as: "poll"))

  defp assign_labels(socket, params) do
    case params["option_labels"] do
      labels when is_list(labels) -> assign(socket, :labels, Enum.map(labels, &to_string/1))
      _ -> socket
    end
  end

  defp option_errors(form, true), do: translate_errors(form.source.errors, :option_labels)
  defp option_errors(_form, false), do: []
end
