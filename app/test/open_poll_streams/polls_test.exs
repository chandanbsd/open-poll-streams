defmodule OpenPollStreams.PollsTest do
  use OpenPollStreams.DataCase, async: true

  import OpenPollStreams.AccountsFixtures
  import OpenPollStreams.PollsFixtures

  alias OpenPollStreams.Polls
  alias OpenPollStreams.Polls.Poll
  alias OpenPollStreams.Repo

  @now ~U[2030-01-01 12:00:00.000000Z]

  setup do
    %{admin: admin_fixture()}
  end

  defp create(admin, attrs), do: Polls.create_poll(admin, valid_poll_attributes(attrs), @now)

  test "create_poll saves the options in order", %{admin: admin} do
    assert {:ok, poll} = create(admin, %{option_labels: ["Tue", "Wed"]})
    assert poll.admin_id == admin.id
    assert Enum.map(poll.options, &{&1.label, &1.position}) == [{"Tue", 0}, {"Wed", 1}]
    assert Enum.map(Polls.get_poll(poll.id).options, & &1.label) == ["Tue", "Wed"]
  end

  test "blank rows at the ends are dropped, labels are trimmed", %{admin: admin} do
    assert {:ok, poll} = create(admin, %{option_labels: ["", " A ", "B", "  "]})
    assert Enum.map(poll.options, & &1.label) == ["A", "B"]
  end

  test "a blank label in the middle is refused", %{admin: admin} do
    assert {:error, cs} = create(admin, %{option_labels: ["A", " ", "B"]})
    assert "labels can't be blank" in errors_on(cs).option_labels
  end

  test "a poll needs at least two options", %{admin: admin} do
    assert {:error, cs} = create(admin, %{option_labels: ["Only"]})
    assert "should have at least 2 option(s)" in errors_on(cs).option_labels
    assert {:error, cs} = create(admin, %{option_labels: []})
    assert "should have at least 2 option(s)" in errors_on(cs).option_labels
  end

  test "more than 20 options are refused", %{admin: admin} do
    assert {:ok, _} = create(admin, %{option_labels: Enum.map(1..20, &"o#{&1}")})
    assert {:error, cs} = create(admin, %{option_labels: Enum.map(1..21, &"o#{&1}")})
    assert "should have at most 20 option(s)" in errors_on(cs).option_labels
  end

  test "labels must be distinct ignoring case", %{admin: admin} do
    assert {:error, cs} = create(admin, %{option_labels: ["Tue", "tue"]})
    assert [_] = errors_on(cs).option_labels
  end

  test "question over 300 characters or empty is refused", %{admin: admin} do
    assert {:ok, _} = create(admin, %{question: String.duplicate("q", 300)})
    assert {:error, cs} = create(admin, %{question: String.duplicate("q", 301)})
    assert "should be at most 300 character(s)" in errors_on(cs).question
    assert {:error, cs} = create(admin, %{question: "   "})
    assert "can't be blank" in errors_on(cs).question
  end

  test "label over 120 characters is refused", %{admin: admin} do
    assert {:ok, _} = create(admin, %{option_labels: [String.duplicate("a", 120), "b"]})
    assert {:error, cs} = create(admin, %{option_labels: [String.duplicate("a", 121), "b"]})
    assert [_] = errors_on(cs).option_labels
  end

  test "results_visibility is required and has no default", %{admin: admin} do
    attrs = Map.delete(valid_poll_attributes(), :results_visibility)
    assert {:error, cs} = Polls.create_poll(admin, attrs, @now)
    assert "can't be blank" in errors_on(cs).results_visibility
    assert {:error, cs} = create(admin, %{results_visibility: :nonsense})
    assert "is invalid" in errors_on(cs).results_visibility
    assert is_nil(%Poll{}.results_visibility)

    for v <- [:everyone_live, :after_answering, :admins_until_closed] do
      assert {:ok, %{results_visibility: ^v}} = create(admin, %{results_visibility: v})
    end
  end

  test "closes_at in the past or equal to now is refused", %{admin: admin} do
    for closes_at <- [@now, DateTime.add(@now, -1, :second)] do
      assert {:error, cs} = create(admin, %{closes_at: closes_at})
      assert "must be in the future" in errors_on(cs).closes_at
    end

    later = DateTime.add(@now, 1, :second)
    assert {:ok, poll} = create(admin, %{closes_at: later})
    assert poll.closes_at == later
    assert {:error, cs} = create(admin, %{closes_at: "not a date"})
    assert "is invalid" in errors_on(cs).closes_at
  end

  test "change_poll validates against the given clock" do
    cs = Polls.change_poll(%Poll{}, valid_poll_attributes(%{closes_at: @now}), @now)
    assert "must be in the future" in errors_on(cs).closes_at
  end

  test "get_poll returns nil for a malformed id and for an unknown uuid" do
    assert Polls.get_poll("nope") == nil
    assert Polls.get_poll("") == nil
    assert Polls.get_poll(Ecto.UUID.generate()) == nil
  end

  test "list_polls returns newest first, ties broken by id descending", %{admin: admin} do
    insert = fn id, at ->
      Repo.insert!(%Poll{
        id: id,
        question: "q",
        results_visibility: :everyone_live,
        admin_id: admin.id,
        inserted_at: at,
        updated_at: at
      })
    end

    t0 = ~U[2030-01-01 12:00:00.000000Z]
    # Fixed ids: id-desc order is oldest, high, low, newest, which differs from
    # the expected order, and the tied pair pins the id-desc tie-break.
    newest = "00000000-0000-4000-8000-000000000001"
    low = "44444444-4444-4444-8444-444444444444"
    high = "88888888-8888-4888-8888-888888888888"
    oldest = "ffffffff-ffff-4fff-8fff-ffffffffffff"

    # Inserted in a scrambled order, all within one second except the oldest.
    insert.(low, DateTime.add(t0, 500, :microsecond))
    insert.(newest, DateTime.add(t0, 900, :microsecond))
    insert.(oldest, t0)
    insert.(high, DateTime.add(t0, 500, :microsecond))

    assert Enum.map(Polls.list_polls(), & &1.id) == [newest, high, low, oldest]
  end

  test "lengths are counted in codepoints, not graphemes", %{admin: admin} do
    # "e" + combining acute: one grapheme, two codepoints.
    combining = "e\u0301"
    over = String.duplicate(combining, 60) <> "x"
    assert String.length(over) == 61
    assert {:error, cs} = create(admin, %{option_labels: [over, "b"]})
    assert "labels must be at most 120 characters" in errors_on(cs).option_labels

    exact = String.duplicate(combining, 60)
    assert {:ok, poll} = create(admin, %{option_labels: [exact, "b"]})
    assert hd(Polls.get_poll(poll.id).options).label == exact

    q_over = String.duplicate(combining, 150) <> "x"
    assert {:error, cs} = create(admin, %{question: q_over})
    assert "should be at most 300 character(s)" in errors_on(cs).question

    q_exact = String.duplicate(combining, 150)
    assert {:ok, poll} = create(admin, %{question: q_exact})
    assert Polls.get_poll(poll.id).question == q_exact
  end

  test "a NUL character in a label or the question is refused and creates nothing", %{
    admin: admin
  } do
    assert {:error, cs} = create(admin, %{option_labels: ["a\u0000b", "c"]})
    assert "labels must not contain null characters" in errors_on(cs).option_labels
    assert {:error, cs} = create(admin, %{question: "q\u0000"})
    assert "must not contain null characters" in errors_on(cs).question
    assert Polls.list_polls() == []
  end

  test "open?/2 is false at closed_at, false when closes_at <= now, true otherwise" do
    later = DateTime.add(@now, 60, :second)
    assert Polls.open?(%Poll{}, @now)
    assert Polls.open?(%Poll{closes_at: later}, @now)
    refute Polls.open?(%Poll{closes_at: @now}, @now)
    refute Polls.open?(%Poll{closes_at: @now}, later)
    refute Polls.open?(%Poll{closed_at: later}, @now)
    refute Polls.open?(%Poll{closed_at: @now, closes_at: later}, @now)
  end

  test "close_poll sets closed_at once; a second call returns {:error, :already_closed}", %{
    admin: admin
  } do
    poll = poll_fixture(admin, %{}, @now)
    assert {:ok, closed} = Polls.close_poll(poll.id, @now)
    assert closed.closed_at == @now
    assert length(closed.options) == 2
    assert {:error, :already_closed} = Polls.close_poll(poll.id, DateTime.add(@now, 5, :second))
    assert Polls.get_poll(poll.id).closed_at == @now
  end

  test "close_poll returns :not_found for malformed and unknown ids" do
    assert {:error, :not_found} = Polls.close_poll("nope", @now)
    assert {:error, :not_found} = Polls.close_poll(Ecto.UUID.generate(), @now)
  end

  test "list_pending_closes returns only open polls with a future close time", %{admin: admin} do
    later = DateTime.add(@now, 60, :second)
    pending = poll_fixture(admin, %{closes_at: later}, @now)
    _no_time = poll_fixture(admin, %{}, @now)
    closed = poll_fixture(admin, %{closes_at: later}, @now)
    {:ok, _} = Polls.close_poll(closed.id, @now)
    expired = poll_fixture(admin, %{closes_at: DateTime.add(@now, 10, :second)}, @now)

    assert Polls.list_pending_closes(@now) |> Enum.sort() ==
             Enum.sort([{pending.id, later}, {expired.id, expired.closes_at}])

    assert Polls.list_pending_closes(DateTime.add(@now, 10, :second)) == [{pending.id, later}]
  end
end
