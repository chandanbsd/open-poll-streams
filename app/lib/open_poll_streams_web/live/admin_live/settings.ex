# The password change page.
defmodule OpenPollStreamsWeb.AdminLive.Settings do
  use OpenPollStreamsWeb, :live_view

  on_mount {OpenPollStreamsWeb.AdminAuth, :require_sudo_mode}

  alias OpenPollStreams.Accounts

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="text-center">
        <.header>
          Account Settings
          <:subtitle>Change your password</:subtitle>
        </.header>
      </div>

      <.form
        for={@password_form}
        id="password_form"
        action={~p"/admins/update-password"}
        method="post"
        phx-change="validate_password"
        phx-submit="update_password"
        phx-trigger-action={@trigger_submit}
      >
        <input
          name={@password_form[:email].name}
          type="hidden"
          id="hidden_admin_email"
          spellcheck="false"
          value={@current_email}
        />
        <.input
          field={@password_form[:password]}
          type="password"
          label="New password"
          autocomplete="new-password"
          spellcheck="false"
          required
        />
        <.input
          field={@password_form[:password_confirmation]}
          type="password"
          label="Confirm new password"
          autocomplete="new-password"
          spellcheck="false"
        />
        <.button variant="primary" phx-disable-with="Saving...">
          Save Password
        </.button>
      </.form>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    admin = socket.assigns.current_scope.admin
    password_changeset = Accounts.change_admin_password(admin, %{}, hash_password: false)

    socket =
      socket
      |> assign(:current_email, admin.email)
      |> assign(:password_form, to_form(password_changeset))
      |> assign(:trigger_submit, false)

    {:ok, socket}
  end

  @impl true
  def handle_event("validate_password", params, socket) do
    %{"admin" => admin_params} = params

    password_form =
      socket.assigns.current_scope.admin
      |> Accounts.change_admin_password(admin_params, hash_password: false)
      |> Map.put(:action, :validate)
      |> to_form()

    {:noreply, assign(socket, password_form: password_form)}
  end

  def handle_event("update_password", params, socket) do
    %{"admin" => admin_params} = params
    admin = socket.assigns.current_scope.admin
    true = Accounts.sudo_mode?(admin)

    case Accounts.change_admin_password(admin, admin_params) do
      %{valid?: true} = changeset ->
        {:noreply, assign(socket, trigger_submit: true, password_form: to_form(changeset))}

      changeset ->
        {:noreply, assign(socket, password_form: to_form(changeset, action: :insert))}
    end
  end
end
