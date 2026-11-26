# Remembers in the session cookie which polls this browser answered.
defmodule OpenPollStreamsWeb.AnsweredPolls do
  @moduledoc """
  The polls this browser has answered, kept in the signed session cookie.

  It exists only so that a poll set to "only after answering" can show results
  to the browser that answered. It is not identity: a browser can fake it and
  answers are not limited by it (spec 5.2). The cookie keeps the last
  50 poll ids, newest first.
  """

  import Plug.Conn

  @key "answered_polls"
  @max 50

  @doc "Remembers `poll_id` as answered in this browser's session."
  @spec add(Plug.Conn.t(), String.t()) :: Plug.Conn.t()
  def add(conn, poll_id) do
    ids = conn |> get_session(@key) |> ids()
    put_session(conn, @key, Enum.take([poll_id | List.delete(ids, poll_id)], @max))
  end

  @doc "Whether the session says this browser answered `poll_id`."
  @spec answered?(map, String.t()) :: boolean
  def answered?(session, poll_id), do: poll_id in ids(session[@key])

  defp ids(list) when is_list(list), do: Enum.filter(list, &is_binary/1)
  defp ids(_other), do: []
end
