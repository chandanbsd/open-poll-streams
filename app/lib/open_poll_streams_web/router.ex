defmodule OpenPollStreamsWeb.Router do
  use OpenPollStreamsWeb, :router

  import OpenPollStreamsWeb.AdminAuth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {OpenPollStreamsWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_scope_for_admin
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", OpenPollStreamsWeb do
    pipe_through :browser

    get "/", PageController, :home
  end

  # Other scopes may use custom stacks.
  # scope "/api", OpenPollStreamsWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard in development
  if Application.compile_env(:open_poll_streams, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: OpenPollStreamsWeb.Telemetry
    end
  end

  ## Authentication routes

  scope "/", OpenPollStreamsWeb do
    pipe_through [:browser, :require_authenticated_admin]

    live_session :require_authenticated_admin,
      on_mount: [{OpenPollStreamsWeb.AdminAuth, :require_authenticated}] do
      live "/admins/settings", AdminLive.Settings, :edit
      live "/admins/settings/confirm-email/:token", AdminLive.Settings, :confirm_email
    end

    post "/admins/update-password", AdminSessionController, :update_password
  end

  scope "/", OpenPollStreamsWeb do
    pipe_through [:browser]

    live_session :current_admin,
      on_mount: [{OpenPollStreamsWeb.AdminAuth, :mount_current_scope}] do
      live "/admins/register", AdminLive.Registration, :new
      live "/admins/log-in", AdminLive.Login, :new
      live "/admins/log-in/:token", AdminLive.Confirmation, :new
    end

    post "/admins/log-in", AdminSessionController, :create
    delete "/admins/log-out", AdminSessionController, :delete
  end
end
