defmodule Cybernetic.Sandbox.FetchTest do
  use ExUnit.Case, async: true

  alias Cybernetic.Sandbox.Fetch

  @hash String.duplicate("a", 64)
  @hash2 String.duplicate("b", 64)

  describe "verify_lockfile/2" do
    @tag :tmp_dir
    test "returns digest and verified bytes on match", %{tmp_dir: dir} do
      path = Path.join(dir, "mix.lock")
      File.write!(path, "hello lock")
      digest = "5a38b58fbc14bab8ec3cee8b4b215ea90b419662a1b5bc6336b62c83a5c048fc"
      assert {:ok, ^digest, "hello lock"} = Fetch.verify_lockfile(path, digest)
    end

    @tag :tmp_dir
    test "hash mismatch refused", %{tmp_dir: dir} do
      path = Path.join(dir, "mix.lock")
      File.write!(path, "hello lock")
      assert {:error, :hash_mismatch} = Fetch.verify_lockfile(path, @hash)
    end

    @tag :tmp_dir
    test "uppercase / malformed / non-binary digest refused without crash", %{tmp_dir: dir} do
      path = Path.join(dir, "mix.lock")
      File.write!(path, "x")
      assert {:error, :invalid_digest} = Fetch.verify_lockfile(path, String.upcase(@hash))
      assert {:error, :invalid_digest} = Fetch.verify_lockfile(path, "abc")
      assert {:error, :invalid_digest} = Fetch.verify_lockfile(path, nil)
      assert {:error, :invalid_digest} = Fetch.verify_lockfile(nil, @hash)
      assert {:error, :invalid_digest} = Fetch.verify_lockfile(path, @hash <> "a")
    end

    @tag :tmp_dir
    test "symlink, directory, missing, oversized all collapse to :unreadable", %{tmp_dir: dir} do
      target = Path.join(dir, "real.lock")
      File.write!(target, "hello lock")
      link = Path.join(dir, "mix.lock")
      File.ln_s!(target, link)
      digest = "5a38b58fbc14bab8ec3cee8b4b215ea90b419662a1b5bc6336b62c83a5c048fc"
      assert {:error, :unreadable} = Fetch.verify_lockfile(link, digest)
      assert {:error, :unreadable} = Fetch.verify_lockfile(dir, digest)
      assert {:error, :unreadable} = Fetch.verify_lockfile(Path.join(dir, "nope"), digest)
      assert {:error, :unreadable} = Fetch.verify_lockfile(target, digest, max_bytes: 4)
    end

    @tag :tmp_dir
    test "FIFO refused without blocking; NUL path collapses to :unreadable", %{tmp_dir: dir} do
      fifo = Path.join(dir, "fifo.lock")
      {_, 0} = System.cmd("mkfifo", [fifo])
      assert {:error, :unreadable} = Fetch.verify_lockfile(fifo, @hash)
      assert {:error, :unreadable} = Fetch.verify_lockfile("a" <> <<0>> <> "b", @hash)
    end
  end

  describe "validators never raise on random bytes" do
    test "structured random inputs yield ok/error tuples only" do
      :rand.seed(:exsss, {4, 12, 2026})
      valid_key = String.duplicate("a", 64)

      for _ <- 1..500 do
        tail =
          for _ <- 1..:rand.uniform(48), into: "" do
            if :rand.uniform(3) == 1,
              do: "%",
              else: <<0x21 + :rand.uniform(0x7E - 0x21)>>
          end

        url = "https://pypi.org/" <> tail

        assert match?({:ok, _}, Fetch.validate_registry_url(url, ["pypi.org"])) or
                 match?({:error, _}, Fetch.validate_registry_url(url, ["pypi.org"]))

        assert match?({:ok, _}, Fetch.validate_redirect("https://pypi.org/", "/" <> tail, ["pypi.org"], 0)) or
                 match?({:error, _}, Fetch.validate_redirect("https://pypi.org/", "/" <> tail, ["pypi.org"], 0))

        assert match?({:ok, _}, Fetch.cache_path("/" <> tail, valid_key)) or
                 match?({:error, _}, Fetch.cache_path("/" <> tail, valid_key))

        addr =
          if :rand.uniform(2) == 1 do
            {:rand.uniform(300) - 1, :rand.uniform(300) - 1, :rand.uniform(300) - 1,
             :rand.uniform(300) - 1}
          else
            List.to_tuple(for _ <- 1..8, do: :rand.uniform(70_000) - 1)
          end

        assert match?({:ok, _}, Fetch.pin_resolution("pypi.org", [addr])) or
                 match?({:error, _}, Fetch.pin_resolution("pypi.org", [addr]))
      end
    end

    test "random byte strings yield ok/error tuples only" do
      :rand.seed(:exsss, {4, 12, 2026})

      for _ <- 1..500 do
        bytes = :rand.bytes(:rand.uniform(64))

        assert match?({:ok, _}, Fetch.pip_requirements_shape(bytes)) or
                 match?({:error, _}, Fetch.pip_requirements_shape(bytes))

        assert match?({:ok, _}, Fetch.validate_registry_url(bytes, ["pypi.org"])) or
                 match?({:error, _}, Fetch.validate_registry_url(bytes, ["pypi.org"]))

        assert match?({:ok, _}, Fetch.validate_redirect(bytes, bytes, ["pypi.org"], 0)) or
                 match?({:error, _}, Fetch.validate_redirect(bytes, bytes, ["pypi.org"], 0))

        assert match?({:ok, _}, Fetch.cache_key(bytes, bytes, bytes)) or
                 match?({:error, _}, Fetch.cache_key(bytes, bytes, bytes))

        assert match?({:ok, _}, Fetch.cache_path(bytes, bytes)) or
                 match?({:error, _}, Fetch.cache_path(bytes, bytes))

        assert match?({:ok, _}, Fetch.pin_resolution(bytes, [bytes])) or
                 match?({:error, _}, Fetch.pin_resolution(bytes, [bytes]))
      end
    end
  end

  describe "pip_requirements_shape/1 accepts" do
    test "pinned hashed lines, whole-line comments, CRLF, continuations, extras" do
      content =
        "# comment\r\nrequests==2.32.3 \\\r\n  --hash=sha256:#{@hash}\r\n" <>
          "flask[async]==3.0.0 --hash=sha256:#{@hash} --hash=sha256:#{@hash2}\n"

      assert {:ok, 2} = Fetch.pip_requirements_shape(content)
    end
  end

  describe "pip_requirements_shape/1 refuses hostile input" do
    test "option lines of every flavour" do
      for line <- [
            "-e .",
            "-e git+https://attacker.example/pkg.git",
            "-r unhashed.txt",
            "-c constraints.txt",
            "--index-url https://attacker.example/simple",
            "--extra-index-url=https://attacker.example/simple",
            "-f https://attacker.example/wheels",
            "--trusted-host attacker.example",
            "--no-binary :all:"
          ] do
        assert {:error, _} = Fetch.pip_requirements_shape(line <> "\n"),
               "accepted: #{line}"
      end

      assert {:error, _} = Fetch.pip_requirements_shape("-e ./evil\n-r unhashed.txt")
    end

    test "comment and hash smuggling" do
      for content <- [
            "evil==1.0.0 # --hash=sha256:#{@hash}",
            "evil==1.0.0 \\\n# --hash=sha256:#{@hash}",
            "# c \\\nevil==1.0",
            "https://attacker.example/--hash=sha256:#{@hash}/evil.tar.gz",
            "evil==1.0 --hash=sha256:#{@hash}-junk",
            "evil==1.0 --hash=sha256:#{@hash}a",
            "requests==2.32.3 --hash=sha256:#{@hash} --extra-index-url=https://attacker.example/simple",
            "git+https://attacker.example/repo.git --hash=sha256:#{@hash}",
            "requests>=2.0 --hash=sha256:#{@hash}",
            "requests==2.32.3 flask==3.0.0 --hash=sha256:#{@hash}",
            "requests @ https://attacker.example/requests.whl --hash=sha256:#{@hash}",
            "requests==2.32.3",
            "requests==2.32.3 --hash=md5:#{String.duplicate("a", 32)}",
            "./local/pkg --hash=sha256:#{@hash}",
            "file:///tmp/pkg.whl --hash=sha256:#{@hash}"
          ] do
        assert {:error, _} = Fetch.pip_requirements_shape(content),
               "accepted: #{inspect(content)}"
      end
    end

    test "pip preprocessing differentials" do
      for content <- [
            "requests==2.32.3 --hash=sha256:#{@hash}\u2028-e ./evil",
            "# note\u2028-e ./evil",
            "requests==2.32.3 --hash=sha256:#{@hash}\u2029-e ./evil",
            "requests==2.32.3 --hash=sha256:#{@hash}\x0b-e ./evil",
            "requests==2.32.3 --hash=sha256:#{@hash}\x0c-e ./evil",
            "# -*- coding: utf-7 -*-\n# x+AAo--e ./evil",
            "# coding: utf-8\nrequests==2.32.3 --hash=sha256:#{@hash}",
            "requests==${VERSION} --hash=sha256:#{@hash}",
            "requests==2.32.3 --hash=sha256:#{@hash}\revil==1.0",
            "requests==2.32.3 --hash=sha256:#{@hash}\x00",
            "requests==2.32.3 --hash=sha256:#{@hash}\x1c-e ./evil",
            "requests==2.32.3 --hash=sha256:#{@hash}\x1d-e ./evil",
            "requests==2.32.3 --hash=sha256:#{@hash}\x1e-e ./evil",
            "requests==2.32.3 --hash=sha256:#{@hash}\u0085-e ./evil",
            "  -e ./evil",
            "réquests==2.32.3 --hash=sha256:#{@hash}"
          ] do
        assert {:error, _} = Fetch.pip_requirements_shape(content),
               "accepted: #{inspect(content)}"
      end
    end

    test "tab-separated requirement refused (pip tokenization differential)" do
      assert {:error, _} =
               Fetch.pip_requirements_shape("requests==2.32.3\t--hash=sha256:#{@hash}")
    end

    test "continuation flood bounded" do
      assert {:error, _} = Fetch.pip_requirements_shape(String.duplicate("a\\\n", 300_000))
    end

    test "empty, comment-only, duplicate, non-binary" do
      assert {:error, :empty_requirements} = Fetch.pip_requirements_shape("")
      assert {:error, :empty_requirements} = Fetch.pip_requirements_shape("# only\n\n")

      assert {:error, _} =
               Fetch.pip_requirements_shape(
                 "Requests==2.32.3 --hash=sha256:#{@hash}\nrequests==2.32.3 --hash=sha256:#{@hash2}"
               )

      assert {:error, _} = Fetch.pip_requirements_shape(nil)
    end
  end

  describe "refuse_shared_cache/1" do
    test "only per-task unshared read-only accepted; all other triples refused" do
      for shared <- [true, false], writable <- [true, false], per_tenant <- [true, false] do
        config = %{shared: shared, writable: writable, per_tenant: per_tenant}

        if config == %{shared: false, writable: false, per_tenant: false} do
          assert {:ok, :per_task_read_only} = Fetch.refuse_shared_cache(config)
        else
          assert {:error, :unsafe_cache_config} = Fetch.refuse_shared_cache(config),
                 "accepted: #{inspect(config)}"
        end
      end
    end

    test "partial maps, extra keys, non-booleans, non-maps refused" do
      for config <- [
            %{per_tenant: true, writable: false},
            %{shared: false, writable: false},
            %{shared: false, writable: false, per_tenant: false, extra: true},
            %{shared: :no, writable: false, per_tenant: false},
            %{shared: false, writable: nil, per_tenant: false},
            "shared",
            nil,
            []
          ] do
        assert {:error, :unsafe_cache_config} = Fetch.refuse_shared_cache(config),
               "accepted: #{inspect(config)}"
      end
    end
  end

  describe "cache_key/3" do
    test "known-answer vector" do
      assert {:ok, "5156583872d8db5469486ca69c3e174aaf1c3aec4f2a1d7737bd4355464184ad"} =
               Fetch.cache_key(@hash, "sha256:#{@hash2}", "x86_64")
    end

    test "field allowlists refuse empty, unpinned, newline, CR, NUL, bad arch" do
      img = "sha256:#{@hash2}"
      assert {:error, :invalid_field} = Fetch.cache_key("", img, "x86_64")
      assert {:error, :invalid_field} = Fetch.cache_key(@hash, "image", "x86_64")
      assert {:error, :invalid_field} = Fetch.cache_key(@hash, img, "armv7")
      assert {:error, :invalid_field} = Fetch.cache_key(@hash <> "\n", img, "x86_64")
      assert {:error, :invalid_field} = Fetch.cache_key(@hash, img <> "\r", "x86_64")
      assert {:error, :invalid_field} = Fetch.cache_key(@hash, img, "x86_64\0")
      assert {:error, :invalid_field} = Fetch.cache_key(nil, img, "x86_64")
      assert {:ok, _} = Fetch.cache_key(@hash, img, "aarch64")
    end

    test "each field independently changes the key (known answers)" do
      img = "sha256:#{@hash2}"

      assert {:ok, "cd7b3729e0eefe71753bd7d79dd349dbade8c88a1ca2d6bd7121c6e243618ab5"} =
               Fetch.cache_key(String.duplicate("c", 64), img, "x86_64")

      assert {:ok, "c6a89768d0e84b5a5654a445c6aecf8e73e78e8068c0bb131a38c82cae5fc4b5"} =
               Fetch.cache_key(@hash, "sha256:" <> String.duplicate("d", 64), "x86_64")

      assert {:ok, "d9335b392ee0dd64d3d57c79583798cb032ac134c7c0488b59122cb54b1a3774"} =
               Fetch.cache_key(@hash, img, "aarch64")
    end
  end

  describe "cache_path/2" do
    test "hardcoded key literal splits 2/62 under absolute root" do
      key = "ab" <> String.duplicate("c", 62)
      assert {:ok, "/var/cache/fleet/ab/" <> rest} = Fetch.cache_path("/var/cache/fleet", key)
      assert String.length(rest) == 62
    end

    test "bad keys and bad roots refused without crash" do
      key = String.duplicate("a", 64)
      assert {:error, _} = Fetch.cache_path("/var/cache", key <> "\n")
      assert {:error, _} = Fetch.cache_path("/var/cache", key <> "a")
      assert {:error, _} = Fetch.cache_path("/var/cache", nil)
      assert {:error, _} = Fetch.cache_path("", key)
      assert {:error, _} = Fetch.cache_path("relative/cache", key)
      assert {:error, _} = Fetch.cache_path("/cache/../etc", key)
      assert {:error, _} = Fetch.cache_path("/cache/", key)
      assert {:error, _} = Fetch.cache_path(nil, key)
    end
  end

  describe "validate_registry_url/2" do
    @allow ["pypi.org", "files.pythonhosted.org", "repo.hex.pm"]

    test "allowlisted https accepted" do
      assert {:ok, %URI{host: "pypi.org"}} =
               Fetch.validate_registry_url("https://pypi.org/simple/requests/", @allow)

      assert {:ok, _} = Fetch.validate_registry_url("https://repo.hex.pm:443/tarballs/x", @allow)

      assert {:ok, _} =
               Fetch.validate_registry_url(
                 "https://files.pythonhosted.org/packages/ab/torch-2.0.0%2Bcpu-cp311-none-any.whl",
                 @allow
               )

      assert {:ok, _} =
               Fetch.validate_registry_url("https://pypi.org/simple/a%2541b/", @allow)
    end

    test "SSRF and smuggling shapes refused" do
      for url <- [
            "http://pypi.org/simple/",
            "https://evil.example/simple/",
            "https://pypi.org.evil.example/simple/",
            "https://evilpypi.org/simple/",
            "https://pypi.org@evil.example/simple/",
            "https://user:pass@pypi.org/simple/",
            "https://127.0.0.1/simple/",
            "https://169.254.169.254/latest/meta-data/",
            "https://[::1]/simple/",
            "https://pypi.org./simple/",
            "https://PYPI.ORG/simple/",
            "https://pypi.org:8443/simple/",
            "https://pypi.org/simple/#frag",
            "https://pypi.org\\@evil.example/",
            "https://pypi.org/%2e%2e/%2e%2e/etc",
            "https://pypi.org/a/../b",
            "ftp://pypi.org/x",
            "https://pypi.org /simple/",
            "https://pypi.org/x\r\ny",
            "https://pypi.org/x\ny",
            "https://pypi.org:abc/",
            "https://pypi.org:443evil/",
            "https://pypi.org:99999999999999999999/",
            "https://pypi.org:/",
            "https://pypi.org:0443/",
            "https://pypi.org/%zz",
            "https://pypi.org/x?q=100%",
            "https://pypi.org/%2",
            "https://pypi.org/x?q=%g0",
            "https://pypi.org/%252e%252e/%252e%252e/etc"
          ] do
        assert {:error, :url_refused} = Fetch.validate_registry_url(url, @allow),
               "accepted: #{url}"
      end

      assert {:error, _} = Fetch.validate_registry_url(nil, @allow)
    end
  end

  describe "validate_redirect/4" do
    @allow ["pypi.org", "files.pythonhosted.org"]

    test "allowlisted hop and relative hop accepted" do
      assert {:ok, _} =
               Fetch.validate_redirect(
                 "https://pypi.org/simple/requests/",
                 "https://files.pythonhosted.org/packages/x.whl",
                 @allow,
                 0
               )

      assert {:ok, _} =
               Fetch.validate_redirect("https://pypi.org/simple/", "/simple/requests/", @allow, 1)
    end

    test "downgrade, off-allowlist, metadata, and hop cap refused" do
      assert {:error, _} =
               Fetch.validate_redirect("https://pypi.org/", "http://pypi.org/", @allow, 0)

      assert {:error, _} =
               Fetch.validate_redirect("https://pypi.org/", "https://evil.example/", @allow, 0)

      assert {:error, _} =
               Fetch.validate_redirect(
                 "https://pypi.org/",
                 "https://169.254.169.254/latest/meta-data/",
                 @allow,
                 0
               )

      assert {:error, :too_many_redirects} =
               Fetch.validate_redirect("https://pypi.org/", "/x", @allow, 5)

      assert {:error, _} =
               Fetch.validate_redirect("https://pypi.org/", "/%zz", @allow, 0)

      assert {:error, _} =
               Fetch.validate_redirect("https://pypi.org/", "/x?q=100%", @allow, 0)

      assert {:error, _} = Fetch.validate_redirect("relative", "/x", @allow, 0)
      assert {:error, _} = Fetch.validate_redirect("https://pypi.org/", "/x", @allow, -100)
      assert {:error, _} = Fetch.validate_redirect("https://evil.example/", "/x", @allow, 0)
    end

    test "exact resolved targets" do
      assert {:ok,
              %URI{
                host: "files.pythonhosted.org",
                path: "/packages/x.whl",
                query: nil,
                port: 443
              }} =
               Fetch.validate_redirect(
                 "https://pypi.org/simple/requests/",
                 "https://files.pythonhosted.org/packages/x.whl",
                 @allow,
                 0
               )

      assert {:ok, %URI{host: "files.pythonhosted.org", path: "/packages/x.whl", query: "a=1"}} =
               Fetch.validate_redirect(
                 "https://pypi.org/simple/requests/",
                 "//files.pythonhosted.org/packages/x.whl?a=1",
                 @allow,
                 0
               )

      assert {:ok, %URI{host: "pypi.org", path: "/simple/requests/", port: 443}} =
               Fetch.validate_redirect("https://pypi.org/simple/", "/simple/requests/", @allow, 1)
    end
  end

  describe "pin_resolution/2" do
    test "public v4/v6 accepted" do
      assert {:ok, %{host: "pypi.org", addresses: [{151, 101, 0, 223}]}} =
               Fetch.pin_resolution("pypi.org", [{151, 101, 0, 223}])

      assert {:ok, _} = Fetch.pin_resolution("pypi.org", [{0x2606, 0x2800, 0, 0, 0, 0, 0, 1}])
      assert {:ok, _} = Fetch.pin_resolution("pypi.org", [{0x2001, 0x0200, 0, 0, 0, 0, 0, 1}])
      assert {:ok, _} = Fetch.pin_resolution("pypi.org", [{0x3FFF, 0x1000, 0, 0, 0, 0, 0, 1}])
      assert {:ok, _} = Fetch.pin_resolution("pypi.org", [{172, 32, 0, 1}])
      assert {:ok, _} = Fetch.pin_resolution("pypi.org", [{100, 128, 0, 1}])
    end

    test "private/reserved/mixed/empty refused whole" do
      for addrs <- [
            [{127, 0, 0, 1}],
            [{10, 0, 0, 5}],
            [{172, 16, 0, 1}],
            [{192, 168, 1, 1}],
            [{169, 254, 169, 254}],
            [{100, 64, 0, 1}],
            [{0, 0, 0, 0}],
            [{224, 0, 0, 1}],
            [{151, 101, 0, 223}, {127, 0, 0, 1}],
            [{0, 0, 0, 0, 0, 0, 0, 1}],
            [{0xFE80, 0, 0, 0, 0, 0, 0, 1}],
            [{0xFD00, 0, 0, 0, 0, 0, 0, 1}],
            [{0, 0, 0, 0, 0, 0xFFFF, 0x7F00, 0x0001}],
            [{0x2001, 0x0DB8, 0, 0, 0, 0, 0, 1}],
            [{0x2001, 0x0002, 0, 0, 0, 0, 0, 1}],
            [{0x3FFF, 0, 0, 0, 0, 0, 0, 1}],
            [{0x5F00, 0, 0, 0, 0, 0, 0, 1}],
            [{0x2001, 0, 0, 0, 0, 0, 0, 1}],
            [{192, 31, 196, 1}],
            [{198, 18, 0, 1}],
            [{192, 0, 2, 1}],
            [{198, 51, 100, 1}],
            [{203, 0, 113, 1}],
            [{192, 88, 99, 1}],
            [{240, 0, 0, 1}],
            [{255, 255, 255, 255}],
            [{0x2002, 0, 0, 0, 0, 0, 0, 1}],
            [{0x0064, 0xFF9B, 0, 0, 0, 0, 0, 1}],
            [{0xFF02, 0, 0, 0, 0, 0, 0, 1}],
            [{0, 0, 0, 0, 0, 0xFFFF, 0x0A00, 0x0001}],
            [],
            ["151.101.0.223"],
            [{999, 0, 0, 1}]
          ] do
        assert {:error, _} = Fetch.pin_resolution("pypi.org", addrs),
               "accepted: #{inspect(addrs)}"
      end

      assert {:error, _} = Fetch.pin_resolution("127.0.0.1", [{151, 101, 0, 223}])
    end
  end

  describe "check_response_size/3" do
    test "bounds enforced" do
      assert {:ok, 100} = Fetch.check_response_size(60, 40, 100)
      assert {:error, :response_too_large} = Fetch.check_response_size(60, 41, 100)
      assert {:error, _} = Fetch.check_response_size(-1, 0, 100)
      assert {:error, _} = Fetch.check_response_size(0, 0, 0)
    end
  end
end
