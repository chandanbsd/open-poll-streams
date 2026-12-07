# Tests of the JSON error responses.
defmodule OpenPollStreamsWeb.ErrorJSONTest do
  use OpenPollStreamsWeb.ConnCase, async: true

  test "renders 404" do
    assert OpenPollStreamsWeb.ErrorJSON.render("404.json", %{}) == %{
             errors: %{detail: "Not Found"}
           }
  end

  test "renders 500" do
    assert OpenPollStreamsWeb.ErrorJSON.render("500.json", %{}) ==
             %{errors: %{detail: "Internal Server Error"}}
  end
end
