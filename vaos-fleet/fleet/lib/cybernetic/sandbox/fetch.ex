defmodule Cybernetic.Sandbox.Fetch do
  @moduledoc """
  Pure §6 *helpers* for the fetch phase. This module implements no fetch,
  enforces no network isolation, runs no proxy, and keeps no cache. It has
  no caller in the kit yet; wiring it into a fetch executor (sandboxed, per
  the architecture spec) is separate, unbuilt work. Nothing here satisfies
  §6 by itself.

  Threat model reminders, stated plainly:

    * Hashes inside repo-authored files (requirements `--hash=` values, a
      lockfile's own contents) are **attacker-chosen**. Checking their shape
      or matching a digest proves repeatability/integrity against whoever
      pinned the expected value — never that the pinned code is safe.
      Hostile packages are contained by the sandbox box, not by hashes.
    * `mix deps.get` evaluates `mix.exs`, dependency `mix.exs` files, and
      `mix.lock` itself (`Code.eval_quoted` in `Mix.Dep.Lock.read/1`).
      Fetch must therefore parse lockfiles as data, never evaluate them,
      and never run a resolver outside a sandbox adapter. That executor
      does not exist yet; these helpers are its input validators.
    * A cache key derived from inputs is **input-addressed**, not content
      integrity. Poisoned-cache refusal requires per-artifact content
      verification on read, which is not implemented here.

  All validators fail closed: malformed, partial, or unexpected input is
  refused with an `{:error, _}` tuple rather than raised on or accepted.
  """

  @max_lockfile_bytes 4_194_304
  @max_requirements_bytes 1_048_576
  @max_redirects 5
  @arches ["x86_64", "aarch64"]

  # ---------------------------------------------------------------------------
  # Declarative contract constants (data only; they enforce nothing)
  # ---------------------------------------------------------------------------

  @doc """
  Declarative contract data: fetch egress is restricted, test egress is
  none. Returning this map enforces nothing — enforcement belongs to the
  sandbox adapter / proxy that does not exist yet.
  """
  def network_contract, do: %{fetch: :restricted, test: :none}

  @doc "Declarative contract data only; see `network_contract/0`."
  def test_phase_network, do: :none

  @doc """
  Declarative fetch bounds a future executor must enforce: response size
  cap, redirect cap, and connect/read/total timeouts in milliseconds.
  """
  def fetch_limits do
    %{
      max_response_bytes: 268_435_456,
      max_redirects: @max_redirects,
      connect_timeout_ms: 10_000,
      read_timeout_ms: 30_000,
      total_timeout_ms: 120_000
    }
  end

  # ---------------------------------------------------------------------------
  # Lockfile verification (bounded, returns the verified bytes)
  # ---------------------------------------------------------------------------

  @doc """
  Verify a lockfile's SHA-256 against a caller-pinned `expected_digest`
  (64 lowercase hex; anything else is `{:error, :invalid_digest}`).

  Returns `{:ok, digest, bytes}` — the consumer must use the returned
  bytes, never re-read the path (check-then-use race). The file must be a
  regular file per `File.lstat/1` (symlinks, FIFOs, devices, directories
  refused), at most `max_bytes` (default #{@max_lockfile_bytes}), and is
  read in bounded chunks. All read failures collapse to
  `{:error, :unreadable}` so the result is not a host-path existence oracle.

  Precondition: `path` must live in an immutable, control-plane-owned
  tree (a copied checkout no hostile process can mutate), with no
  symlinked ancestor directory between the control-plane root and
  `path` — git stores symlinks, so an immutable checkout can still
  contain `sub -> /some/host/dir`, and `lstat` checks only the last
  component. Elixir's File
  API has no `O_NOFOLLOW`/`O_NONBLOCK`, so on a mutable hostile tree an
  attacker can swap the file (or an ancestor directory) for a FIFO
  between lstat and open and block the open indefinitely — the byte
  bound does not bound that blocking, and the post-read identity check
  runs too late to help. Do not call this on a live hostile checkout.

  A match proves only that the bytes equal whatever the pinner approved.
  Who pins `expected_digest` is an operator decision outside this module.
  """
  def verify_lockfile(path, expected_digest, opts \\ [])

  def verify_lockfile(path, expected_digest, opts)
      when is_binary(path) and is_binary(expected_digest) and is_list(opts) do
    max = Keyword.get(opts, :max_bytes, @max_lockfile_bytes)

    cond do
      not Regex.match?(~r/\A[0-9a-f]{64}\z/, expected_digest) ->
        {:error, :invalid_digest}

      not (is_integer(max) and max > 0) ->
        {:error, :invalid_option}

      true ->
        with {:ok, stat} <- lstat_regular(path, max),
             {:ok, bytes} <- bounded_read(path, max),
             :ok <- same_file?(path, stat) do
          actual = sha256_hex(bytes)

          if :crypto.hash_equals(actual, expected_digest) do
            {:ok, actual, bytes}
          else
            {:error, :hash_mismatch}
          end
        end
    end
  end

  def verify_lockfile(_path, _expected_digest, _opts), do: {:error, :invalid_digest}

  defp lstat_regular(path, max) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular, size: size} = stat} when size <= max ->
        {:ok, stat}

      _ ->
        {:error, :unreadable}
    end
  end

  defp bounded_read(path, max) do
    case File.open(path, [:read, :binary, :raw]) do
      {:ok, io} ->
        try do
          read_chunks(io, max, [])
        after
          File.close(io)
        end

      _ ->
        {:error, :unreadable}
    end
  end

  defp read_chunks(io, remaining, acc) do
    case IO.binread(io, min(remaining + 1, 65_536)) do
      :eof ->
        {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary()}

      {:error, _} ->
        {:error, :unreadable}

      chunk when is_binary(chunk) ->
        if byte_size(chunk) > remaining do
          {:error, :unreadable}
        else
          read_chunks(io, remaining - byte_size(chunk), [chunk | acc])
        end
    end
  end

  defp same_file?(path, before) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular} = after_stat} ->
        if after_stat.inode == before.inode and
             after_stat.major_device == before.major_device and
             after_stat.size == before.size and after_stat.mtime == before.mtime do
          :ok
        else
          {:error, :unreadable}
        end

      _ ->
        {:error, :unreadable}
    end
  end

  # ---------------------------------------------------------------------------
  # pip requirements shape (strict, byte-allowlisted; shape ≠ safety)
  # ---------------------------------------------------------------------------

  @doc """
  Validate the *shape* of a pip requirements file under `--require-hashes`
  discipline. The hashes are attacker-chosen; a pass means only that every
  package line is exactly pinned with well-formed sha256 hash tokens and
  that pip cannot see lines this validator did not see. It does not make
  the pinned packages safe, and a future executor must still fetch
  wheels only (`--only-binary=:all:` semantics) inside the sandbox.

  Byte allowlist first (printable ASCII, tab, LF; CR only as part of
  CRLF) — this rejects the Unicode line separators pip's `splitlines()`
  honours (U+2028/U+2029/U+0085/VT/FF/FS/GS/RS), NUL, and non-ASCII.
  `coding[:=]` declarations and `${...}` environment expansion are
  rejected anywhere. Comments are whole-line only; inline comments and
  comment lines ending in a backslash are refused (pip does not treat a
  comment backslash as a continuation). Every option line (`-...`) is
  refused, including `-e`, `-r`, `-c`, `--index-url`. Each remaining
  logical line must be exactly:

      name[extras]==version --hash=sha256:<64 lowercase hex> [--hash=...]

  with nothing after the hash tokens. Duplicate package names (PEP 503
  normalized) and zero-package files are refused.
  """
  def pip_requirements_shape(content) when is_binary(content) do
    cond do
      byte_size(content) > @max_requirements_bytes ->
        {:error, :requirements_too_large}

      not byte_allowlisted?(content) ->
        {:error, :invalid_bytes}

      Regex.match?(~r/coding[:=]/i, content) ->
        {:error, :coding_declaration_refused}

      String.contains?(content, "${") ->
        {:error, :env_expansion_refused}

      true ->
        content
        |> String.replace("\r\n", "\n")
        |> String.split("\n")
        |> logical_lines()
        |> validate_requirement_lines()
    end
  end

  def pip_requirements_shape(_content), do: {:error, :invalid_bytes}

  defp byte_allowlisted?(<<>>), do: true
  defp byte_allowlisted?(<<"\r\n", rest::binary>>), do: byte_allowlisted?(rest)

  defp byte_allowlisted?(<<c, rest::binary>>) when c in [?\t, ?\n] or (c >= 0x20 and c <= 0x7E),
    do: byte_allowlisted?(rest)

  defp byte_allowlisted?(_), do: false

  # Join backslash continuations on non-comment lines only. A comment line
  # ending in a backslash is an error (pip would not join it, so joining
  # would hide the next line from this validator). Fragments accumulate as
  # iodata and join once; logical lines are length-bounded so a small
  # hostile file cannot force quadratic copying in the control plane.
  @max_logical_line_bytes 65_536

  defp logical_lines(lines), do: logical_lines(lines, [], [], 0)

  defp logical_lines([], [], acc, _len), do: {:ok, Enum.reverse(acc)}

  defp logical_lines([], fragments, acc, _len) do
    {:ok, Enum.reverse([join_fragments(fragments) | acc])}
  end

  defp logical_lines([line | rest], fragments, acc, len) do
    trimmed = String.trim(line)
    new_len = len + byte_size(line)

    cond do
      new_len > @max_logical_line_bytes ->
        {:error, :logical_line_too_long}

      fragments == [] and String.starts_with?(trimmed, "#") and
          String.ends_with?(trimmed, "\\") ->
        {:error, :comment_continuation_refused}

      String.ends_with?(line, "\\") and rest != [] ->
        fragment = binary_part(line, 0, byte_size(line) - 1)
        logical_lines(rest, [fragment | fragments], acc, new_len)

      true ->
        logical_lines(rest, [], [join_fragments([line | fragments]) | acc], 0)
    end
  end

  defp join_fragments(fragments),
    do: fragments |> Enum.reverse() |> IO.iodata_to_binary()

  @requirement_re ~r/\A([A-Za-z0-9]|[A-Za-z0-9][A-Za-z0-9._-]*[A-Za-z0-9])(\[[A-Za-z0-9._-]+(,[A-Za-z0-9._-]+)*\])?==([A-Za-z0-9][A-Za-z0-9.!+_-]*)\z/
  @hash_token_re ~r/\A--hash=sha256:[0-9a-f]{64}\z/

  defp validate_requirement_lines({:error, _} = err), do: err

  defp validate_requirement_lines({:ok, lines}) do
    result =
      Enum.reduce_while(lines, {:ok, MapSet.new()}, fn line, {:ok, names} ->
        trimmed = String.trim(line)

        cond do
          trimmed == "" ->
            {:cont, {:ok, names}}

          String.starts_with?(trimmed, "#") ->
            {:cont, {:ok, names}}

          String.contains?(trimmed, "#") ->
            {:halt, {:error, {:invalid_line, line}}}

          String.contains?(line, "\t") ->
            {:halt, {:error, {:invalid_line, line}}}

          String.starts_with?(trimmed, "-") ->
            {:halt, {:error, {:option_line_refused, line}}}

          true ->
            case validate_requirement_line(trimmed) do
              {:ok, name} ->
                normalized = name |> String.downcase() |> String.replace(~r/[-_.]+/, "-")

                if MapSet.member?(names, normalized) do
                  {:halt, {:error, {:duplicate_package, normalized}}}
                else
                  {:cont, {:ok, MapSet.put(names, normalized)}}
                end

              :error ->
                {:halt, {:error, {:invalid_line, line}}}
            end
        end
      end)

    case result do
      {:ok, names} ->
        if MapSet.size(names) == 0,
          do: {:error, :empty_requirements},
          else: {:ok, MapSet.size(names)}
      {:error, _} = err -> err
    end
  end

  defp validate_requirement_line(line) do
    case String.split(line) do
      [requirement | hashes] when hashes != [] ->
        with [_, name | _] <- Regex.run(@requirement_re, requirement),
             true <- Enum.all?(hashes, &Regex.match?(@hash_token_re, &1)) do
          {:ok, name}
        else
          _ -> :error
        end

      _ ->
        :error
    end
  end

  # ---------------------------------------------------------------------------
  # Cache config / key / path
  # ---------------------------------------------------------------------------

  @doc """
  Refuse every cache configuration except per-task, unshared, read-only:
  exactly `%{shared: false, writable: false, per_tenant: false}` with
  strict booleans and no extra keys.

  Per-tenant read-only caches are refused until the §6/§8 cache-lifetime
  conflict (shared read-only cache vs destroy-after-task) is ruled on;
  the conservative default is refusal. Note this checks a caller-asserted
  map, not actual mount options — the executor must enforce the mount.
  """
  def refuse_shared_cache(%{shared: false, writable: false, per_tenant: false} = config)
      when map_size(config) == 3 do
    {:ok, :per_task_read_only}
  end

  def refuse_shared_cache(_config), do: {:error, :unsafe_cache_config}

  @doc """
  Input-derived cache key: SHA-256 of the canonical
  `lock=<d>\\nimage=<d>\\narch=<a>\\n` string. This is **not** content
  integrity — it names where artifacts for these inputs would live;
  verifying what is actually there is the (unbuilt) store's job.

  Format allowlists: `lock_digest` 64 lowercase hex, `image_digest`
  `sha256:` + 64 lowercase hex, `arch` one of #{inspect(@arches)}.
  """
  def cache_key(lock_digest, image_digest, arch)
      when is_binary(lock_digest) and is_binary(image_digest) and is_binary(arch) do
    if Regex.match?(~r/\A[0-9a-f]{64}\z/, lock_digest) and
         Regex.match?(~r/\Asha256:[0-9a-f]{64}\z/, image_digest) and
         arch in @arches do
      {:ok, sha256_hex("lock=#{lock_digest}\nimage=#{image_digest}\narch=#{arch}\n")}
    else
      {:error, :invalid_field}
    end
  end

  def cache_key(_lock, _image, _arch), do: {:error, :invalid_field}

  @doc """
  Cache directory for `key` under `root`: `root/<first 2 hex>/<remaining
  62 chars>`. `root` must be an absolute, already-expanded path with no
  NUL bytes (relative/empty/`..` roots refused — an empty root would
  otherwise yield a cwd-relative path). `key` must be 64 lowercase hex.
  A symlinked root component is not detected here; the executor must
  create/verify the root it owns.
  """
  def cache_path(root, key) when is_binary(root) and is_binary(key) do
    cond do
      not Regex.match?(~r/\A[0-9a-f]{64}\z/, key) ->
        {:error, :invalid_cache_key}

      String.contains?(root, <<0>>) or Path.type(root) != :absolute or
          Path.expand(root) != root ->
        {:error, :invalid_cache_root}

      true ->
        {prefix, rest} = String.split_at(key, 2)
        {:ok, Path.join([root, prefix, rest])}
    end
  end

  def cache_path(root, _key) when not is_binary(root), do: {:error, :invalid_cache_root}
  def cache_path(_root, _key), do: {:error, :invalid_cache_key}

  # ---------------------------------------------------------------------------
  # Egress / SSRF validators for a future fetch executor (pure; no I/O)
  # ---------------------------------------------------------------------------

  @doc """
  Validate a fetch URL against an exact-hostname registry allowlist.
  Requires: https, host exactly in `allowlist` (lowercase ASCII DNS name,
  no trailing dot, no IP literal), no userinfo, no fragment, port absent
  or 443, no backslash/control/space bytes, no `..` path segments.
  Anything else is refused. This validates the URL text only — DNS
  answers must additionally pass `pin_resolution/2`, and the executor
  must connect to the pinned address (TLS SNI + hostname verification
  against the original host) so a re-resolution cannot rebind.
  """
  def validate_registry_url(url, allowlist)
      when is_binary(url) and is_list(allowlist) do
    with true <- url_bytes?(url),
         "https://" <> rest <- url,
         {authority, _tail} <- split_authority(rest),
         {:ok, host} <- authority_host(authority),
         true <- valid_dns_name?(host),
         true <- host in allowlist,
         %URI{scheme: "https", host: ^host, userinfo: nil, fragment: nil} = uri <-
           URI.parse(url),
         true <- valid_url_path?(uri.path),
         true <- valid_url_path?(uri.query) do
      {:ok, uri}
    else
      _ -> {:error, :url_refused}
    end
  end

  def validate_registry_url(_url, _allowlist), do: {:error, :url_refused}

  # URL bytes: printable ASCII excluding space; no controls, no tab/CR/LF,
  # no backslash, no fragment marker. (The requirements byte allowlist
  # permits CRLF and must never be reused for URLs.)
  defp url_bytes?(<<>>), do: true

  defp url_bytes?(<<c, rest::binary>>) when c > 0x20 and c <= 0x7E and c not in [?\\, ?#],
    do: url_bytes?(rest)

  defp url_bytes?(_), do: false

  defp split_authority(rest) do
    case :binary.split(rest, ["/", "?"]) do
      [authority] -> {authority, ""}
      [authority, tail] -> {authority, tail}
    end
  end

  # Authority must be exactly `host` or `host:443`, host lowercase DNS.
  # Anything else (userinfo, malformed/oversized/non-numeric port, empty
  # port, IPv6 literal) is refused before URI normalization can hide it.
  defp authority_host(authority) do
    host =
      case String.split(authority, ":") do
        [host] -> host
        [host, "443"] -> host
        _ -> nil
      end

    if is_binary(host) and host != "" and host == String.downcase(host) do
      {:ok, host}
    else
      :error
    end
  end

  defp valid_dns_name?(host) do
    not String.ends_with?(host, ".") and
      Regex.match?(~r/\A[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+\z/, host) and
      match?({:error, _}, :inet.parse_address(String.to_charlist(host)))
  end

  defp valid_url_path?(nil), do: true

  # Every `%` must be a well-formed escape before decoding (URI.decode/1
  # raises ArgumentError on malformed escapes), and decoding is repeated
  # to a fixed point (bounded) so double-encoded traversal (%252e%252e)
  # is refused too, not just single-encoded.
  defp valid_url_path?(path), do: valid_url_path?(path, 4)

  defp valid_url_path?(_path, 0), do: false

  defp valid_url_path?(path, depth) do
    if Regex.match?(~r/%(?![0-9A-Fa-f]{2})/, path) do
      false
    else
      decoded = URI.decode(path)

      cond do
        String.contains?(decoded, ["\\", <<0>>]) ->
          false

        decoded |> String.split("/") |> Enum.any?(&(&1 == "..")) ->
          false

        decoded == path ->
          true

        true ->
          valid_url_path?(decoded, depth - 1)
      end
    end
  end

  @doc """
  Validate one redirect hop: at most #{@max_redirects} hops, the resolved
  target must itself pass `validate_registry_url/2` (so https→http
  downgrade and off-allowlist hops are refused). Relative locations are
  resolved against the current URL first.
  """
  def validate_redirect(current_url, location, allowlist, hops_so_far)
      when is_binary(current_url) and is_binary(location) and is_integer(hops_so_far) and
             hops_so_far >= 0 do
    cond do
      hops_so_far >= @max_redirects ->
        {:error, :too_many_redirects}

      not url_bytes?(location) ->
        {:error, :url_refused}

      true ->
        with {:ok, current} <- validate_registry_url(current_url, allowlist) do
          current
          |> URI.merge(location)
          |> URI.to_string()
          |> validate_registry_url(allowlist)
        end
    end
  rescue
    ArgumentError -> {:error, :url_refused}
  end

  def validate_redirect(_current, _location, _allowlist, _hops),
    do: {:error, :url_refused}

  @doc """
  Pin a DNS resolution for `host`: every answer must be a public unicast
  address (private, loopback, link-local incl. cloud metadata
  169.254.169.254, CGNAT, documentation, multicast, reserved, and
  unspecified ranges refused, IPv4 and IPv6 incl. v4-mapped). Empty or
  mixed public/private answer sets are refused whole — a single private
  answer poisons the set. The executor must connect only to a pinned
  address; any re-resolution must be re-pinned through here.
  """
  def pin_resolution(host, addresses) when is_binary(host) and is_list(addresses) do
    cond do
      not valid_dns_name?(host) ->
        {:error, :invalid_host}

      addresses == [] ->
        {:error, :empty_resolution}

      Enum.all?(addresses, &public_address?/1) ->
        {:ok, %{host: host, addresses: addresses}}

      true ->
        {:error, :non_public_address}
    end
  end

  def pin_resolution(_host, _addresses), do: {:error, :invalid_host}

  defp public_address?({a, b, c, d})
       when a in 0..255 and b in 0..255 and c in 0..255 and d in 0..255 do
    not (a == 0 or a == 10 or a == 127 or
           (a == 100 and b in 64..127) or
           (a == 169 and b == 254) or
           (a == 172 and b in 16..31) or
           (a == 192 and b == 0 and c in [0, 2]) or
           (a == 192 and b == 88 and c == 99) or
           (a == 192 and b == 168) or
           (a == 198 and b in [18, 19]) or
           (a == 198 and b == 51 and c == 100) or
           (a == 203 and b == 0 and c == 113) or
           (a == 192 and b == 31 and c == 196) or
           (a == 192 and b == 52 and c == 193) or
           (a == 192 and b == 12 and c == 109) or
           (a == 192 and b == 175 and c == 48) or
           a >= 224)
  end

  defp public_address?({a, b, c, d, e, f, g, h})
       when a in 0..65_535 and b in 0..65_535 and c in 0..65_535 and d in 0..65_535 and
              e in 0..65_535 and f in 0..65_535 and g in 0..65_535 and h in 0..65_535 do
    cond do
      # v4-mapped ::ffff:a.b.c.d — judge the embedded v4
      {a, b, c, d, e} == {0, 0, 0, 0, 0} and f == 0xFFFF ->
        public_address?({div(g, 256), rem(g, 256), div(h, 256), rem(h, 256)})

      # Only global unicast 2000::/3 can be public. Everything else —
      # unspecified, loopback, NAT64, discard, ULA, link-local,
      # multicast, SRv6 5f00::/16, reserved — is refused.
      Bitwise.band(a, 0xE000) != 0x2000 ->
        false

      # Special ranges inside 2000::/3: 2001::/23 IETF special-purpose
      # block (Teredo, benchmarking 2001:2::/48, ORCHID, AMT, AS112,
      # port-control anycast) conservatively refused whole below
      # 2001:200::; 2001:db8::/32 documentation; 2002::/16 6to4;
      # 3fff::/20 documentation.
      a == 0x2001 and b < 0x0200 ->
        false

      a == 0x2001 and b == 0x0DB8 ->
        false

      a == 0x2002 ->
        false

      a == 0x3FFF and Bitwise.band(b, 0xF000) == 0 ->
        false

      true ->
        true
    end
  end

  defp public_address?(_other), do: false

  @doc """
  Response-size accounting for a streaming executor: refuse as soon as
  the running total would exceed `max_bytes` (declared Content-Length
  must be checked through here too, before reading the body).
  """
  def check_response_size(bytes_so_far, chunk_bytes, max_bytes)
      when is_integer(bytes_so_far) and is_integer(chunk_bytes) and is_integer(max_bytes) and
             bytes_so_far >= 0 and chunk_bytes >= 0 and max_bytes > 0 do
    if bytes_so_far + chunk_bytes <= max_bytes do
      {:ok, bytes_so_far + chunk_bytes}
    else
      {:error, :response_too_large}
    end
  end

  def check_response_size(_so_far, _chunk, _max), do: {:error, :response_too_large}

  defp sha256_hex(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
