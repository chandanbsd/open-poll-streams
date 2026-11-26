# Tests of rebuilding a page from LiveView diffs.
defmodule OpenPollStreams.LoadTest.RenderedTest do
  # The LiveView client keeps the page as a tree and merges each diff into it
  # (assets/js/phoenix_live_view/rendered.js: mutableMerge, doMutableMerge,
  # mergeKeyed, toOutputBuffer). These tests pin the same merge and render for
  # the parts of the format the voter page uses.
  use ExUnit.Case, async: true

  alias OpenPollStreams.LoadTest.Rendered

  defp text(rendered), do: rendered |> Rendered.to_text() |> IO.iodata_to_binary()

  describe "to_text/1" do
    test "puts the dynamics between the statics" do
      tree = Rendered.new(%{"0" => "a", "1" => "b", "s" => ["<p>", "-", "</p>"]})
      assert text(tree) == "<p>a-b</p>"
    end

    test "renders a nested tree in place of a dynamic" do
      tree =
        Rendered.new(%{
          "0" => %{"0" => "x", "s" => ["<b>", "</b>"]},
          "s" => ["<p>", "</p>"]
        })

      assert text(tree) == "<p><b>x</b></p>"
    end

    test "renders a keyed comprehension: its statics once for each entry" do
      tree =
        Rendered.new(%{
          "0" => %{
            "k" => %{"0" => %{"0" => "A"}, "1" => %{"0" => "B"}, "kc" => 2},
            "s" => ["<li>", "</li>"]
          },
          "s" => ["<ol>", "</ol>"]
        })

      assert text(tree) == "<ol><li>A</li><li>B</li></ol>"
    end

    test "an empty comprehension renders nothing" do
      tree =
        Rendered.new(%{
          "0" => %{"k" => %{"kc" => 0}, "s" => ["<li>", "</li>"]},
          "s" => ["<ol>", "</ol>"]
        })

      assert text(tree) == "<ol></ol>"
    end

    test "a nil dynamic renders nothing (an :if that is false)" do
      tree = Rendered.new(%{"0" => nil, "s" => ["<p>", "</p>"]})
      assert text(tree) == "<p></p>"
    end

    test "resolves statics that point into the templates sent with the tree" do
      tree =
        Rendered.new(%{
          "0" => %{"0" => "x", "s" => 0},
          "1" => %{"0" => "y", "s" => 0},
          "p" => %{"0" => ["<i>", "</i>"]},
          "s" => ["<p>", "", "</p>"]
        })

      assert text(tree) == "<p><i>x</i><i>y</i></p>"
    end

    test "a component id is refused: the voter page has no live components" do
      tree = Rendered.new(%{"0" => 1, "s" => ["<p>", "</p>"]})

      # An integer dynamic is a component id in the format; this tool does not
      # keep components, and failing is better than showing a wrong page.
      assert_raise ArgumentError, ~r/component/, fn -> Rendered.to_text(tree) end
    end

    test "a tree without statics is refused" do
      assert_raise ArgumentError, ~r/statics/, fn ->
        Rendered.new(%{"0" => "a"}) |> Rendered.to_text()
      end
    end
  end

  describe "merge/2" do
    test "a diff changes only the dynamics it names" do
      tree = Rendered.new(%{"0" => "a", "1" => "b", "s" => ["<p>", "-", "</p>"]})
      assert tree |> Rendered.merge(%{"1" => "c"}) |> text() == "<p>a-c</p>"
    end

    test "a nested tree with statics of its own replaces the old one" do
      tree = Rendered.new(%{"0" => %{"0" => "x", "s" => ["<b>", "</b>"]}, "s" => ["<p>", "</p>"]})
      diff = %{"0" => %{"0" => "y", "s" => ["<i>", "</i>"]}}

      assert tree |> Rendered.merge(diff) |> text() == "<p><i>y</i></p>"
    end

    test "a nested diff without statics merges into the nested tree" do
      tree = Rendered.new(%{"0" => %{"0" => "x", "s" => ["<b>", "</b>"]}, "s" => ["<p>", "</p>"]})

      assert tree |> Rendered.merge(%{"0" => %{"0" => "z"}}) |> text() == "<p><b>z</b></p>"
    end

    test "a nil dynamic becomes a tree when the diff sends one (an :if turning true)" do
      tree = Rendered.new(%{"0" => nil, "s" => ["<p>", "</p>"]})
      diff = %{"0" => %{"0" => "now", "s" => ["<b>", "</b>"]}}

      assert tree |> Rendered.merge(diff) |> text() == "<p><b>now</b></p>"
    end

    test "a keyed comprehension takes a change at one position and keeps the rest" do
      tree =
        Rendered.new(%{
          "0" => %{
            "k" => %{"0" => %{"0" => "A"}, "1" => %{"0" => "B"}, "kc" => 2},
            "s" => ["<li>", "</li>"]
          },
          "s" => ["<ol>", "</ol>"]
        })

      diff = %{"0" => %{"k" => %{"1" => %{"0" => "C"}, "kc" => 2}}}

      assert tree |> Rendered.merge(diff) |> text() == "<ol><li>A</li><li>C</li></ol>"
    end

    test "a keyed comprehension grows and shrinks with its count" do
      tree =
        Rendered.new(%{
          "0" => %{"k" => %{"0" => %{"0" => "A"}, "kc" => 1}, "s" => ["<li>", "</li>"]},
          "s" => ["<ol>", "</ol>"]
        })

      grown = Rendered.merge(tree, %{"0" => %{"k" => %{"1" => %{"0" => "B"}, "kc" => 2}}})
      assert text(grown) == "<ol><li>A</li><li>B</li></ol>"

      shrunk = Rendered.merge(grown, %{"0" => %{"k" => %{"kc" => 1}}})
      assert text(shrunk) == "<ol><li>A</li></ol>"
    end

    test "a keyed comprehension moves entries, with or without a diff" do
      tree =
        Rendered.new(%{
          "0" => %{
            "k" => %{"0" => %{"0" => "A"}, "1" => %{"0" => "B"}, "2" => %{"0" => "C"}, "kc" => 3},
            "s" => ["<li>", "</li>"]
          },
          "s" => ["<ol>", "</ol>"]
        })

      # Position 0 takes the entry that was at 2, position 2 the one at 0 with a change.
      diff = %{"0" => %{"k" => %{"0" => 2, "2" => [0, %{"0" => "A2"}], "km" => 1, "kc" => 3}}}

      assert tree |> Rendered.merge(diff) |> text() == "<ol><li>C</li><li>B</li><li>A2</li></ol>"
    end

    test "templates sent with a diff are used for that diff and not kept" do
      tree = Rendered.new(%{"0" => "x", "s" => ["<p>", "</p>"]})

      diff = %{
        "0" => %{"0" => "y", "s" => 0},
        "p" => %{"0" => ["<u>", "</u>"]}
      }

      merged = Rendered.merge(tree, diff)
      assert text(merged) == "<p><u>y</u></p>"
      refute Map.has_key?(merged, "p")
    end

    test "the original tree is not changed by a merge" do
      tree = Rendered.new(%{"0" => "a", "s" => ["<p>", "</p>"]})
      _ = Rendered.merge(tree, %{"0" => "b"})
      assert text(tree) == "<p>a</p>"
    end

    test "the reply, event and title entries of a diff are not part of the page" do
      tree = Rendered.new(%{"0" => "a", "s" => ["<p>", "</p>"]})
      diff = %{"0" => "b", "e" => [["evt", %{}]], "t" => "A title"}

      assert tree |> Rendered.merge(diff) |> text() == "<p>b</p>"
    end
  end
end
