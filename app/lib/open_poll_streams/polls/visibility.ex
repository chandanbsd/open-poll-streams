# The rule for who may see a poll's results.
defmodule OpenPollStreams.Polls.Visibility do
  @moduledoc "Who may see a poll's results (spec 5.2)."

  alias OpenPollStreams.Polls
  alias OpenPollStreams.Polls.Poll

  @type viewer :: :admin | {:voter, answered? :: boolean}

  @doc """
  Whether `viewer` may see the results of `poll` at `now`.

  Administrators always may. Everyone may once the poll is closed. While it is
  open, the poll's `results_visibility` decides for a voter. A viewer outside
  the two shapes raises `FunctionClauseError`.
  """
  @spec can_see_results?(Poll.t(), viewer, DateTime.t()) :: boolean
  def can_see_results?(%Poll{}, :admin, _now), do: true

  def can_see_results?(%Poll{} = poll, {:voter, answered?}, now) when is_boolean(answered?) do
    not Polls.open?(poll, now) or open_poll_voter_sees?(poll.results_visibility, answered?)
  end

  defp open_poll_voter_sees?(:everyone_live, _answered?), do: true
  defp open_poll_voter_sees?(:after_answering, answered?), do: answered?
  defp open_poll_voter_sees?(:admins_until_closed, _answered?), do: false
end
