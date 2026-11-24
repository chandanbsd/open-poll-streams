defmodule OpenPollStreamsWeb.PageController do
  use OpenPollStreamsWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
