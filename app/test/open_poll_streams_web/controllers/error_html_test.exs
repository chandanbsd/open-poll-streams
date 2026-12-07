# Tests of the error pages, including the 403 page.
defmodule OpenPollStreamsWeb.ErrorHTMLTest do
  use OpenPollStreamsWeb.ConnCase, async: true

  # Bring render_to_string/4 for testing custom views
  import Phoenix.Template, only: [render_to_string: 4]

  test "renders 404.html" do
    assert render_to_string(OpenPollStreamsWeb.ErrorHTML, "404", "html", []) == "Not Found"
  end

  test "renders 500.html" do
    assert render_to_string(OpenPollStreamsWeb.ErrorHTML, "500", "html", []) ==
             "Internal Server Error"
  end

  test "renders 403.html as a page that says nothing was saved, with no link to follow" do
    html = render_to_string(OpenPollStreamsWeb.ErrorHTML, "403", "html", [])

    assert html =~ "Nothing was saved"
    assert html =~ "Allow cookies for this site"
    refute html =~ "<a "
  end
end
