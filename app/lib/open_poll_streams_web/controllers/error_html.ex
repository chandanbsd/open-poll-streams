# The error pages: plain text, and a small page for a 403.
defmodule OpenPollStreamsWeb.ErrorHTML do
  @moduledoc """
  This module is invoked by your endpoint in case of errors on HTML requests.

  See config/config.exs.

  Every error renders as the plain text of its status (for example "Not Found"),
  except 403, which has a small page of its own.
  """
  use OpenPollStreamsWeb, :html

  # The only 403 this application answers through here is Plug.CSRFProtection's
  # (the `:protect_from_forgery` plug of the `:browser` pipeline): a POST or DELETE
  # whose `_csrf_token` does not match the token kept in the session. The usual
  # cause is a browser that does not send the session cookie back (it blocks
  # cookies, or the page is older than the session), so a bare "Forbidden" would
  # leave a voter with no way to know what to change. The page says that nothing
  # was saved and what to do. Protection stays on for every route (spec 5.6).
  #
  # Nothing of the request is shown. The link back to the poll is built only from
  # the id of `POST /p/:id/answer` when that id is a UUID, so the page can never
  # echo other input.
  def render("403.html", assigns) do
    assigns = %{poll_path: poll_path(assigns[:conn])}

    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>Nothing was saved</title>
        <link rel="stylesheet" href={~p"/assets/css/app.css"} />
      </head>
      <body>
        <main id="forbidden" class="px-4 py-8 sm:px-6 sm:py-16">
          <div class="mx-auto max-w-xl space-y-4">
            <h1 class="text-2xl font-semibold">Nothing was saved</h1>
            <p class="leading-7">
              Your browser did not send the cookie that protects this form, or the page has expired.
              This usually means the browser is blocking cookies for this site.
            </p>
            <p class="leading-7">
              Allow cookies for this site, go back and try again.
            </p>
            <.link :if={@poll_path} id="back-to-poll" href={@poll_path} class="btn btn-primary">
              Back to the poll
            </.link>
          </div>
        </main>
      </body>
    </html>
    """
  end

  # The default is to render a plain text page based on
  # the template name. For example, "404.html" becomes
  # "Not Found".
  def render(template, _assigns) do
    Phoenix.Controller.status_message_from_template(template)
  end

  # The 36-character form is required: `Ecto.UUID.cast/1` also takes a raw
  # 16-byte binary, and any 16 characters of the URL would pass as one.
  defp poll_path(%Plug.Conn{method: "POST", path_info: ["p", id, "answer"]})
       when byte_size(id) == 36 do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> ~p"/p/#{uuid}"
      :error -> nil
    end
  end

  defp poll_path(_conn), do: nil
end
