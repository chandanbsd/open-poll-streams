# Rebuilds a LiveView page from the diffs a viewer receives, to read the totals.
defmodule OpenPollStreams.LoadTest.Rendered do
  @moduledoc """
  The page of one LiveView, kept the way the LiveView JavaScript client keeps
  it, so a simulated viewer can read what a real viewer would show.

  The join reply carries the whole page as a tree: a map with the statics under
  `"s"` and the dynamics under `"0"`, `"1"`, and so on, where a dynamic is a
  string, a number, `nil`, or a nested tree. Each later `diff` push carries only
  what changed, and is merged into the tree. This module is a port of what
  `assets/js/phoenix_live_view/rendered.js` does for the parts of the format a
  page without live components uses:

    * a nested tree with its own `"s"` replaces the old one, and one without
      it is merged into the old one (`mutableMerge`, `doMutableMerge`);
    * a comprehension is a tree with `"k"`, a map of entries by position and
      the count under `"kc"`; an entry is a diff at the same position, a
      number (moved from that position) or `[old_position, diff]` (moved, with
      a change) (`mergeKeyed`);
    * `"p"` holds templates, and a numeric `"s"` points into them; the diff
      carrying `"p"` resolves them at once, so the tree keeps only real statics;
    * `"r"` (reply), `"e"` (events) and `"t"` (title) at the top of a diff are
      not part of the page.

  A number as a dynamic is a live-component id. The voter page has none, and
  showing a page with a hole in it would be worse than failing, so
  `to_text/1` raises on one.
  """

  @reserved ~w(s p r k kc km e t c stream)
  @entry_meta ~w(kc km)

  @type t :: map

  @doc "The tree of a join reply's `rendered` value."
  @spec new(map) :: t
  def new(%{} = rendered), do: rendered |> strip_top() |> resolve(nil)

  @doc "Merges one diff into the tree. The tree it is given is not changed."
  @spec merge(t, map) :: t
  def merge(%{} = tree, %{} = diff), do: merge_tree(tree, diff |> strip_top() |> resolve(nil))

  @doc "The page as HTML text (iodata)."
  @spec to_text(t) :: iodata
  def to_text(%{} = tree), do: render(tree)

  # The reply, events and title of a diff are not part of the page.
  defp strip_top(diff), do: Map.drop(diff, ["r", "e", "t", "c"])

  ## Templates: resolved when a diff arrives

  defp resolve(%{} = node, inherited) do
    templates = Map.get(node, "p", inherited)
    node = Map.delete(node, "p")

    node =
      case node do
        %{"s" => index} when is_integer(index) ->
          Map.put(node, "s", template!(templates, index))

        _ ->
          node
      end

    Map.new(node, fn
      {"k", %{} = entries} -> {"k", resolve_entries(entries, templates)}
      {key, value} when key in @reserved -> {key, value}
      {key, %{} = child} -> {key, resolve(child, templates)}
      {key, value} -> {key, value}
    end)
  end

  defp resolve_entries(entries, templates) do
    Map.new(entries, fn
      {key, %{} = entry} when key not in @entry_meta -> {key, resolve_children(entry, templates)}
      {key, [old, %{} = diff]} -> {key, [old, resolve_children(diff, templates)]}
      other -> other
    end)
  end

  # An entry of a comprehension has no statics of its own: its dynamics are
  # resolved against the templates of the comprehension.
  defp resolve_children(entry, templates) do
    Map.new(entry, fn
      {key, %{} = child} -> {key, resolve(child, templates)}
      {key, value} -> {key, value}
    end)
  end

  defp template!(%{} = templates, index), do: Map.fetch!(templates, to_string(index))

  defp template!(_none, index),
    do: raise(ArgumentError, "statics point to template #{index}, but no templates were sent")

  ## Merge

  defp merge_tree(_target, %{"s" => _} = source), do: source
  defp merge_tree(target, %{"k" => %{} = _entries} = source), do: merge_keyed(target, source)

  defp merge_tree(target, source) do
    Enum.reduce(source, target, fn {key, value}, acc ->
      case {value, Map.get(acc, key)} do
        {%{} = new, %{} = old} when not is_map_key(new, "s") ->
          Map.put(acc, key, merge_tree(old, new))

        _ ->
          Map.put(acc, key, value)
      end
    end)
  end

  defp merge_keyed(target, %{"k" => source_entries} = source) do
    target_entries = Map.get(target, "k", %{})

    merged =
      source_entries
      |> Enum.reject(fn {key, _} -> key in @entry_meta end)
      |> Enum.reduce(target_entries, fn
        {position, [old, %{} = diff]}, acc ->
          Map.put(acc, position, merge_tree(Map.fetch!(target_entries, to_string(old)), diff))

        {position, old}, acc when is_integer(old) ->
          Map.put(acc, position, Map.fetch!(target_entries, to_string(old)))

        {position, %{} = diff}, acc ->
          Map.put(acc, position, merge_tree(Map.get(acc, position, %{}), diff))
      end)

    count = Map.fetch!(source_entries, "kc")

    merged =
      merged
      |> Map.reject(fn {key, _} -> key not in @entry_meta and String.to_integer(key) >= count end)
      |> Map.put("kc", count)

    target
    |> Map.put("k", merged)
    |> Map.merge(Map.take(source, ["stream"]))
  end

  ## Render

  defp render(%{"k" => %{"kc" => count} = entries, "s" => statics}) do
    for position <- 0..(count - 1)//1,
        do: dynamics(statics, Map.fetch!(entries, to_string(position)))
  end

  defp render(%{"s" => statics} = node), do: dynamics(statics, node)

  defp render(%{} = _node),
    do: raise(ArgumentError, "a rendered tree without statics cannot be shown")

  defp dynamics(statics, node) do
    {leading, [last]} = Enum.split(statics, -1)

    [
      leading
      |> Enum.with_index()
      |> Enum.map(fn {static, index} -> [static, dynamic(Map.get(node, to_string(index)))] end),
      last
    ]
  end

  defp dynamic(nil), do: ""
  defp dynamic(text) when is_binary(text), do: text
  defp dynamic(%{} = tree), do: render(tree)

  defp dynamic(component_id) when is_integer(component_id),
    do: raise(ArgumentError, "live component #{component_id} is not supported by the load test")

  defp dynamic(other), do: raise(ArgumentError, "cannot show #{inspect(other)}")
end
