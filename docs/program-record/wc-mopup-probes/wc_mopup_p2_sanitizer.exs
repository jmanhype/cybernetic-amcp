# WC mop-up probe P2 — M4: (a) the sanitizer crash against the LIVE
# Audit.Log process; (b) the proposed struct clause's hash round-trip
# invariant, executed; (c) what Jason actually does with Decimal/DateTime.
# Run: MIX_ENV=test mix run --no-start <this file>  (built tree @07d0c17)
alias Cybernetic.Audit.Log

dir = Path.join(System.tmp_dir!(), "wc_mopup_audit_#{System.unique_integer([:positive])}")
File.mkdir_p!(dir)

IO.puts("== (a) live Audit.Log + DateTime payload ==")
{:ok, pid} = GenServer.start(Log, [dir: dir], name: Log)
IO.inspect(pid, label: "log pid")
IO.inspect(Log.record(:wc_probe, %{"at" => DateTime.utc_now(), "n" => 1}), label: "record return")
Process.sleep(300)
IO.inspect(Process.alive?(pid), label: "log process alive after DateTime payload?")
IO.inspect(Process.whereis(Log), label: "whereis after")

if Process.alive?(pid), do: GenServer.stop(pid)

IO.puts("\n== (c) Jason's own encodings ==")
IO.inspect(Jason.encode!(%{"t" => ~U[2026-11-29 00:00:00Z]}), label: "Jason DateTime")
IO.inspect(Jason.encode!(%{"d" => Decimal.new("1.50")}), label: "Jason Decimal 1.50")
IO.inspect(Jason.encode!(%{"d" => Decimal.new("1000")}), label: "Jason Decimal 1000")

IO.puts("\n== (b) proposed struct clause: round-trip invariant ==")

defmodule WcSafe do
  # verbatim current clauses + M4's proposed struct clause first
  def json_safe(%mod{} = term) do
    cond do
      mod in [DateTime, Date] -> mod.to_iso8601(term)
      mod == Time -> Time.to_iso8601(term)
      mod == NaiveDateTime -> NaiveDateTime.to_iso8601(term)
      mod == Decimal -> Decimal.to_string(term)
      true -> inspect(term)
    end
  end

  def json_safe(term) when is_map(term) do
    Map.new(term, fn {key, value} -> {to_string(key), json_safe(value)} end)
  end

  def json_safe(term) when is_list(term), do: Enum.map(term, &json_safe/1)
  def json_safe(term) when is_tuple(term), do: term |> Tuple.to_list() |> json_safe()
  def json_safe(term) when is_atom(term) and term not in [nil, true, false], do: Atom.to_string(term)
  def json_safe(term) when is_pid(term) or is_reference(term) or is_function(term) or is_port(term), do: inspect(term)
  def json_safe(term), do: term
end

payload = %{
  "at" => DateTime.utc_now(),
  "day" => ~D[2026-11-29],
  "dec" => Decimal.new("1.50"),
  "nested" => %{"uri" => %URI{host: "example.com", path: "/x"}, "list" => [~T[01:02:03], {:tuple, 1}]},
  "plain" => %{"a" => 1, "f" => 42.5}
}

sanitized = WcSafe.json_safe(payload)
IO.inspect(sanitized, label: "sanitized")
line = Jason.encode!(sanitized)
decoded = Jason.decode!(line)
IO.inspect(decoded == sanitized, label: "decode(encode(sanitized)) == sanitized")
h1 = Log.entry_hash(7, "2026-11-29T00:00:00Z", "wc", sanitized, "genesis")
h2 = Log.entry_hash(7, "2026-11-29T00:00:00Z", "wc", decoded, "genesis")
IO.inspect(h1 == h2, label: "entry_hash stable across JSON round-trip")

IO.puts("\n== (b2) OLD entries under the NEW clause set: unchanged forms ==")
old_style = %{"a" => 1, "b" => ["x", true, nil], "c" => %{"d" => 2.5}}
IO.inspect(WcSafe.json_safe(old_style) == old_style, label: "previously-sanitizable payload unchanged")

IO.puts("\n== (b3) struct as a map KEY (does M4's clause cover it?) ==")
try do
  WcSafe.json_safe(%{~D[2026-11-29] => "x"}) |> IO.inspect(label: "struct key result")
rescue
  e -> IO.puts("struct key RAISES: #{inspect(e.__struct__)}")
end

File.rm_rf!(dir)
IO.puts("\nDONE")
