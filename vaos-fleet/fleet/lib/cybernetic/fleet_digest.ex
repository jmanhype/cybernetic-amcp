defmodule Cybernetic.FleetDigest do
  @moduledoc """
  Local fleet digest delivery: a deterministic projection of the
  audit record into files on this host, and nothing else.

  This is the §9.1 digest (Needs owner now / Health / Activity)
  plus a §11 Phase 1 batch-review packet mode. It is deliberately
  NOT `Cybernetic.Trust.Digest` (a pure projection over trust
  ledger rows, untouched here), NOT a sender (no email, WhatsApp,
  Telegram, webhook, GitHub comment, or any network), and NOT an
  LLM summary. The generator reads the audit JSONL files only —
  it can summarize nothing the record does not hold, and where
  the record does not hold something (modes on older records, snapshot
  sizes, a promotion-clearing record, gate misclassifications
  nobody marked) the digest says `unknown` or names the limit
  instead of inferring it.

  ## Cadence: manual only

  There is no scheduler and no interval setting. Digest cadence
  and channel for a live instance are an owner ruling the
  reference spec leaves open (OQ-1); this kit does not invent one
  as a default. The floor the spec does set — a digest for every
  batch review — is the operator running `bin/digest` (or
  `generate/1` over RPC) when they review. An operator who wants
  a cadence can call the same command from their own scheduler;
  that choice, and its channel, stays theirs.

  ## Contract

    * Source: `audit-YYYY-MM-DD.jsonl` files in the audit
      directory (`:audit_log_dir` app config, i.e.
      `VAOS_FLEET_AUDIT_LOG_DIR`), read directly from disk. The
      hash chain is not re-verified here — `Audit.Log.verify_chain/0`
      is that check, and the digest says so.
    * Destination: `VAOS_FLEET_DIGEST_DIR`, which must name an
      absolute directory when the digest runs. It is NOT required
      at daemon boot (the daemon writes no digest; requiring it
      would break every existing boot proof for a manual command),
      so a missing or relative value fails this command plainly
      and changes nothing else.
    * Window: UTC dates, `--from`/`--to` both inclusive, either
      omittable (omitted both = every record). Global-stop state
      is derived as of the window end, including stop/lift
      records before the window, exactly as intake derives it.
    * Output: Markdown for the owner and JSON for machines, same
      data, counts computed from the lists they summarize.
      Filenames derive from the window and mode only; content
      carries no wall-clock `generated_at` and no host paths, so
      rerunning over the same records is byte-identical. Writes
      are tmp-file-plus-rename in the destination directory.
    * Corrupt lines (invalid JSON, or a missing/ill-typed
      `seq`/`ts`/`type`/`payload`) are quarantined: counted and
      located by file and line in the digest, never silently
      dropped, never echoed (a corrupt line's raw bytes are not
      audit-safe). The count is directory-wide, because a corrupt
      line has no trustworthy timestamp to window by.
    * Fields are allowlisted per record type, scalar only. Raw
      bodies, mandates, credentials, tokens, nested evidence and
      every other payload key never reach the digest; allowlisted
      strings matching known secret shapes are redacted whole.

  Reading while the daemon runs is safe but not transactional:
  `Audit.Log.record/2` is an asynchronous cast, so a record cast
  in the same instant may land after the read. The digest is a
  projection of the files as read, and a rerun is cheap.

  ## Batch review

  `mode: :batch_review` adds, per repo x kind category: would-act
  count, matched rules and versions as recorded, eligibility
  evidence against the spec's PROPOSED threshold (>= 5 would-acts
  with zero gate misclassifications found in review — a proposal
  in the reference spec, not a ruling this kit makes), and the
  Phase 1 kill-criteria checks the audit record can actually
  answer. Misclassifications are `unknown` unless the operator
  supplies a marks file (one trigger id per line, `#` comments):
  only a human review can find one, so only a human input can
  clear one. Nothing here graduates a category, changes a mode,
  or enables anything; eligibility evidence is evidence for an
  owner ruling that still needs its budget-gate proof.
  """

  @audit_file ~r/\Aaudit-\d{4}-\d{2}-\d{2}\.jsonl\z/
  @would_act_threshold 5
  @unavailable_exhausted_at 3

  # Known credential shapes. Allowlisting is the primary defence;
  # this catches a secret that landed in an allowlisted string
  # (an exception message in a filter_reason, say).
  @secret_shapes [
    ~r/ghp_[A-Za-z0-9]{20,}/,
    ~r/github_pat_[A-Za-z0-9_]{20,}/,
    ~r/gho_[A-Za-z0-9]{20,}/,
    ~r/sk-[A-Za-z0-9\-_]{20,}/,
    ~r/xox[baprs]-[A-Za-z0-9\-]{10,}/,
    ~r/AKIA[0-9A-Z]{16}/,
    ~r/-----BEGIN [A-Z ]*PRIVATE KEY-----/,
    ~r/(?i)\bbearer\s+[A-Za-z0-9\-_\.]{16,}/
  ]

  @type mode :: :digest | :batch_review

  @doc """
  Generate a digest (or batch-review packet) and write it locally.

  Options: `:audit_dir`, `:digest_dir` (absolute paths; defaults
  from app config / `VAOS_FLEET_DIGEST_DIR`), `:from` and `:to`
  (`Date.t()`, inclusive, UTC), `:mode` (`:digest` default or
  `:batch_review`), `:marks_file` (operator misclassification
  marks, batch review only in meaning, accepted either way).

  Returns `{:ok, %{markdown: path, json: path, digest: map}}` or
  `{:error, message}` with a plain, secret-free message.
  """
  @spec generate(keyword()) :: {:ok, map()} | {:error, String.t()}
  def generate(opts \\ []) do
    with {:ok, audit_dir} <- audit_dir(opts),
         {:ok, digest_dir} <- digest_dir(opts),
         {:ok, window} <- window(opts),
         {:ok, marks} <- marks(opts) do
      mode = Keyword.get(opts, :mode, :digest)
      {entries, corrupt, files} = read_audit(audit_dir)
      digest = build(entries, corrupt, files, window, mode, marks)
      base = Path.join(digest_dir, file_stem(window, mode))

      with :ok <- atomic_write(base <> ".md", render_markdown(digest)),
           :ok <- atomic_write(base <> ".json", Jason.encode!(digest, pretty: true) <> "\n") do
        {:ok, %{markdown: base <> ".md", json: base <> ".json", digest: digest}}
      end
    end
  end

  @doc """
  Command-line entry (`bin/digest`): parse argv, generate, print
  the two paths. Raises plainly on any defect so the release
  script exits non-zero.
  """
  @spec main([String.t()]) :: :ok
  def main(argv) do
    case parse(argv) do
      :help ->
        IO.puts(usage())
        :ok

      {:ok, opts} ->
        case generate(opts) do
          {:ok, %{markdown: md, json: json}} ->
            IO.puts("digest written: #{md}")
            IO.puts("digest written: #{json}")
            :ok

          {:error, message} ->
            raise message
        end

      {:error, message} ->
        raise message <> "\n\n" <> usage()
    end
  end

  @doc "The `bin/digest` usage text."
  @spec usage() :: String.t()
  def usage do
    """
    Usage: bin/digest [--from YYYY-MM-DD] [--to YYYY-MM-DD]
                      [--batch-review] [--marks PATH]

    Writes a local digest (Markdown + JSON) of the audit record to
    VAOS_FLEET_DIGEST_DIR (absolute; required for this command only,
    never at daemon boot). Dates are UTC and inclusive; omit both
    for every record. --batch-review adds the observe batch packet;
    --marks names an operator file of misclassified trigger ids,
    one per line (# comments allowed). Manual only: no schedule, no
    sender, no network. Rerunning over the same records rewrites
    the same bytes.\
    """
  end

  defp parse(argv), do: parse(argv, [])

  defp parse([], opts), do: {:ok, opts}
  defp parse(["--help" | _rest], _opts), do: :help
  defp parse(["-h" | _rest], _opts), do: :help

  defp parse(["--batch-review" | rest], opts),
    do: parse(rest, Keyword.put(opts, :mode, :batch_review))

  defp parse([flag, value | rest], opts) when flag in ["--from", "--to"] do
    case Date.from_iso8601(value) do
      {:ok, date} ->
        key = if flag == "--from", do: :from, else: :to
        parse(rest, Keyword.put(opts, key, date))

      {:error, _} ->
        {:error, "#{flag} must be a UTC date, YYYY-MM-DD"}
    end
  end

  defp parse(["--marks", path | rest], opts),
    do: parse(rest, Keyword.put(opts, :marks_file, path))

  defp parse([other | _rest], _opts), do: {:error, "unknown or incomplete argument: #{other}"}

  # ------------------------------------------------------------------
  # Directories, window, marks

  defp audit_dir(opts) do
    dir = Keyword.get(opts, :audit_dir) || Application.get_env(:cybernetic, :audit_log_dir)

    cond do
      not (is_binary(dir) and Path.type(dir) == :absolute) ->
        {:error, "VAOS_FLEET_AUDIT_LOG_DIR must name an absolute audit directory"}

      not File.dir?(dir) ->
        {:error, "audit directory does not exist: #{dir}"}

      true ->
        {:ok, dir}
    end
  end

  defp digest_dir(opts) do
    dir =
      Keyword.get(opts, :digest_dir) || Application.get_env(:cybernetic, :digest_dir) ||
        System.get_env("VAOS_FLEET_DIGEST_DIR")

    if is_binary(dir) and dir != "" and Path.type(dir) == :absolute do
      {:ok, dir}
    else
      {:error,
       "VAOS_FLEET_DIGEST_DIR must name an absolute durable directory " <>
         "(required when the digest runs; the daemon does not need it)"}
    end
  end

  defp window(opts) do
    from = Keyword.get(opts, :from)
    to = Keyword.get(opts, :to)

    cond do
      not (is_nil(from) or match?(%Date{}, from)) ->
        {:error, "from must be a Date"}

      not (is_nil(to) or match?(%Date{}, to)) ->
        {:error, "to must be a Date"}

      from && to && Date.compare(from, to) == :gt ->
        {:error, "from must not be after to"}

      true ->
        {:ok,
         %{
           from: from,
           to: to,
           from_dt: from && DateTime.new!(from, ~T[00:00:00], "Etc/UTC"),
           # `to` is inclusive: the window ends at the next UTC midnight.
           until_dt: to && DateTime.new!(Date.add(to, 1), ~T[00:00:00], "Etc/UTC")
         }}
    end
  end

  defp marks(opts) do
    case Keyword.get(opts, :marks_file) do
      nil ->
        {:ok, nil}

      path ->
        case File.read(path) do
          {:ok, content} ->
            ids =
              content
              |> String.split("\n")
              |> Enum.map(&String.trim/1)
              |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))
              |> Enum.map(&scrub/1)
              |> Enum.uniq()
              |> Enum.sort()

            {:ok, ids}

          {:error, _reason} ->
            {:error, "marks file is not readable: #{path}"}
        end
    end
  end

  defp file_stem(window, mode) do
    prefix = if mode == :batch_review, do: "batch-review", else: "digest"

    suffix =
      case {window.from, window.to} do
        {nil, nil} -> "all"
        {from, nil} -> "from-#{from}"
        {nil, to} -> "until-#{to}"
        {from, to} -> "#{from}_#{to}"
      end

    "#{prefix}-#{suffix}"
  end

  # ------------------------------------------------------------------
  # Reading the audit record

  defp read_audit(dir) do
    files =
      case File.ls(dir) do
        {:ok, names} -> names |> Enum.filter(&Regex.match?(@audit_file, &1)) |> Enum.sort()
        {:error, _} -> []
      end

    {entries, corrupt} =
      Enum.reduce(files, {[], []}, fn name, {entries, corrupt} ->
        lines =
          case File.read(Path.join(dir, name)) do
            {:ok, content} -> String.split(content, "\n")
            {:error, _} -> []
          end

        lines
        |> Enum.with_index(1)
        |> Enum.reduce({entries, corrupt}, fn {line, number}, {entries, corrupt} ->
          cond do
            String.trim(line) == "" ->
              {entries, corrupt}

            entry = decode_entry(line) ->
              {[entry | entries], corrupt}

            true ->
              {entries, [%{"file" => name, "line" => number} | corrupt]}
          end
        end)
      end)

    entries = Enum.sort_by(entries, &{&1.seq, &1.ts})
    corrupt = Enum.sort_by(corrupt, &{&1["file"], &1["line"]})
    {entries, corrupt, files}
  end

  defp decode_entry(line) do
    with {:ok, %{"seq" => seq, "ts" => ts, "type" => type, "payload" => payload}} <-
           Jason.decode(line),
         true <- is_integer(seq) and is_binary(ts) and is_binary(type) and is_map(payload),
         {:ok, datetime, _offset} <- DateTime.from_iso8601(ts) do
      %{seq: seq, ts: ts, datetime: datetime, type: type, payload: payload}
    else
      _other -> nil
    end
  end

  defp in_window?(entry, window) do
    (is_nil(window.from_dt) or DateTime.compare(entry.datetime, window.from_dt) != :lt) and
      (is_nil(window.until_dt) or DateTime.compare(entry.datetime, window.until_dt) == :lt)
  end

  defp before_window_end?(entry, window) do
    is_nil(window.until_dt) or DateTime.compare(entry.datetime, window.until_dt) == :lt
  end

  # ------------------------------------------------------------------
  # Allowlisted field extraction

  defp s(payload, key) do
    case payload[key] do
      value when is_binary(value) -> scrub(value)
      _other -> nil
    end
  end

  defp i(payload, key) do
    case payload[key] do
      value when is_integer(value) -> value
      _other -> nil
    end
  end

  defp scrub(value) do
    if Enum.any?(@secret_shapes, &Regex.match?(&1, value)) do
      "[redacted: secret-shaped value]"
    else
      value |> String.replace(["\n", "\r"], " ") |> String.slice(0, 300)
    end
  end

  defp category(payload) do
    case payload["category"] do
      [repo, kind] when is_binary(repo) and is_binary(kind) ->
        %{"repo" => scrub(repo), "kind" => scrub(kind)}

      _other ->
        nil
    end
  end

  defp category_label(nil), do: "(no category recorded)"
  defp category_label(%{"repo" => repo, "kind" => kind}), do: "#{repo} x #{kind}"

  # A denial/reason in the record is a sanitized term: a string, or
  # a list whose head names the class (["budget_gate", ...]). Only
  # the class label is audit-safe to carry; the detail stays in the
  # audit file, reachable by seq.
  defp reason_label(value) when is_binary(value), do: scrub(value)
  defp reason_label([head | _rest]) when is_binary(head), do: scrub(head)
  defp reason_label(_other), do: nil

  defp base_row(entry), do: %{"seq" => entry.seq, "ts" => entry.ts}

  # Audit coordinates (Cybernetic.Audit.Coordinates),
  # allowlisted by VALUE as well as key: only the fixed
  # mode/grant vocabulary and well-formed candidate ids
  # pass, so a secret-shaped or invented string in an old
  # or hostile record cannot ride these fields. Absent
  # (older records) stays nil/unknown, never inferred.
  defp mode_field(payload, key) do
    case payload[key] do
      mode when mode in ["observe", "auto", "off", "unknown"] -> mode
      _other -> nil
    end
  end

  defp tool_grants(payload) do
    case payload["tool_grants"] do
      %{} = grants ->
        vocab = %{
          "magg_backend" => ["default_ceiling_unenumerated", "unknown"],
          "magg_management" => ["granted", "none", "unknown"],
          "non_magg" => ["outside_tool_access_gate", "unknown"]
        }

        Map.new(vocab, fn {key, allowed} ->
          {key, if(grants[key] in allowed, do: grants[key], else: "unknown")}
        end)

      _other ->
        nil
    end
  end

  defp coordinates(payload) do
    %{
      "accept_mode" => mode_field(payload, "accept_mode"),
      "effective_mode" => mode_field(payload, "effective_mode"),
      "tool_grants" => tool_grants(payload)
    }
  end

  defp accept_modes(payload) do
    case payload["accept_modes"] do
      %{} = modes ->
        for kind <- ~w(triage reviewer tester coder tool),
            %{} = entry <- [modes[kind]],
            into: %{} do
          {kind,
           %{
             "configured" => mode_field(entry, "configured"),
             "effective" => mode_field(entry, "effective")
           }}
        end

      _other ->
        nil
    end
  end

  # Per-item gate reasons from the cycle record,
  # allowlisted like the coordinates: `reason` and
  # `disposition` pass only in their closed vocabularies,
  # `accept_mode` only as a mode, the category only
  # well-formed; ids and the filter reason are scrubbed
  # strings (an `unavailable` filter reason can carry an
  # exception message). Absent on older records stays
  # nil, never inferred; a present list keeps its order
  # and drops malformed entries rather than inventing
  # fields for them. The digest row caps the list (the
  # audit record itself is uncapped — it is the canonical
  # per-item evidence) and counts what it truncated.
  @gate_reasons ~w(admission_disabled global_stop discovery_failed
                   prior_disposition_not_revived seen_version_recorded
                   prior_trigger_undecided disposition_not_positive
                   category_repo_mismatch category_malformed category_not_auto)
  @dispositions ~w(would_accept accepted ignored_filtered deferred_to_backstop duplicate
                   unavailable)
  @gate_reasons_cap 50

  defp gate_reasons_truncated(payload) do
    case payload["gate_reasons"] do
      entries when is_list(entries) -> max(length(entries) - @gate_reasons_cap, 0)
      _other -> nil
    end
  end

  defp gate_reasons(payload) do
    case payload["gate_reasons"] do
      entries when is_list(entries) ->
        entries
        |> Enum.take(@gate_reasons_cap)
        |> Enum.flat_map(fn
          %{} = entry ->
            if entry["reason"] in @gate_reasons do
              [
                %{
                  "item_id" => s(entry, "item_id"),
                  "item_version" => s(entry, "item_version"),
                  "number" => i(entry, "number"),
                  "reason" => entry["reason"],
                  "disposition" =>
                    if(entry["disposition"] in @dispositions, do: entry["disposition"]),
                  "filter_reason" => s(entry, "filter_reason"),
                  "seen_state" => s(entry, "seen_state"),
                  "category" => gate_category(entry),
                  "accept_mode" => mode_field(entry, "accept_mode"),
                  "trigger_id" => s(entry, "trigger_id"),
                  "prior_disposition" => entry["prior_disposition"] == true
                }
              ]
            else
              []
            end

          _other ->
            []
        end)

      _other ->
        nil
    end
  end

  defp gate_category(entry) do
    case entry["category"] do
      %{"repo" => repo, "kind" => kind} when is_binary(repo) and is_binary(kind) ->
        %{"repo" => scrub(repo), "kind" => scrub(kind)}

      _other ->
        nil
    end
  end

  defp candidate_field(payload, key) do
    case payload[key] do
      "unknown" -> "unknown"
      id when is_binary(id) -> if Regex.match?(~r/\Acand:v1:[0-9a-f]{64}\z/, id), do: id
      _other -> nil
    end
  end

  defp improvement_row(entry) do
    p = entry.payload

    Map.merge(base_row(entry), %{
      "record_type" => entry.type,
      "child_id" => s(p, "child_id"),
      "improvement_id" => s(p, "improvement_id"),
      "candidate_id" => candidate_field(p, "candidate_id"),
      "parent_candidate_id" => candidate_field(p, "parent_candidate_id"),
      "improvement_type" => s(p, "type"),
      "key" => s(p, "key"),
      "verdict" => s(p, "verdict"),
      "reason" => reason_label(p["reason"]),
      "cycle" => i(p, "cycle"),
      "tool_grants" => tool_grants(p)
    })
  end

  defp disposition_row(entry) do
    p = entry.payload

    Map.merge(base_row(entry), %{
      "trigger_id" => s(p, "trigger_id"),
      "disposition" => s(p, "disposition"),
      "filter_reason" => s(p, "filter_reason"),
      "category" => category(p),
      "matched_rule" => s(p, "matched_rule"),
      "matched_rule_version" => i(p, "matched_rule_version"),
      "rules_version" => i(p, "rules_version"),
      "strength" => s(p, "strength"),
      "seen_state" => s(p, "seen_state")
    })
    |> Map.merge(coordinates(p))
  end

  defp trigger_row(entry) do
    p = entry.payload

    Map.merge(base_row(entry), %{
      "trigger_id" => s(p, "trigger_id"),
      "event_type" => s(p, "event_type"),
      "action" => s(p, "action"),
      "sender" => s(p, "sender"),
      "repo" => s(p, "repo"),
      "item_id" => s(p, "item_id"),
      "transport" => s(p, "transport")
    })
  end

  defp cycle_row(entry) do
    p = entry.payload

    Map.merge(base_row(entry), %{
      "node_id" => s(p, "node_id"),
      "cycle" => i(p, "cycle"),
      "outcome" => s(p, "outcome"),
      "reason" => reason_label(p["reason"]),
      "items_new" => i(p, "items_new"),
      "snapshot_items" => i(p, "snapshot_items"),
      "feed_pages" => i(p, "feed_pages"),
      "eligible" => i(p, "eligible"),
      "gated" => i(p, "gated"),
      "gate_reasons" => gate_reasons(p),
      "gate_reasons_truncated" => gate_reasons_truncated(p),
      "admitted" => i(p, "admitted"),
      "denied" => i(p, "denied"),
      "dead_lettered" => i(p, "dead_lettered"),
      "settlement" => s(p, "settlement"),
      "workers_active" => i(p, "workers_active"),
      "accept_modes" => accept_modes(p),
      "admission_enabled" => if(is_boolean(p["admission_enabled"]), do: p["admission_enabled"]),
      "tool_grants" => tool_grants(p)
    })
  end

  defp accepted_row(entry) do
    p = entry.payload

    Map.merge(base_row(entry), %{
      "node_id" => s(p, "node_id"),
      "item_id" => s(p, "item_id"),
      "item_version" => s(p, "item_version"),
      "kind" => s(p, "kind"),
      "path" => s(p, "path"),
      "trigger_id" => s(p, "trigger_id"),
      "matched_rule" => s(p, "matched_rule"),
      "reserved_tokens" => i(p, "reserved_tokens"),
      "token_basis" => s(p, "token_basis")
    })
    |> Map.merge(coordinates(p))
  end

  defp denied_row(entry) do
    p = entry.payload

    Map.merge(base_row(entry), %{
      "node_id" => s(p, "node_id"),
      "item_id" => s(p, "item_id"),
      "kind" => s(p, "kind"),
      "denial" => reason_label(p["denial"])
    })
    |> Map.merge(coordinates(p))
  end

  defp dead_letter_row(entry) do
    p = entry.payload

    Map.merge(base_row(entry), %{
      "node_id" => s(p, "node_id"),
      "item_id" => s(p, "item_id"),
      "item_version" => s(p, "item_version"),
      "kind" => s(p, "kind"),
      "attempts" => i(p, "attempts")
    })
    |> Map.merge(coordinates(p))
  end

  defp patch_row(entry) do
    p = entry.payload

    Map.merge(base_row(entry), %{
      "node_id" => s(p, "node_id"),
      "item_id" => s(p, "item_id"),
      "item_version" => s(p, "item_version"),
      "status" => s(p, "status")
    })
    |> Map.merge(coordinates(p))
  end

  defp intervention_row(entry) do
    p = entry.payload

    Map.merge(base_row(entry), %{
      "child_id" => s(p, "child_id"),
      "rung" => s(p, "rung"),
      "signal" => s(p, "signal")
    })
  end

  defp stop_row(entry) do
    p = entry.payload

    Map.merge(base_row(entry), %{
      "type" => entry.type,
      "instruction_ref" => s(p, "instruction_ref"),
      "scope" => s(p, "scope"),
      "source" => s(p, "source")
    })
  end

  # The budget gate's own balance, numeric allowlist only, from
  # whichever record carried it (accepted / denied / disposition).
  defp budget_row(entry) do
    case entry.payload["gate_state"] do
      %{"known" => true} = gate ->
        Map.merge(base_row(entry), %{
          "record_type" => entry.type,
          "node_id" => s(gate, "node_id"),
          "day" => s(gate, "day"),
          "path" => s(gate, "path"),
          "coder_task_cap" => i(gate, "coder_task_cap"),
          "coder_tasks_spent" => i(gate, "coder_tasks_spent"),
          "coder_tasks_reserved" => i(gate, "coder_tasks_reserved"),
          "coder_tasks_remaining" => i(gate, "coder_tasks_remaining"),
          "token_ceiling" => i(gate, "token_ceiling"),
          "tokens_spent" => i(gate, "tokens_spent"),
          "tokens_reserved" => i(gate, "tokens_reserved"),
          "tokens_remaining" => i(gate, "tokens_remaining")
        })

      _other ->
        nil
    end
  end

  # ------------------------------------------------------------------
  # Building the digest

  defp build(entries, corrupt, files, window, mode, marks) do
    in_window = Enum.filter(entries, &in_window?(&1, window))
    by_type = fn type -> Enum.filter(in_window, &(&1.type == type)) end

    dispositions = Enum.map(by_type.("fleet_trigger_disposition"), &disposition_row/1)
    triggers = Enum.map(by_type.("fleet_trigger_received"), &trigger_row/1)
    cycles = Enum.map(by_type.("sdlc_cycle"), &cycle_row/1)
    accepted = Enum.map(by_type.("s1_task_accepted"), &accepted_row/1)
    denied = Enum.map(by_type.("s1_task_denied"), &denied_row/1)
    dead_letters = Enum.map(by_type.("s1_item_dead_lettered"), &dead_letter_row/1)
    interventions = Enum.map(by_type.("algedonic_intervention"), &intervention_row/1)

    improvements =
      in_window
      |> Enum.filter(&(&1.type in ~w(improvement_generated improvement_refused improvement_applied
                        improvement_scored improvement_kept improvement_rolled_back
                        improvement_failed improvement_unscored)))
      |> Enum.map(&improvement_row/1)

    patches =
      by_type.("s1_patch_gated")
      |> Enum.map(&patch_row/1)
      |> Enum.filter(&(&1["status"] in ["verified", "human_required"]))

    stop = stop_state(entries, window)
    exhausted = exhausted_unavailable(entries, dispositions, window)

    digest = %{
      "kind" => if(mode == :batch_review, do: "batch_review", else: "digest"),
      "source" => "audit JSONL only; hash chain not re-verified here (Audit.Log.verify_chain/0)",
      "cadence" => "manual only; no schedule and no sender ship in this kit",
      "window" => %{
        "from" => window.from && Date.to_iso8601(window.from),
        "to" => window.to && Date.to_iso8601(window.to),
        "timezone" => "UTC",
        "bounds" => "dates inclusive; an omitted bound is unbounded"
      },
      "audit_files" => files,
      "records_in_window" => length(in_window),
      "corrupt_lines" => %{
        "count" => length(corrupt),
        "scope" => "whole audit directory (a corrupt line has no trustworthy timestamp)",
        "locations" => corrupt
      },
      "needs_owner_now" =>
        needs_owner(stop, dead_letters, patches, exhausted, interventions, denied, dispositions),
      "health" => health(in_window, cycles, dead_letters, interventions, stop, corrupt),
      "activity" => %{
        "triggers_received" => %{"count" => length(triggers), "rows" => triggers},
        "dispositions" => %{
          "count" => length(dispositions),
          "by_disposition" => count_by(dispositions, &(&1["disposition"] || "(none recorded)")),
          "by_category_and_mode" => category_counts(dispositions),
          "rows" => dispositions
        },
        "would_acts" => would_acts(dispositions),
        "cycles" => %{
          "count" => length(cycles),
          "totals" => cycle_totals(cycles),
          "rows" => cycles
        },
        "admissions" => %{"count" => length(accepted), "rows" => accepted},
        "denials" => %{"count" => length(denied), "rows" => denied},
        "improvements" => %{"count" => length(improvements), "rows" => improvements},
        "fleet_passes" => length(by_type.("fleet_pass")),
        "stop_records_in_window" =>
          in_window
          |> Enum.filter(&(&1.type in ["fleet_global_stop", "fleet_global_stop_lifted"]))
          |> Enum.map(&stop_row/1)
      },
      "limits" => limits()
    }

    if mode == :batch_review do
      Map.put(
        digest,
        "batch_review",
        batch_review(entries, window, dispositions, triggers, accepted, in_window, corrupt, marks)
      )
    else
      digest
    end
  end

  defp limits do
    [
      "Polling paginates the open issues/PRs list exact-or-refused (50 per page, max 20 pages / 1,000 items): a bound hit, malformed or cyclic link, duplicate, or mid-pagination error is a feed_unavailable cycle with the reason recorded, never a truncated snapshot. Cycle rows carry snapshot_items and feed_pages when the feed reported them; older records lack both.",
      "Newer cycle records carry per-kind configured/effective accept modes and work records their final category mode plus tool grants (Audit.Coordinates); older records lack them (nil here, never inferred), so a window of old records still cannot by itself prove it was all-observe. Observed tools are not grants; improvement parent_candidate_id is unknown because no candidate derives from another.",
      "No record clears a gated patch, so verified/human_required rows are those gated in the window, not a proven still-awaiting queue.",
      "No disposition in this kit is marked immediate (the shipped rules carry communication: digest), so there is no immediate class to surface.",
      "Counts reconcile to the lists in this file; detail behind a row (mandate, evidence, denial term) stays in the audit file, reachable by seq."
    ]
  end

  defp stop_state(entries, window) do
    latest =
      entries
      |> Enum.filter(
        &(&1.type in ["fleet_global_stop", "fleet_global_stop_lifted"] and
            before_window_end?(&1, window))
      )
      |> List.last()

    case latest do
      nil ->
        %{"standing" => false, "latest_record" => nil}

      entry ->
        %{"standing" => entry.type == "fleet_global_stop", "latest_record" => stop_row(entry)}
    end
  end

  # §10.1: unavailable is retried at most 2 re-offers, so a third
  # unavailable disposition for one trigger is the exhausted one.
  defp exhausted_unavailable(entries, dispositions, window) do
    totals =
      entries
      |> Enum.filter(
        &(&1.type == "fleet_trigger_disposition" and
            &1.payload["disposition"] == "unavailable" and before_window_end?(&1, window))
      )
      |> Enum.frequencies_by(& &1.payload["trigger_id"])

    dispositions
    |> Enum.filter(&(&1["disposition"] == "unavailable"))
    |> Enum.filter(&(Map.get(totals, &1["trigger_id"], 0) >= @unavailable_exhausted_at))
    |> Enum.uniq_by(& &1["trigger_id"])
    |> Enum.map(&Map.put(&1, "unavailable_total", Map.get(totals, &1["trigger_id"])))
  end

  defp needs_owner(stop, dead_letters, patches, exhausted, interventions, denied, dispositions) do
    ladder = Enum.filter(interventions, &(&1["rung"] in ["suspend", "retire"]))

    budget_closures =
      Enum.count(denied, &(&1["denial"] == "budget_gate")) +
        Enum.count(dispositions, &String.starts_with?(&1["filter_reason"] || "", "budget_gate:"))

    %{
      "global_stop" => stop,
      "dead_lettered" => %{"count" => length(dead_letters), "rows" => dead_letters},
      "patches_gated_verified_or_human_required" => %{
        "count" => length(patches),
        "note" => "human-only promotion; no record clears a gated patch (see limits)",
        "rows" => patches
      },
      "unavailable_exhausted_retry" => %{"count" => length(exhausted), "rows" => exhausted},
      "ladder_suspend_or_retire" => %{"count" => length(ladder), "rows" => ladder},
      "budget_gate_closures" => budget_closures,
      "immediate" => "none recorded; no shipped rule marks a class immediate"
    }
  end

  defp health(in_window, cycles, dead_letters, interventions, stop, corrupt) do
    last_cycle_by_node =
      cycles
      |> Enum.group_by(& &1["node_id"])
      |> Enum.map(fn {_node, rows} -> List.last(rows) end)
      |> Enum.sort_by(& &1["node_id"])

    budget =
      in_window
      |> Enum.map(&budget_row/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.group_by(& &1["node_id"])
      |> Enum.map(fn {_node, rows} -> List.last(rows) end)
      |> Enum.sort_by(& &1["node_id"])

    %{
      "global_stop_standing" => stop["standing"],
      "corrupt_lines_directory_wide" => length(corrupt),
      "cycles" => length(cycles),
      "feed_unavailable_cycles" => Enum.count(cycles, &(&1["outcome"] == "feed_unavailable")),
      "drain_timeout_cycles" => Enum.count(cycles, &(&1["outcome"] == "drain_timeout")),
      "dead_lettered_in_window" => length(dead_letters),
      "interventions_by_rung" => count_by(interventions, &(&1["rung"] || "(none recorded)")),
      "last_cycle_by_node" => last_cycle_by_node,
      "last_budget_gate_state_by_node" => budget
    }
  end

  defp count_by(rows, fun) do
    rows
    |> Enum.frequencies_by(fun)
    |> Enum.sort_by(fn {key, _count} -> key end)
    |> Enum.map(fn {key, count} -> %{"key" => key, "count" => count} end)
  end

  defp category_counts(dispositions) do
    dispositions
    |> Enum.group_by(fn row ->
      {category_label(row["category"]), row["accept_mode"], row["effective_mode"],
       row["disposition"]}
    end)
    |> Enum.map(fn {{category, accept, effective, disposition}, rows} ->
      %{
        "category" => category,
        "accept_mode" => accept,
        "effective_mode" => effective,
        "disposition" => disposition,
        "count" => length(rows)
      }
    end)
    |> Enum.sort_by(
      &{&1["category"], &1["accept_mode"] || "", &1["effective_mode"] || "",
       &1["disposition"] || ""}
    )
  end

  defp would_acts(dispositions) do
    rows =
      dispositions
      |> Enum.filter(&(&1["disposition"] == "would_accept"))
      |> Enum.map(fn row ->
        reason =
          cond do
            row["matched_rule"] ->
              "matched rule #{row["matched_rule"]} v#{row["matched_rule_version"]}"

            true ->
              "no matched rule recorded (hint path in this kit's intake)"
          end

        Map.put(row, "reason", reason)
      end)

    %{"count" => length(rows), "rows" => rows}
  end

  defp cycle_totals(cycles) do
    Map.new(["items_new", "eligible", "gated", "admitted", "denied"], fn key ->
      {key, cycles |> Enum.map(&(&1[key] || 0)) |> Enum.sum()}
    end)
  end

  # ------------------------------------------------------------------
  # Batch review packet

  defp batch_review(entries, window, dispositions, triggers, accepted, in_window, corrupt, marks) do
    would = would_acts(dispositions)["rows"]
    marked = MapSet.new(marks || [])

    categories =
      would
      |> Enum.group_by(&category_label(&1["category"]))
      |> Enum.map(fn {label, rows} -> category_evidence(label, rows, marks, marked) end)
      |> Enum.sort_by(& &1["category"])

    disposed_ids =
      entries
      |> Enum.filter(&(&1.type == "fleet_trigger_disposition" and before_window_end?(&1, window)))
      |> MapSet.new(& &1.payload["trigger_id"])

    undisposed =
      triggers
      |> Enum.reject(&MapSet.member?(disposed_ids, &1["trigger_id"]))
      |> Enum.uniq_by(& &1["trigger_id"])

    double_worked =
      accepted
      |> Enum.group_by(&{&1["item_id"], &1["item_version"]})
      |> Enum.filter(fn {_key, rows} -> length(rows) > 1 end)
      |> Enum.map(fn {{item, version}, rows} ->
        %{"item_id" => item, "item_version" => version, "admissions" => length(rows)}
      end)
      |> Enum.sort_by(&{&1["item_id"] || "", &1["item_version"] || ""})

    duplicate_acceptances =
      in_window
      |> Enum.filter(&(&1.type == "s1_duplicate_acceptance"))
      |> Enum.map(fn entry ->
        Map.merge(base_row(entry), %{
          "node_id" => s(entry.payload, "node_id"),
          "item_id" => s(entry.payload, "item_id"),
          "item_version" => s(entry.payload, "item_version"),
          "attempt" => i(entry.payload, "attempt")
        })
      end)

    would_ids = MapSet.new(would, & &1["trigger_id"])

    %{
      "threshold" =>
        ">= #{@would_act_threshold} would-acts with zero gate misclassifications found in " <>
          "review — the reference spec's proposal, not a ruling this kit makes",
      "auto_graduation" =>
        "none: this packet is evidence for an owner ruling, one category at a time, " <>
          "still behind a proven budget gate; it changes no mode and enables nothing",
      "marks_file_supplied" => not is_nil(marks),
      "unmatched_marks" =>
        (marks || []) |> Enum.reject(&MapSet.member?(would_ids, &1)) |> Enum.sort(),
      "categories" => categories,
      "kill_criteria_checks" => %{
        "triggers_without_disposition" => %{
          "count" => length(undisposed),
          "rows" => undisposed,
          "note" => "any row here is a Phase 1 kill event in the reference spec"
        },
        "admissions_in_window" => %{
          "count" => length(accepted),
          "note" =>
            "newer cycle/work records carry final effective modes; older records do " <>
              "not, so observe integrity for an old window cannot be proven from the " <>
              "audit alone; in an all-observe window any admission is a kill event"
        },
        "double_worked_item_versions" => double_worked,
        "duplicate_acceptance_records" => duplicate_acceptances,
        "would_act_ledger_parity" =>
          "unknown: this kit ships no would-act ledger; the audit dispositions above are the canonical list",
        "corrupt_lines_directory_wide" => length(corrupt),
        "stop_records_in_window" =>
          Enum.count(
            in_window,
            &(&1.type in ["fleet_global_stop", "fleet_global_stop_lifted"])
          )
      }
    }
  end

  defp category_evidence(label, rows, marks, marked) do
    rules =
      rows
      |> Enum.map(fn row ->
        %{
          "matched_rule" => row["matched_rule"],
          "matched_rule_version" => row["matched_rule_version"],
          "rules_version" => row["rules_version"]
        }
      end)
      |> Enum.uniq()
      |> Enum.sort_by(&{&1["matched_rule"] || "", &1["matched_rule_version"] || 0})

    misclassified = Enum.filter(rows, &MapSet.member?(marked, &1["trigger_id"]))

    {misclassifications, eligibility} =
      cond do
        is_nil(marks) ->
          {"unknown (no operator marks file supplied)",
           if(length(rows) >= @would_act_threshold,
             do:
               "meets the proposed count; misclassifications unknown, so not yet eligible to rule on",
             else: "below the proposed count; misclassifications unknown"
           )}

        misclassified != [] ->
          {length(misclassified), "not eligible: marked gate misclassifications in review"}

        length(rows) >= @would_act_threshold ->
          {0,
           "eligible for an owner go-live ruling on this evidence (budget-gate proof still required)"}

        true ->
          {0, "below the proposed count"}
      end

    %{
      "category" => label,
      "would_acts" => length(rows),
      "accept_modes" =>
        rows |> Enum.map(&(&1["accept_mode"] || "(none recorded)")) |> Enum.uniq() |> Enum.sort(),
      "rules" => rules,
      "misclassifications" => misclassifications,
      "misclassified_trigger_ids" => Enum.map(misclassified, & &1["trigger_id"]),
      "eligibility_evidence" => eligibility,
      "rows" => rows
    }
  end

  # ------------------------------------------------------------------
  # Markdown

  defp render_markdown(d) do
    needs = d["needs_owner_now"]
    health = d["health"]
    activity = d["activity"]
    stop = needs["global_stop"]

    lines =
      [
        "# Fleet #{if d["kind"] == "batch_review", do: "batch review", else: "digest"} — #{window_label(d)}",
        "",
        "Source: #{d["source"]}. Cadence: #{d["cadence"]}. " <>
          "Records in window: #{d["records_in_window"]}. " <>
          "Audit files: #{Enum.join(d["audit_files"], ", ") |> blank_as("(none)")}.",
        "",
        corrupt_line(d),
        "",
        "## 1. Needs owner now",
        "",
        "- Global stop: #{if stop["standing"], do: "**STANDING**", else: "not standing"}" <>
          latest_stop(stop),
        "- Dead-lettered: #{needs["dead_lettered"]["count"]}",
        "- Patches gated verified/human_required: " <>
          "#{needs["patches_gated_verified_or_human_required"]["count"]} (#{needs["patches_gated_verified_or_human_required"]["note"]})",
        "- Unavailable, retry exhausted: #{needs["unavailable_exhausted_retry"]["count"]}",
        "- Ladder suspend/retire interventions: #{needs["ladder_suspend_or_retire"]["count"]}",
        "- Budget-gate closures: #{needs["budget_gate_closures"]}",
        "- Immediate: #{needs["immediate"]}",
        "",
        table(
          "Dead-lettered",
          needs["dead_lettered"]["rows"],
          ~w(seq ts node_id item_id item_version kind attempts)
        ),
        table(
          "Patches gated",
          needs["patches_gated_verified_or_human_required"]["rows"],
          ~w(seq ts node_id item_id item_version status)
        ),
        table(
          "Unavailable exhausted",
          needs["unavailable_exhausted_retry"]["rows"],
          ~w(seq ts trigger_id filter_reason unavailable_total)
        ),
        table(
          "Ladder",
          needs["ladder_suspend_or_retire"]["rows"],
          ~w(seq ts child_id rung signal)
        ),
        "## 2. Health",
        "",
        "- Cycles: #{health["cycles"]} (feed_unavailable #{health["feed_unavailable_cycles"]}, " <>
          "drain_timeout #{health["drain_timeout_cycles"]}); dead-lettered in window: " <>
          "#{health["dead_lettered_in_window"]}; corrupt lines (directory-wide): " <>
          "#{health["corrupt_lines_directory_wide"]}; global stop standing: #{health["global_stop_standing"]}",
        "- Interventions by rung: #{pairs(health["interventions_by_rung"])}",
        "",
        table(
          "Last cycle by node",
          health["last_cycle_by_node"],
          ~w(seq ts node_id cycle outcome items_new snapshot_items feed_pages eligible gated admitted denied dead_lettered settlement)
        ),
        table(
          "Last budget gate state by node",
          health["last_budget_gate_state_by_node"],
          ~w(seq ts node_id day path coder_task_cap coder_tasks_spent coder_tasks_reserved coder_tasks_remaining token_ceiling tokens_spent tokens_reserved tokens_remaining)
        ),
        "## 3. Activity",
        "",
        "- Triggers received: #{activity["triggers_received"]["count"]}; " <>
          "dispositions: #{activity["dispositions"]["count"]} " <>
          "(#{pairs(activity["dispositions"]["by_disposition"])}); " <>
          "would-acts: #{activity["would_acts"]["count"]}; fleet passes: #{activity["fleet_passes"]}",
        "- Cycles: #{activity["cycles"]["count"]}; totals " <>
          Enum.map_join(~w(items_new eligible gated admitted denied), ", ", fn key ->
            "#{key} #{activity["cycles"]["totals"][key]}"
          end) <>
          "; admissions (s1_task_accepted): #{activity["admissions"]["count"]}; " <>
          "denials: #{activity["denials"]["count"]}",
        "",
        table(
          "Dispositions by category and mode",
          activity["dispositions"]["by_category_and_mode"],
          ~w(category accept_mode effective_mode disposition count)
        ),
        table(
          "Would-acts",
          Enum.map(activity["would_acts"]["rows"], &flatten_category/1),
          ~w(seq ts trigger_id category accept_mode effective_mode strength reason)
        ),
        table(
          "All dispositions",
          Enum.map(activity["dispositions"]["rows"], &flatten_category/1),
          ~w(seq ts trigger_id disposition filter_reason category accept_mode effective_mode matched_rule matched_rule_version rules_version strength seen_state)
        ),
        table(
          "Admissions",
          activity["admissions"]["rows"],
          ~w(seq ts node_id item_id item_version kind path trigger_id matched_rule reserved_tokens token_basis accept_mode effective_mode)
        ),
        table(
          "Improvements",
          activity["improvements"]["rows"],
          ~w(seq ts record_type child_id improvement_id candidate_id parent_candidate_id improvement_type key verdict reason cycle)
        ),
        table("Denials", activity["denials"]["rows"], ~w(seq ts node_id item_id kind denial)),
        table(
          "Cycles",
          activity["cycles"]["rows"],
          ~w(seq ts node_id cycle outcome reason items_new snapshot_items feed_pages eligible gated admitted denied dead_lettered settlement)
        ),
        table(
          "Stop records in window",
          activity["stop_records_in_window"],
          ~w(seq ts type instruction_ref scope source)
        )
      ] ++ batch_markdown(d) ++ ["## Limits", ""] ++ Enum.map(d["limits"], &"- #{&1}") ++ [""]

    lines |> Enum.reject(&is_nil/1) |> Enum.join("\n")
  end

  defp batch_markdown(%{"batch_review" => batch}) do
    kill = batch["kill_criteria_checks"]

    category_lines =
      Enum.flat_map(batch["categories"], fn c ->
        [
          "### #{c["category"]}",
          "",
          "- Would-acts: #{c["would_acts"]}; accept modes: #{Enum.join(c["accept_modes"], ", ")}; " <>
            "misclassifications: #{c["misclassifications"]}",
          "- Rules: " <>
            (c["rules"]
             |> Enum.map_join("; ", fn r ->
               "#{r["matched_rule"] || "(no matched rule)"} v#{r["matched_rule_version"] || "-"} " <>
                 "(rules_version #{r["rules_version"] || "-"})"
             end)
             |> blank_as("(none)")),
          "- Eligibility evidence: #{c["eligibility_evidence"]}",
          "",
          table(
            "Would-acts",
            Enum.map(c["rows"], &flatten_category/1),
            ~w(seq ts trigger_id accept_mode effective_mode strength reason)
          )
        ]
      end)

    [
      "## Batch review packet",
      "",
      "Threshold: #{batch["threshold"]}.",
      "",
      "Auto-graduation: #{batch["auto_graduation"]}.",
      "",
      "- Marks file supplied: #{batch["marks_file_supplied"]}; " <>
        "unmatched marks: #{Enum.join(batch["unmatched_marks"], ", ") |> blank_as("(none)")}",
      ""
    ] ++
      category_lines ++
      [
        "### Kill-criteria checks (what the record can answer)",
        "",
        "- Triggers without a disposition: #{kill["triggers_without_disposition"]["count"]} " <>
          "(#{kill["triggers_without_disposition"]["note"]})",
        "- Admissions in window: #{kill["admissions_in_window"]["count"]} " <>
          "(#{kill["admissions_in_window"]["note"]})",
        "- Double-worked item versions: #{length(kill["double_worked_item_versions"])}; " <>
          "duplicate-acceptance records: #{length(kill["duplicate_acceptance_records"])}",
        "- Would-act ledger parity: #{kill["would_act_ledger_parity"]}",
        "- Corrupt lines (directory-wide): #{kill["corrupt_lines_directory_wide"]}; " <>
          "stop records in window: #{kill["stop_records_in_window"]}",
        "",
        table(
          "Triggers without disposition",
          kill["triggers_without_disposition"]["rows"],
          ~w(seq ts trigger_id repo item_id transport)
        ),
        table(
          "Double-worked item versions",
          kill["double_worked_item_versions"],
          ~w(item_id item_version admissions)
        )
      ]
  end

  defp batch_markdown(_digest), do: []

  defp window_label(d) do
    case {d["window"]["from"], d["window"]["to"]} do
      {nil, nil} -> "all records (UTC)"
      {from, nil} -> "from #{from} (UTC, inclusive)"
      {nil, to} -> "until #{to} (UTC, inclusive)"
      {from, to} -> "#{from} to #{to} (UTC, inclusive)"
    end
  end

  defp corrupt_line(d) do
    case d["corrupt_lines"]["count"] do
      0 ->
        "Corrupt audit lines: 0."

      count ->
        locations =
          Enum.map_join(d["corrupt_lines"]["locations"], ", ", &"#{&1["file"]}:#{&1["line"]}")

        "**Corrupt audit lines: #{count}** (#{d["corrupt_lines"]["scope"]}; " <>
          "quarantined, raw bytes not echoed): #{locations}."
    end
  end

  defp latest_stop(%{"latest_record" => nil}), do: " (no stop/lift record)"

  defp latest_stop(%{"latest_record" => record}) do
    " (latest: #{record["type"]} seq #{record["seq"]} at #{record["ts"]}" <>
      if(record["instruction_ref"], do: ", ref #{record["instruction_ref"]}", else: "") <> ")"
  end

  defp pairs([]), do: "(none)"
  defp pairs(rows), do: Enum.map_join(rows, ", ", &"#{&1["key"]} #{&1["count"]}")

  defp blank_as("", fallback), do: fallback
  defp blank_as(value, _fallback), do: value

  defp flatten_category(row), do: Map.put(row, "category", category_label(row["category"]))

  defp table(_title, [], _columns), do: nil

  defp table(title, rows, columns) do
    header = "| " <> Enum.join(columns, " | ") <> " |"
    rule = "| " <> Enum.map_join(columns, " | ", fn _ -> "---" end) <> " |"

    body =
      Enum.map(rows, fn row ->
        "| " <> Enum.map_join(columns, " | ", &cell(row[&1])) <> " |"
      end)

    Enum.join(["### #{title}", "", header, rule] ++ body ++ [""], "\n")
  end

  defp cell(nil), do: "-"
  defp cell(value) when is_integer(value) or is_boolean(value), do: to_string(value)

  defp cell(value) when is_binary(value) do
    value |> String.replace("|", "\\|") |> String.replace("`", "'")
  end

  defp cell(_other), do: "-"

  # ------------------------------------------------------------------
  # Atomic local write

  # As Cybernetic.Audit.Log: a digest directory this code
  # creates ends exactly 0700 (File.chmod/2 clears a setgid
  # inherited from the parent; the digest wrapper keeps the
  # operator's umask, so mkdir alone could leave 2770). An
  # existing directory is the operator's and is left as-is.
  defp ensure_dir(dir) do
    existed? = match?({:ok, _stat}, File.stat(dir))

    with :ok <- File.mkdir_p(dir) do
      if existed?, do: :ok, else: File.chmod(dir, 0o700)
    end
  end

  defp atomic_write(path, content) do
    dir = Path.dirname(path)

    with :ok <- ensure_dir(dir) do
      tmp =
        Path.join(
          dir,
          ".#{Path.basename(path)}.tmp-#{System.pid()}-#{System.unique_integer([:positive])}"
        )

      try do
        with {:ok, file} <- File.open(tmp, [:write, :binary]),
             :ok <- IO.binwrite(file, content),
             :ok <- :file.sync(file),
             :ok <- File.close(file),
             :ok <- File.rename(tmp, path) do
          :ok
        else
          {:error, reason} -> {:error, "digest write failed for #{path}: #{inspect(reason)}"}
        end
      after
        File.rm(tmp)
      end
    else
      {:error, reason} ->
        {:error, "digest directory is not writable: #{dir} (#{inspect(reason)})"}
    end
  end
end
