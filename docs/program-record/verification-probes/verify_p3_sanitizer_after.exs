# Verification probe P3 — closing-audit charge 3: the Audit.Log
# sanitizer crash on struct payloads (execution-proven at 07d0c17:
# Protocol.UndefinedError inside the Log process; the WC before-state
# probe ../wc-mopup-probes/wc_mopup_p2_sanitizer.exs part (a) reproduced
# process DEATH).
#
# Part A re-runs the original reproduction against the FIXED code: a
# live standalone Audit.Log records a DateTime payload (plus one payload
# per named struct type and a non-temporal struct); the process must
# survive, the stored entries must round-trip, and the chain verifies.
#
# Part B builds a MIXED file: two lines written with the PRE-FIX
# json_safe clauses (copied verbatim from 07d0c17 below — plain payloads,
# the only kind pre-fix code could write) followed by post-fix lines
# recorded by the live fixed Log (which recovers the chain from the
# file); Log.verify_dir/1 must verify the whole file.
# Run: MIX_ENV=test mix run --no-start <this file>  (built tree @2c1610b)
alias Cybernetic.Audit.Log

# ---- verbatim PRE-FIX json_safe (07d0c17, audit/log.ex) ----
defmodule OldSafe do
  def json_safe(term) when is_map(term) do
    Map.new(term, fn {key, value} -> {to_string(key), json_safe(value)} end)
  end

  def json_safe(term) when is_list(term), do: Enum.map(term, &json_safe/1)
  def json_safe(term) when is_tuple(term), do: term |> Tuple.to_list() |> json_safe()

  def json_safe(term) when is_atom(term) and term not in [nil, true, false],
    do: Atom.to_string(term)

  def json_safe(term)
      when is_pid(term) or is_reference(term) or is_function(term) or is_port(term),
      do: inspect(term)

  def json_safe(term), do: term
end

checks = Agent.start_link(fn -> [] end) |> elem(1)

check = fn name, cond, detail ->
  Agent.update(checks, &[{name, cond} | &1])
  IO.puts("CHECK #{name}: #{if cond, do: "PASS", else: "FAIL"} — #{detail}")
end

## ============ Part A: the original reproduction, after-state ============
IO.puts("== Part A: live Audit.Log + struct payloads ==")
dir_a = Path.join(System.tmp_dir!(), "verify_audit_a_#{System.unique_integer([:positive])}")
File.mkdir_p!(dir_a)
{:ok, pid} = GenServer.start(Log, [dir: dir_a], name: Log)

dt = DateTime.utc_now()
IO.inspect(Log.record(:verify_probe, %{"at" => dt, "n" => 1}), label: "record(DateTime payload) returns")

Log.record(:verify_types, %{
  "day" => ~D[2026-11-29],
  "time" => ~T[01:02:03],
  "naive" => ~N[2026-11-29 01:02:03],
  "dec" => Decimal.new("1.50"),
  "uri" => %URI{host: "example.com", path: "/x"}
})

Process.sleep(300)
check.("Log process SURVIVES struct payloads", Process.alive?(pid), "alive? #{Process.alive?(pid)} (at 07d0c17: dead)")

entries = Log.entries_between()
check.("both entries are readable back", length(entries) == 2, "#{length(entries)} entries")

[dt_entry] = Enum.filter(entries, &(&1["type"] == "verify_probe"))
check.("DateTime payload round-trips to its ISO8601 string", dt_entry["payload"]["at"] == DateTime.to_iso8601(dt), inspect(dt_entry["payload"]))

[types_entry] = Enum.filter(entries, &(&1["type"] == "verify_types"))
p = types_entry["payload"]

check.(
  "Date/Time/NaiveDateTime take ISO forms; Decimal its string form",
  p["day"] == "2026-11-29" and p["time"] == "01:02:03" and p["naive"] == "2026-11-29T01:02:03" and p["dec"] == "1.50",
  inspect(p)
)

check.("non-temporal struct takes inspect form", is_binary(p["uri"]) and String.starts_with?(p["uri"], "%URI{"), inspect(p["uri"]))

case Log.verify_chain() do
  {:ok, info} -> check.("chain verifies over struct-bearing entries", true, inspect(info))
  other -> check.("chain verifies over struct-bearing entries", false, inspect(other))
end

GenServer.stop(pid)
File.rm_rf!(dir_a)

## ============ Part B: mixed pre/post-fix chain ============
IO.puts("\n== Part B: mixed file (2 pre-fix lines + post-fix lines) ==")
dir_b = Path.join(System.tmp_dir!(), "verify_audit_b_#{System.unique_integer([:positive])}")
File.mkdir_p!(dir_b)
today = Date.utc_today()
path = Path.join(dir_b, Log.file_name(today))

# Two entries exactly as PRE-FIX code would have written them (plain
# payloads sanitized by the verbatim old clauses; entry_hash/5 is
# byte-identical across the fix — verified against git show 07d0c17).
pre_entries =
  Enum.reduce(1..2, {"GENESIS", []}, fn seq, {prev, acc} ->
    ts = DateTime.to_iso8601(DateTime.utc_now())
    payload = OldSafe.json_safe(%{"pre_fix" => true, "n" => seq})
    hash = Log.entry_hash(seq, ts, "pre_fix_entry", payload, prev)

    line = %{
      "seq" => seq,
      "ts" => ts,
      "type" => "pre_fix_entry",
      "payload" => payload,
      "prev_hash" => prev,
      "hash" => hash
    }

    {hash, acc ++ [Jason.encode!(line)]}
  end)
  |> elem(1)

File.write!(path, Enum.join(pre_entries, "\n") <> "\n")
IO.puts("wrote 2 pre-fix lines to #{Path.basename(path)}")

# The fixed Log recovers the chain from the file and appends post-fix
# lines, including a struct payload the pre-fix code could not write.
{:ok, pid_b} = GenServer.start(Log, [dir: dir_b], name: Log)
Log.record(:post_fix_entry, %{"at" => DateTime.utc_now(), "mixed" => true})
Process.sleep(300)
check.("Log survives appending to a pre-fix chain", Process.alive?(pid_b), "alive? #{Process.alive?(pid_b)}")
GenServer.stop(pid_b)

case Log.verify_dir(dir_b) do
  {:ok, info} ->
    check.("verify_dir verifies the MIXED chain", info.entries == 3, inspect(info))

  other ->
    check.("verify_dir verifies the MIXED chain", false, inspect(other))
end

File.rm_rf!(dir_b)

results = Agent.get(checks, & &1) |> Enum.reverse()
failed = Enum.filter(results, fn {_, ok} -> not ok end)
IO.puts("\nPROBE_RESULT: #{length(results) - length(failed)}/#{length(results)} checks pass")
if failed != [], do: IO.puts("FAILURES: #{inspect(Enum.map(failed, &elem(&1, 0)))}")
IO.puts("DONE")
