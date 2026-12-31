defmodule Cybernetic.Trust.MergeException do
  @moduledoc """
  Executor core for the signed merge exception
  (union-test amendment, Jay-signed 2026-12-18).

  This module is the *pure* mechanics the audited CLI
  executor composes in the next leg; it performs no
  IO, no git, and no network calls itself:

    * `claim_payload/3` — the hash-chained audit
      record payload appended (single-flight, before
      any covered operation) to claim the exception;
    * `validate_candidate_diff/4` — the execution-
      boundary check on the *actual* candidate tree:
      exactly one added file at the permitted path,
      mode 100644, regular blob, bytes hashing to the
      pinned content hash, nothing modified or deleted;
    * `push_command/2` — the one authorized push form:
      the candidate commit to `refs/heads/main` with
      `--force-with-lease` pinned to the claim-time
      parent. Any other push form is not constructible
      here and remains envelope-denied;
    * `reconcile/3` — the crash-recovery decision over
      the audit chain and a GitHub main read-back:
      a claimed-but-unfinished exception finalizes as
      `:consumed` (merge proven on main) or
      `:orphaned` (main reachable, merge absent);
      while main is unreachable the state is
      `:uncertain` and nothing re-arms. Neither
      outcome ever authorizes a second merge.

  Authorization itself lives in
  `Cybernetic.Trust.EnvelopeVerify` (exception shape)
  and `Cybernetic.Trust.EnvelopePolicy` (claim-state
  refusal). This module grants nothing on its own.
  """

  @path "tests/test_guard_convergence.py"
  @content_hash "sha256:70b9f1c7a156eb35587a97b3f279796c56d621a586adae737b20eb7f8d35ec5a"
  @file_bytes 3961
  @sha_re ~r/\A[0-9a-f]{40}\z/
  # The one signed envelope this executor may act
  # under: the union-test amendment Jay signed
  # 2026-12-18 (Leg AJ). Any other envelope hash —
  # including a re-signed copy with a different hash —
  # is refused by the executor; a second merge needs
  # a new Jay-signed amendment and a new pin here.
  @signed_envelope_hash "sha256:df8d24aeeca8087d3f1eb5d7c1a3ef1e4d96120f010f4effb6e761cf43db995c"
  @repo_url "https://github.com/jmanhype/recastroom-studio.git"
  @claim_types ~w(merge_exception_claimed merge_exception_consumed
                  merge_exception_claim_orphaned)
  @record_kinds ~w(claimed consumed claim_orphaned)

  @doc "The one permitted path."
  def path, do: @path

  @doc "The pinned content hash of the permitted file."
  def content_hash, do: @content_hash

  @doc "The pinned file size in bytes."
  def file_bytes, do: @file_bytes

  @doc "The one signed envelope hash the executor acts under."
  def signed_envelope_hash, do: @signed_envelope_hash

  @doc "The only push origin (repo URL) the executor may use."
  def repo_url, do: @repo_url

  @doc """
  Work-repo surface fence (Opus 5.5 seat finding 5,
  Leg AO): the executor's clone must carry no
  object-substitution surface at all — no replace
  refs, no grafts, no shallow boundary, no alternate
  object store. HostGit neutralizes replace refs on
  every call (`core.useReplaceRefs=false` +
  `GIT_NO_REPLACE_OBJECTS`), but a clone carrying
  these surfaces is refused outright rather than
  merely neutralized: their presence means the clone
  is not the clean clone the marker vouches for.
  `surfaces` is `%{replace_refs: [name], grafts:
  bool, shallow: bool, alternates: bool}` as gathered
  by the caller from the clone's `.git`.
  """
  @spec validate_work_repo_surfaces(term()) :: :ok | {:error, atom()}
  def validate_work_repo_surfaces(%{
        replace_refs: replace_refs,
        grafts: grafts,
        shallow: shallow,
        alternates: alternates
      }) do
    cond do
      not is_list(replace_refs) -> {:error, :executor_repo_fence_malformed}
      replace_refs != [] -> {:error, :executor_replace_refs_present}
      grafts == true -> {:error, :executor_grafts_present}
      shallow == true -> {:error, :executor_shallow_present}
      alternates == true -> {:error, :executor_alternates_present}
      true -> :ok
    end
  end

  def validate_work_repo_surfaces(_surfaces),
    do: {:error, :executor_repo_fence_malformed}

  @doc """
  Push-URL check over the FULL `git remote get-url
  --push --all origin` output (Opus 5.5 seat Low,
  Leg AO): exactly one line, and it must be the
  pinned repo URL. The first-line-only form this
  replaces would pass a global-config pushurl pair
  whose second destination silently receives the
  same push argv.
  """
  @spec validate_push_url_output(term()) :: :ok | {:error, atom()}
  def validate_push_url_output(output) when is_binary(output) do
    case String.split(output, "\n", trim: true) do
      [@repo_url] -> :ok
      _other -> {:error, :executor_push_url_mismatch}
    end
  end

  def validate_push_url_output(_output),
    do: {:error, :executor_push_url_mismatch}

  @doc """
  Claim-state classification over a *verified* entry
  list (see `Cybernetic.Audit.Log.verify_with_checkpoint_entries/2`):
  `:consumed` / `:orphaned` (terminal, never re-arms),
  `:claimed` (a claim is outstanding), or `:unclaimed`.
  """
  @spec scan(term(), String.t()) :: atom()
  def scan(entries, envelope_hash) when is_list(entries) do
    types =
      for %{"type" => type, "payload" => %{"envelope_hash" => ^envelope_hash}} <- entries,
          type in @claim_types,
          do: type

    cond do
      "merge_exception_consumed" in types -> :consumed
      "merge_exception_claim_orphaned" in types -> :orphaned
      "merge_exception_claimed" in types -> :claimed
      true -> :unclaimed
    end
  end

  def scan(_entries, _envelope_hash), do: :uncertain

  @doc "The outstanding claim record for this envelope, if any."
  @spec claim_record(term(), String.t()) :: map() | nil
  def claim_record(entries, envelope_hash) when is_list(entries) do
    Enum.find(entries, fn
      %{"type" => "merge_exception_claimed", "payload" => %{"envelope_hash" => ^envelope_hash}} ->
        true

      _other ->
        false
    end)
  end

  def claim_record(_entries, _envelope_hash), do: nil

  @doc """
  Binding for the hardened claim scan: the entries
  came from the verification pass itself, and a
  second verification of the same chain must agree
  on entry count, head sequence, and head hash, with
  the entries' own last hash equal to that head hash.
  There is no separate middle read to substitute
  into: the scanned entries are the verified ones.
  """
  @spec verified_binding(term(), term(), term()) :: :ok | :uncertain
  def verified_binding(entries, %{entries: count, head_seq: head, head_hash: hash}, %{
        entries: count2,
        head_seq: head2,
        head_hash: hash2
      })
      when is_list(entries) do
    last_hash =
      case List.last(entries) do
        %{"hash" => value} -> value
        _other -> nil
      end

    cond do
      count != count2 or head != head2 or hash != hash2 -> :uncertain
      length(entries) != count -> :uncertain
      count > 0 and last_hash != hash -> :uncertain
      not contiguous?(entries, head) -> :uncertain
      true -> :ok
    end
  end

  def verified_binding(_entries, _info, _info2), do: :uncertain

  @doc """
  Build the exact wire record for the daemon's
  `merge_exception_record` action from a claim
  payload (or any map carrying the pinned fields):
  exactly the validated key set for the kind —
  `claimed_at` and any other payload field are
  dropped here, at the producer, so the producer
  and the validator can never drift (Leg AK seat
  round-1 finding 1).
  """
  @spec wire_record(map(), String.t(), map()) :: map()
  def wire_record(claim, kind, extra \\ %{}) do
    claim
    |> Map.take(~w(envelope_hash parent_sha file_content_sha256 path))
    |> Map.merge(extra)
    |> Map.put("kind", kind)
  end

  @doc """
  Wire-record validation for the daemon's
  `merge_exception_record` socket action. A record
  is exactly the pinned field set for its `kind`:
  envelope hash (the instruction_ref), pinned parent
  SHA, the pinned path and content hash, and — for
  `consumed` only — the merge commit SHA, which must
  differ from the parent. Anything else refuses.
  """
  @spec validate_record(term()) :: :ok | {:error, atom()}
  def validate_record(%{"kind" => kind} = record) when kind in @record_kinds do
    base = ~w(kind envelope_hash parent_sha file_content_sha256 path)
    keys = record |> Map.keys() |> Enum.sort()

    cond do
      kind == "consumed" and keys != Enum.sort(base ++ ["candidate_sha", "merge_commit_sha"]) ->
        {:error, :merge_exception_record_shape}

      kind != "consumed" and keys != Enum.sort(base) ->
        {:error, :merge_exception_record_shape}

      record["envelope_hash"] != @signed_envelope_hash ->
        {:error, :merge_exception_record_envelope}

      not Regex.match?(@sha_re, record["parent_sha"] || "") ->
        {:error, :merge_exception_record_parent}

      record["file_content_sha256"] != @content_hash ->
        {:error, :merge_exception_record_content_hash}

      record["path"] != @path ->
        {:error, :merge_exception_record_path}

      kind == "consumed" and
          not (Regex.match?(@sha_re, record["candidate_sha"] || "") and
                 Regex.match?(@sha_re, record["merge_commit_sha"] || "") and
                 record["candidate_sha"] == record["merge_commit_sha"] and
                 record["merge_commit_sha"] != record["parent_sha"]) ->
        {:error, :merge_exception_record_commit}

      true ->
        :ok
    end
  end

  def validate_record(_record), do: {:error, :merge_exception_record_shape}

  @doc """
  Extract the pinned file bytes from the convergence
  prep ISSUE-DRAFT markdown: the single fenced python
  block under the Fix section, with a trailing
  newline. The bytes are never trusted on extraction
  alone — callers hash them and refuse unless they
  match the pinned content hash and size.
  """
  @spec file_bytes_from_issue_draft(term()) :: {:ok, binary()} | {:error, atom()}
  def file_bytes_from_issue_draft(text) when is_binary(text) do
    case Regex.run(~r/```python\n(.*?)\n```/s, text) do
      [_whole, block] -> {:ok, block <> "\n"}
      _other -> {:error, :draft_block_missing}
    end
  end

  def file_bytes_from_issue_draft(_text), do: {:error, :draft_block_missing}

  @doc "Validate extracted bytes against the pinned size and content hash."
  @spec validate_file_bytes(term()) :: :ok | {:error, atom()}
  def validate_file_bytes(bytes) when is_binary(bytes) do
    cond do
      byte_size(bytes) != @file_bytes -> {:error, :candidate_size}
      sha256(bytes) != @content_hash -> {:error, :candidate_content_hash}
      true -> :ok
    end
  end

  def validate_file_bytes(_bytes), do: {:error, :candidate_bytes}

  @doc """
  Ancestry check for finalizing `consumed` (Leg AJ
  executor-leg requirement): the merge proven on
  main must be a commit whose sole parent is the
  claim's pinned parent — the candidate the lease
  pushed, not any later commit that merely carries
  the file.
  """
  @spec merge_proven?(term(), term(), term()) :: boolean()
  def merge_proven?(main_head_sha, main_parent_sha, claim_parent_sha)
      when is_binary(main_head_sha) and is_binary(main_parent_sha) and
             is_binary(claim_parent_sha) do
    main_parent_sha == claim_parent_sha and main_head_sha != claim_parent_sha
  end

  def merge_proven?(_head, _parent, _claim_parent), do: false

  @doc """
  The audit payload for the atomic claim record
  (type `merge_exception_claimed`), pinning the
  claim-time main parent and the content hash.
  Appended by the executor under the fleet
  single-flight lock before any covered operation.
  """
  @spec claim_payload(String.t(), String.t(), integer()) ::
          {:ok, map()} | {:error, atom()}
  def claim_payload(envelope_hash, parent_sha, now)
      when is_binary(envelope_hash) and is_binary(parent_sha) and is_integer(now) do
    cond do
      not Regex.match?(~r/\Asha256:[0-9a-f]{64}\z/, envelope_hash) ->
        {:error, :malformed_envelope_hash}

      not Regex.match?(@sha_re, parent_sha) ->
        {:error, :malformed_parent_sha}

      true ->
        case DateTime.from_unix(now) do
          {:ok, claimed_at} ->
            {:ok,
             %{
               "envelope_hash" => envelope_hash,
               "parent_sha" => parent_sha,
               "file_content_sha256" => @content_hash,
               "path" => @path,
               "claimed_at" => DateTime.to_iso8601(claimed_at)
             }}

          {:error, _reason} ->
            {:error, :malformed_claimed_at}
        end
    end
  end

  def claim_payload(_envelope_hash, _parent_sha, _now),
    do: {:error, :malformed_claim}

  @doc """
  Execution-boundary validation of the actual
  candidate tree diff against the pinned parent:
  `added` is a list of
  `%{"path" => _, "mode" => _, "type" => _, "bytes" => _}`
  entries; `modified` and `deleted` are path lists.
  `:ok` only for exactly the one permitted addition
  with the pinned bytes — a caller-supplied hash claim
  is never trusted; the bytes are hashed here.
  """
  @spec validate_candidate_diff(term(), term(), term(), term()) ::
          :ok | {:error, atom()}
  def validate_candidate_diff(added, modified, deleted, _parent_sha \\ nil)

  def validate_candidate_diff([entry], [], [], _parent_sha) when is_map(entry) do
    bytes = entry["bytes"]

    cond do
      entry["path"] != @path -> {:error, :candidate_path}
      entry["mode"] != "100644" -> {:error, :candidate_mode}
      entry["type"] != "blob" -> {:error, :candidate_type}
      not is_binary(bytes) -> {:error, :candidate_bytes}
      byte_size(bytes) != @file_bytes -> {:error, :candidate_size}
      sha256(bytes) != @content_hash -> {:error, :candidate_content_hash}
      true -> :ok
    end
  end

  def validate_candidate_diff(added, modified, deleted, _parent_sha) do
    cond do
      not is_list(added) or not is_list(modified) or not is_list(deleted) ->
        {:error, :candidate_diff_malformed}

      modified != [] or deleted != [] ->
        {:error, :candidate_extra_changes}

      true ->
        {:error, :candidate_not_single_addition}
    end
  end

  @doc """
  The one authorized push argv (after `git`):
  the candidate commit to `refs/heads/main`, lease
  pinned to the claim-time parent SHA. A lease
  failure is final — callers must not retry and
  must not construct any other push form.
  """
  @spec push_command(String.t(), String.t()) :: {:ok, [String.t()]} | {:error, atom()}
  def push_command(candidate_sha, parent_sha)
      when is_binary(candidate_sha) and is_binary(parent_sha) do
    cond do
      not Regex.match?(@sha_re, candidate_sha) ->
        {:error, :malformed_candidate_sha}

      not Regex.match?(@sha_re, parent_sha) ->
        {:error, :malformed_parent_sha}

      candidate_sha == parent_sha ->
        {:error, :candidate_is_parent}

      true ->
        {:ok,
         [
           "push",
           "origin",
           "#{candidate_sha}:refs/heads/main",
           "--force-with-lease=refs/heads/main:#{parent_sha}"
         ]}
    end
  end

  def push_command(_candidate_sha, _parent_sha), do: {:error, :malformed_push}

  @doc """
  Binding check between a raw audit read and two
  checkpoint verifications of the same chain (the
  policy claim-state read in the fleet-control CLI).
  `entries_in_dir` is a lossy read — a whole file
  can come back empty on a read error and unparseable
  lines are skipped — so a max-seq comparison alone
  cannot prove the read is the verified chain. The
  read is bound only when: both verifications agree
  on entry count and head hash, the read's length
  equals the verified entry count, and the read's
  sequence numbers are exactly the contiguous
  `1..head_seq`. Anything else is `:uncertain` —
  an unreadable or gapped chain refuses, per the
  amendment's claim protocol.
  """
  @spec audit_binding(term(), term(), term()) :: :ok | :uncertain
  def audit_binding(entries, %{entries: count, head_seq: head, head_hash: hash}, %{
        entries: count2,
        head_seq: head2,
        head_hash: hash2
      })
      when is_list(entries) do
    cond do
      count != count2 or head != head2 or hash != hash2 -> :uncertain
      length(entries) != count -> :uncertain
      not contiguous?(entries, head) -> :uncertain
      true -> :ok
    end
  end

  def audit_binding(_entries, _info, _info2), do: :uncertain

  defp contiguous?([], 0), do: true
  defp contiguous?([], _head), do: false

  defp contiguous?(entries, head) when is_integer(head) and head > 0 do
    Enum.map(entries, & &1["seq"]) == Enum.to_list(1..head)
  end

  defp contiguous?(_entries, _head), do: false

  @doc """
  Crash-recovery reconciliation. `entries` are the
  audit chain's decoded entries; `main` is the
  GitHub read-back: `:unreachable`, or
  `{:ok, %{"head_sha" => _, "file_content_sha256" => _}}`
  where the file hash is what main actually carries
  at the permitted path (nil when absent).

  Returns:
    * `:no_claim` — no claim record for this
      envelope; the exception is unclaimed;
    * `:consumed` — a consumed record exists, or a
      claim exists and main provably carries the
      pinned file (finalize consumed);
    * `:orphaned` — a claim exists, main is
      reachable, and the pinned file is not on main
      (finalize orphaned; never re-arms);
    * `:already_orphaned` — an orphaned record
      exists (terminal; never re-arms);
    * `:uncertain` — a claim exists but main cannot
      be read; refuse everything until it can.
  """
  @spec reconcile(term(), String.t(), term()) :: atom()
  def reconcile(entries, envelope_hash, main) when is_list(entries) do
    types =
      for %{"type" => type, "payload" => %{"envelope_hash" => ^envelope_hash}} <- entries,
          type in ~w(merge_exception_claimed merge_exception_consumed
                     merge_exception_claim_orphaned),
          do: type

    cond do
      "merge_exception_consumed" in types -> :consumed
      "merge_exception_claim_orphaned" in types -> :already_orphaned
      "merge_exception_claimed" not in types -> :no_claim
      main == :unreachable -> :uncertain
      match?({:ok, %{"file_content_sha256" => @content_hash}}, main) -> :consumed
      match?({:ok, %{}}, main) -> :orphaned
      true -> :uncertain
    end
  end

  def reconcile(_entries, _envelope_hash, _main), do: :uncertain

  defp sha256(bytes) do
    "sha256:" <> (:crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower))
  end
end
