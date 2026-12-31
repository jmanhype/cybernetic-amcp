defmodule Cybernetic.TestSupport.AuditWait do
  @moduledoc """
  Poll for expected audit entries instead of sleeping a fixed
  settle (2026-12-11). `Cybernetic.Audit.Log.record/2` is a
  cast, and a cast from another process is not ordered against
  this test's `entries_between/2` call, so a fixed 150/200 ms
  sleep can red a positive read on a loaded host with no
  product fault. These helpers re-read through that same
  synchronous call until the expected entries are present or a
  deadline passes, then return the entries; the caller's exact
  count/field assertions run unchanged on top, so an overshoot
  still reds the assertion rather than timing out here.

  Polling cannot prove absence. A negative claim must first
  await a positive sentinel the same synchronous operation
  records last (for a cycle, its `sdlc_cycle` record, cast
  after dispositions and after the worker drain) and only then
  assert the forbidden entries are absent — see
  `assert_no_dispatch/1` in the observe-gating suite.

  Failure messages name what was expected and the sequence/type
  of what was seen, never payloads, so no fixture secret can
  ride into a test log.
  """

  alias Cybernetic.Audit.Log

  @default_timeout_ms 15_000
  @default_interval_ms 25

  @doc """
  Wait until `predicate.(entries)` is true; return the entries.
  `description` is what the failure message calls expected.
  Options: `:timeout_ms`, `:interval_ms`.
  """
  def await!(description, predicate, opts \\ []) when is_function(predicate, 1) do
    timeout = Keyword.get(opts, :timeout_ms, @default_timeout_ms)
    interval = Keyword.get(opts, :interval_ms, @default_interval_ms)
    deadline = System.monotonic_time(:millisecond) + timeout
    poll(description, predicate, deadline, timeout, interval)
  end

  @doc """
  Wait until at least the given count of each entry type is
  present (`%{"sdlc_cycle" => 1}`); return the entries. At
  least, not exactly: exactness stays the caller's assertion.
  """
  def await_counts!(counts, opts \\ []) when is_map(counts) do
    description =
      counts
      |> Enum.sort()
      |> Enum.map_join(", ", fn {type, n} -> "#{n} x #{type}" end)

    await!(
      description,
      fn entries -> Enum.all?(counts, fn {type, n} -> count(entries, type) >= n end) end,
      opts
    )
  end

  @doc "How many of `entries` carry `type`."
  def count(entries, type), do: Enum.count(entries, &(&1["type"] == type))

  defp poll(description, predicate, deadline, timeout, interval) do
    entries = Log.entries_between()

    cond do
      predicate.(entries) ->
        entries

      System.monotonic_time(:millisecond) >= deadline ->
        seen =
          case entries do
            [] -> "(none)"
            _ -> Enum.map_join(entries, ", ", &"#{&1["seq"]}:#{&1["type"]}")
          end

        ExUnit.Assertions.flunk(
          "timed out after #{timeout} ms waiting for audit entries: " <>
            "expected #{description}; seen (seq:type) #{seen}"
        )

      true ->
        Process.sleep(interval)
        poll(description, predicate, deadline, timeout, interval)
    end
  end
end
