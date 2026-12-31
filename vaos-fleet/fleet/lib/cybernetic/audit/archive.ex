defmodule Cybernetic.Audit.Archive do
  @moduledoc """
  90-day archive-and-anchor for the audit chain (2026-12-11).

  `archive/3` verifies the whole chain plus head checkpoint first,
  then copies every daily file older than the retention horizon
  (default 90 days: file date more than 90 days before today, so
  the 90th day itself stays live-only) into an archive directory
  outside the audit directory, and writes one manifest naming
  each file's SHA-256, byte size, and sequence range, the
  archived-through sequence and hash, and the verified head
  anchor at archive time (`vaos-fleet-audit-anchor:v1:...`, the
  same line `fleet-control anchor` prints for off-host keeping).

  Nothing is deleted, truncated, or rewritten — live or archived.
  A destination file that already exists with different bytes
  refuses the whole run before anything is copied; identical
  bytes make re-runs idempotent. This is deliberately not rolling
  deletion and not live pruning: the live chain keeps verifying
  exactly as before, and removing live files would need boot,
  status, and replay to verify from the archive, which this
  module does not pretend to do. The archive is the cold,
  anchored copy an operator can move off-host; disk reclamation
  stays an explicit future decision, never a side effect here.

  `verify_archive/1` re-checks a manifest against its files:
  hashes, sizes, sequence continuity from 1 through the
  archived-through sequence, and the final entry hash. It proves
  the archive matches its manifest; the manifest's head anchor
  kept off-host is what ties it to a verified live chain.
  """

  alias Cybernetic.Audit.Log

  @default_retention_days 90
  @manifest "archive-manifest.json"
  @file_pattern ~r/\Aaudit-(\d{4}-\d{2}-\d{2})\.jsonl\z/

  @spec archive(Path.t(), Path.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def archive(dir, archive_dir, opts \\ []) do
    today = Keyword.get(opts, :today, Date.utc_today())
    retention = Keyword.get(opts, :retention_days, @default_retention_days)
    dir = Path.expand(dir)
    archive_dir = Path.expand(archive_dir)

    with :ok <- separate(dir, archive_dir),
         {:ok, info} <- verified(dir),
         {:ok, eligible} <- eligible(dir, today, retention) do
      if eligible == [] do
        {:ok,
         %{
           archived: [],
           entries: 0,
           head_seq: info.head_seq,
           anchor: anchor(info),
           retention_days: retention,
           manifest: nil
         }}
      else
        copy_and_manifest(dir, archive_dir, eligible, info, today, retention)
      end
    end
  end

  @spec verify_archive(Path.t()) :: {:ok, map()} | {:error, term()}
  def verify_archive(archive_dir) do
    path = Path.join(archive_dir, @manifest)

    with {:ok, raw} <- File.read(path),
         {:ok, %{"version" => 1, "files" => files} = manifest} when is_list(files) <-
           Jason.decode(raw),
         :ok <- verify_files(archive_dir, files, manifest) do
      {:ok,
       %{
         files: length(files),
         entries: manifest["archived_through_seq"],
         archived_through_seq: manifest["archived_through_seq"],
         anchor: manifest["head_anchor"]
       }}
    else
      {:error, reason} when is_atom(reason) -> {:error, reason}
      {:error, _} = error -> error
      _other -> {:error, :malformed_manifest}
    end
  end

  # ----------------------------------------------------------------

  defp separate(dir, archive_dir) do
    cond do
      dir == archive_dir -> {:error, :archive_inside_audit_dir}
      String.starts_with?(archive_dir, dir <> "/") -> {:error, :archive_inside_audit_dir}
      String.starts_with?(dir, archive_dir <> "/") -> {:error, :audit_dir_inside_archive}
      true -> :ok
    end
  end

  defp verified(dir) do
    case Log.verify_with_checkpoint(dir) do
      {:ok, %{entries: 0}} -> {:error, :nothing_to_archive}
      {:ok, info} -> {:ok, info}
      {:error, detail} -> {:error, {:chain_unverified, detail[:reason]}}
    end
  end

  defp eligible(dir, today, retention) do
    case File.ls(dir) do
      {:ok, names} ->
        files =
          names
          |> Enum.flat_map(fn name ->
            case Regex.run(@file_pattern, name) do
              [_, date] ->
                case Date.from_iso8601(date) do
                  {:ok, date} -> [{name, date}]
                  _ -> []
                end

              _ ->
                []
            end
          end)
          |> Enum.filter(fn {_name, date} -> Date.diff(today, date) > retention end)
          |> Enum.sort()

        {:ok, Enum.map(files, &elem(&1, 0))}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp copy_and_manifest(dir, archive_dir, names, info, today, retention) do
    with {:ok, described} <- describe(dir, names),
         :ok <- no_conflicts(archive_dir, described),
         :ok <- File.mkdir_p(archive_dir),
         :ok <- copy_all(dir, archive_dir, described) do
      last = List.last(described)

      manifest = %{
        "version" => 1,
        "created" => Date.to_iso8601(today),
        "retention_days" => retention,
        "head_anchor" => anchor(info),
        "head_seq" => info.head_seq,
        "archived_through_seq" => last["last_seq"],
        "archived_through_hash" => last["last_hash"],
        "files" => described
      }

      with :ok <-
             write_atomic(
               Path.join(archive_dir, @manifest),
               Jason.encode!(manifest, pretty: true) <> "\n"
             ),
           {:ok, _checked} <- verify_archive(archive_dir) do
        {:ok,
         %{
           archived: names,
           entries: last["last_seq"],
           archived_through_seq: last["last_seq"],
           head_seq: info.head_seq,
           anchor: anchor(info),
           retention_days: retention,
           manifest: Path.join(archive_dir, @manifest)
         }}
      end
    end
  end

  defp anchor(info), do: "vaos-fleet-audit-anchor:v1:#{info.head_seq}:#{info.head_hash}"

  defp describe(dir, names) do
    Enum.reduce_while(names, {:ok, []}, fn name, {:ok, acc} ->
      case File.read(Path.join(dir, name)) do
        {:ok, bytes} ->
          entries =
            bytes
            |> String.split("\n", trim: true)
            |> Enum.map(&Jason.decode!/1)

          if entries == [] do
            {:halt, {:error, {:empty_audit_file, name}}}
          else
            {:cont,
             {:ok,
              acc ++
                [
                  %{
                    "name" => name,
                    "sha256" => sha256(bytes),
                    "bytes" => byte_size(bytes),
                    "entries" => length(entries),
                    "first_seq" => hd(entries)["seq"],
                    "last_seq" => List.last(entries)["seq"],
                    "last_hash" => List.last(entries)["hash"]
                  }
                ]}}
          end

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end)
  end

  defp no_conflicts(archive_dir, described) do
    Enum.reduce_while(described, :ok, fn file, :ok ->
      path = Path.join(archive_dir, file["name"])

      case File.read(path) do
        {:error, :enoent} ->
          {:cont, :ok}

        {:ok, bytes} ->
          if sha256(bytes) == file["sha256"],
            do: {:cont, :ok},
            else: {:halt, {:error, {:archive_conflict, file["name"]}}}

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end)
  end

  defp copy_all(dir, archive_dir, described) do
    Enum.reduce_while(described, :ok, fn file, :ok ->
      dest = Path.join(archive_dir, file["name"])

      if File.exists?(dest) do
        {:cont, :ok}
      else
        case File.read(Path.join(dir, file["name"])) do
          {:ok, bytes} ->
            if sha256(bytes) == file["sha256"] do
              case write_atomic(dest, bytes) do
                :ok -> {:cont, :ok}
                error -> {:halt, error}
              end
            else
              {:halt, {:error, {:source_changed, file["name"]}}}
            end

          {:error, reason} ->
            {:halt, {:error, reason}}
        end
      end
    end)
  end

  defp verify_files(archive_dir, files, manifest) do
    result =
      Enum.reduce_while(files, {:ok, 1, nil}, fn file, {:ok, expected, _hash} ->
        with {:ok, bytes} <- File.read(Path.join(archive_dir, file["name"] || "")),
             true <- sha256(bytes) == file["sha256"] and byte_size(bytes) == file["bytes"],
             entries = bytes |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1),
             true <-
               Enum.map(entries, & &1["seq"]) ==
                 Enum.to_list(expected..(expected + length(entries) - 1)),
             true <-
               hd(entries)["seq"] == file["first_seq"] and
                 List.last(entries)["seq"] == file["last_seq"] do
          {:cont, {:ok, expected + length(entries), List.last(entries)["hash"]}}
        else
          _ -> {:halt, {:error, {:archive_mismatch, file["name"]}}}
        end
      end)

    case result do
      {:ok, next, hash} ->
        if next - 1 == manifest["archived_through_seq"] and
             hash == manifest["archived_through_hash"],
           do: :ok,
           else: {:error, :archive_manifest_mismatch}

      {:error, _} = error ->
        error

      _ ->
        {:error, :archive_manifest_mismatch}
    end
  rescue
    _ -> {:error, :malformed_archive}
  end

  defp write_atomic(path, bytes) do
    tmp = path <> ".tmp-#{:erlang.unique_integer([:positive])}"

    with :ok <- File.write(tmp, bytes),
         :ok <- File.rename(tmp, path) do
      :ok
    else
      error ->
        File.rm(tmp)
        error
    end
  end

  defp sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
