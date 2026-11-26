# Tests of the answered-polls memory in the session.
defmodule OpenPollStreamsWeb.AnsweredPollsTest do
  use OpenPollStreamsWeb.ConnCase, async: true

  alias OpenPollStreamsWeb.AnsweredPolls

  defp session_of(conn), do: conn |> fetch_session() |> get_session()

  defp fresh_conn(conn), do: Phoenix.ConnTest.init_test_session(conn, %{})

  test "add/2 stores the id and answered?/2 reads it", %{conn: conn} do
    id = Ecto.UUID.generate()
    conn = conn |> fresh_conn() |> AnsweredPolls.add(id)

    assert AnsweredPolls.answered?(session_of(conn), id)
    refute AnsweredPolls.answered?(session_of(conn), Ecto.UUID.generate())
  end

  test "answered?/2 is false for an empty or damaged session" do
    id = Ecto.UUID.generate()

    refute AnsweredPolls.answered?(%{}, id)
    refute AnsweredPolls.answered?(%{"answered_polls" => "garbage"}, id)
    refute AnsweredPolls.answered?(%{"answered_polls" => nil}, id)
  end

  test "add/2 keeps the last 50 ids, newest first", %{conn: conn} do
    ids = for _ <- 1..60, do: Ecto.UUID.generate()
    conn = Enum.reduce(ids, fresh_conn(conn), &AnsweredPolls.add(&2, &1))

    stored = session_of(conn)["answered_polls"]
    assert stored == ids |> Enum.reverse() |> Enum.take(50)

    assert AnsweredPolls.answered?(session_of(conn), List.last(ids))
    refute AnsweredPolls.answered?(session_of(conn), hd(ids))
  end

  test "add/2 does not store an id twice and moves it to the front", %{conn: conn} do
    [a, b] = [Ecto.UUID.generate(), Ecto.UUID.generate()]
    conn = conn |> fresh_conn() |> AnsweredPolls.add(a) |> AnsweredPolls.add(b)
    conn = AnsweredPolls.add(conn, a)

    assert session_of(conn)["answered_polls"] == [a, b]
  end

  test "add/2 replaces a damaged session value", %{conn: conn} do
    id = Ecto.UUID.generate()

    conn =
      conn
      |> Phoenix.ConnTest.init_test_session(%{"answered_polls" => %{"x" => 1}})
      |> AnsweredPolls.add(id)

    assert session_of(conn)["answered_polls"] == [id]
  end
end
