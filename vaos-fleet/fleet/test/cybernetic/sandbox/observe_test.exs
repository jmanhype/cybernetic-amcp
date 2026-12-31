defmodule Cybernetic.Sandbox.ObserveTest do
  use ExUnit.Case, async: true

  alias Cybernetic.Sandbox.Observe

  alias Cybernetic.Sandbox.Observe.{
    Alert,
    EgressAttempt,
    EscapeMatrixAttempt,
    PolicyDeny,
    Threshold,
    TimeoutKill
  }

  # Every timestamp is explicit: nothing here reads the clock.
  @t0 ~U[2026-12-11 12:00:00Z]

  defp base(overrides \\ %{}) do
    Map.merge(
      %{id: "evt-1", tenant: "tenant-a", task_id: "task-1", timestamp: @t0},
      Map.new(overrides)
    )
  end

  defp at(seconds), do: DateTime.add(@t0, seconds, :second)

  defp egress!(id, tenant, ts) do
    {:ok, event} =
      Observe.egress_attempt(base(id: id, tenant: tenant, timestamp: ts, detail: %{target: :dns}))

    event
  end

  defp escape!(id, tenant, ts) do
    {:ok, event} =
      Observe.escape_matrix_attempt(
        base(id: id, tenant: tenant, timestamp: ts, detail: %{vector: :setuid})
      )

    event
  end

  describe "egress_attempt/1" do
    test "builds an event for every target, warn by default" do
      for target <- [:host, :metadata, :dns, :localhost] do
        assert {:ok, %EgressAttempt{} = event} =
                 Observe.egress_attempt(base(detail: %{target: target, addr: "10.0.0.1"}))

        assert event.kind == :egress_attempt
        assert event.id == "evt-1"
        assert event.tenant == "tenant-a"
        assert event.task_id == "task-1"
        assert event.timestamp == @t0
        assert event.severity == :warn
        assert event.detail == %{target: target, addr: "10.0.0.1"}
      end
    end

    test "accepts keyword attrs, string keys, string enums, ISO timestamp, mandate_id" do
      assert {:ok, %EgressAttempt{} = event} =
               Observe.egress_attempt(%{
                 "id" => "evt-2",
                 "tenant" => "tenant-b",
                 "mandate_id" => "mandate-9",
                 "timestamp" => "2026-12-11T12:00:00Z",
                 "severity" => "critical",
                 "detail" => %{"target" => "metadata"}
               })

      assert event.task_id == "mandate-9"
      assert event.timestamp == @t0
      assert event.severity == :critical
      assert event.detail == %{target: :metadata}

      assert {:ok, %EgressAttempt{}} =
               Observe.egress_attempt(
                 id: "evt-3",
                 tenant: "tenant-a",
                 task_id: "task-1",
                 timestamp: @t0,
                 detail: %{target: :host}
               )
    end

    test "rejects invalid input without raising" do
      assert {:error, :invalid_attrs} = Observe.egress_attempt(nil)
      assert {:error, :invalid_attrs} = Observe.egress_attempt("nope")
      assert {:error, :invalid_attrs} = Observe.egress_attempt([1, 2])
      assert {:error, :invalid_attrs} = Observe.egress_attempt(@t0)

      valid = base(detail: %{target: :dns})

      for key <- [:id, :tenant, :task_id, :timestamp, :detail] do
        assert {:error, {:missing_field, ^key}} = Observe.egress_attempt(Map.delete(valid, key))
      end

      assert {:error, {:invalid_field, :id}} = Observe.egress_attempt(%{valid | id: ""})
      assert {:error, {:invalid_field, :tenant}} = Observe.egress_attempt(%{valid | tenant: 7})

      assert {:error, {:invalid_field, :task_id}} =
               Observe.egress_attempt(%{valid | task_id: "  "})

      assert {:error, {:invalid_field, :timestamp}} =
               Observe.egress_attempt(%{valid | timestamp: "yesterday"})

      assert {:error, {:invalid_field, :timestamp}} =
               Observe.egress_attempt(%{valid | timestamp: 1_797_000_000})

      assert {:error, {:invalid_field, :detail}} = Observe.egress_attempt(%{valid | detail: "x"})
      assert {:error, {:missing_detail, :target}} = Observe.egress_attempt(%{valid | detail: %{}})

      assert {:error, {:invalid_detail, :target}} =
               Observe.egress_attempt(%{valid | detail: %{target: :moon}})

      assert {:error, {:invalid_detail, :target}} =
               Observe.egress_attempt(%{valid | detail: %{target: "moon"}})

      assert {:error, {:invalid_field, :severity}} =
               Observe.egress_attempt(Map.put(valid, :severity, :fatal))
    end
  end

  describe "escape_matrix_attempt/1" do
    test "builds an event for every vector, critical by default" do
      for vector <- [
            :syscall,
            :namespace,
            :capability,
            :setuid,
            :fork_bomb,
            :disk_abuse,
            :log_abuse
          ] do
        assert {:ok, %EscapeMatrixAttempt{} = event} =
                 Observe.escape_matrix_attempt(base(detail: %{vector: vector}))

        assert event.kind == :escape_matrix_attempt
        assert event.severity == :critical
        assert event.detail.vector == vector
      end
    end

    test "rejects invalid input" do
      assert {:error, {:missing_field, :detail}} = Observe.escape_matrix_attempt(base())

      assert {:error, {:missing_detail, :vector}} =
               Observe.escape_matrix_attempt(base(detail: %{target: :dns}))

      assert {:error, {:invalid_detail, :vector}} =
               Observe.escape_matrix_attempt(base(detail: %{vector: "teleport"}))

      assert {:error, {:missing_field, :tenant}} =
               Observe.escape_matrix_attempt(
                 Map.delete(base(detail: %{vector: :syscall}), :tenant)
               )

      assert {:error, :invalid_attrs} = Observe.escape_matrix_attempt(:nope)
    end
  end

  describe "timeout_kill/1" do
    test "defaults to the 1s budget, no descendants, info" do
      assert {:ok, %TimeoutKill{} = event} = Observe.timeout_kill(base())
      assert event.kind == :timeout_kill
      assert event.severity == :info
      assert event.detail == %{timeout_ms: 1000, descendants_killed: 0}
    end

    test "records descendants killed and keeps extra detail" do
      assert {:ok, %TimeoutKill{} = event} =
               Observe.timeout_kill(
                 base(detail: %{"timeout_ms" => 1000, "descendants_killed" => 4, signal: "KILL"})
               )

      assert event.detail == %{timeout_ms: 1000, descendants_killed: 4, signal: "KILL"}
    end

    test "rejects invalid input" do
      assert {:error, {:invalid_detail, :timeout_ms}} =
               Observe.timeout_kill(base(detail: %{timeout_ms: 0}))

      assert {:error, {:invalid_detail, :timeout_ms}} =
               Observe.timeout_kill(base(detail: %{timeout_ms: "1s"}))

      assert {:error, {:invalid_detail, :descendants_killed}} =
               Observe.timeout_kill(base(detail: %{descendants_killed: -1}))

      assert {:error, {:invalid_field, :detail}} = Observe.timeout_kill(base(detail: [1]))
      assert {:error, {:missing_field, :id}} = Observe.timeout_kill(Map.delete(base(), :id))
      assert {:error, :invalid_attrs} = Observe.timeout_kill(42)
    end
  end

  describe "policy_deny/1" do
    test "builds an event for every reason, warn by default" do
      for reason <- [:policy, :unsigned_module, :tampered_module, :looping_module] do
        assert {:ok, %PolicyDeny{} = event} =
                 Observe.policy_deny(base(detail: %{reason: reason, module: "m.wasm"}))

        assert event.kind == :policy_deny
        assert event.severity == :warn
        assert event.detail == %{reason: reason, module: "m.wasm"}
      end
    end

    test "rejects invalid input" do
      assert {:error, {:missing_field, :detail}} = Observe.policy_deny(base())
      assert {:error, {:missing_detail, :reason}} = Observe.policy_deny(base(detail: %{}))

      assert {:error, {:invalid_detail, :reason}} =
               Observe.policy_deny(base(detail: %{reason: :vibes}))

      assert {:error, {:invalid_detail, :reason}} =
               Observe.policy_deny(base(detail: %{reason: 3}))

      assert {:error, {:missing_field, :timestamp}} =
               Observe.policy_deny(Map.delete(base(detail: %{reason: :policy}), :timestamp))

      assert {:error, :invalid_attrs} =
               Observe.policy_deny(%Threshold{
                 kind: :policy_deny,
                 count: 1,
                 window_seconds: 1,
                 level: :warn
               })
    end
  end

  describe "kinds/0 and default_severity/1" do
    test "list the four kinds and their defaults" do
      assert Observe.kinds() ==
               [:egress_attempt, :escape_matrix_attempt, :timeout_kill, :policy_deny]

      assert Observe.default_severity(:escape_matrix_attempt) == :critical
      assert Observe.default_severity(:egress_attempt) == :warn
      assert Observe.default_severity(:policy_deny) == :warn
      assert Observe.default_severity(:timeout_kill) == :info
      assert {:error, {:unknown_kind, :nope}} = Observe.default_severity(:nope)
    end
  end

  describe "normalize/1 and the source hooks" do
    test "tap: folds raw fields into detail and records the source" do
      assert {:ok, %EgressAttempt{} = event} =
               Observe.normalize(%{
                 source: :tap,
                 kind: :egress_attempt,
                 id: "obs-1",
                 tenant: "tenant-a",
                 task_id: "task-1",
                 timestamp: @t0,
                 target: :metadata,
                 dst_ip: "169.254.169.254",
                 dst_port: 80
               })

      assert event.id == "obs-1"

      assert event.detail == %{
               source: :tap,
               target: :metadata,
               dst_ip: "169.254.169.254",
               dst_port: 80
             }

      assert {:ok, %EgressAttempt{detail: %{source: :tap}}} =
               Observe.from_tap(base(kind: :egress_attempt, target: :localhost))
    end

    test "proxy: string-keyed observation, explicit detail wins over folded fields" do
      assert {:ok, %PolicyDeny{} = event} =
               Observe.normalize(%{
                 "source" => "proxy",
                 "kind" => "policy_deny",
                 "id" => "obs-2",
                 "tenant" => "tenant-b",
                 "mandate_id" => "mandate-2",
                 "timestamp" => "2026-12-11T12:00:00Z",
                 "reason" => "policy",
                 "detail" => %{"reason" => "looping_module", "host" => "example.invalid"}
               })

      assert event.task_id == "mandate-2"
      assert event.timestamp == @t0

      assert event.detail == %{
               :source => :proxy,
               :reason => :looping_module,
               "host" => "example.invalid"
             }

      assert {:ok, %EgressAttempt{detail: %{source: :proxy, target: :host}}} =
               Observe.from_proxy(base(kind: "egress_attempt", target: "host"))
    end

    test "host_ebpf: accepted for a host process, vantage recorded" do
      assert {:ok, %EscapeMatrixAttempt{} = event} =
               Observe.normalize(
                 base(
                   source: :host_ebpf,
                   vantage: :host_process,
                   kind: :escape_matrix_attempt,
                   vector: :namespace,
                   pid: 4242
                 )
               )

      assert event.severity == :critical

      assert event.detail == %{
               source: :host_ebpf,
               vantage: :host_process,
               vector: :namespace,
               pid: 4242,
               ebpf_verified: false,
               synthetic: true,
               provenance: :unverified_host_ebpf_claim
             }

      assert {:ok, %EscapeMatrixAttempt{detail: %{source: :host_ebpf}}} =
               Observe.from_host_ebpf(
                 base(kind: :escape_matrix_attempt, vector: :syscall, vantage: :host_process)
               )
    end

    test "host_ebpf: rejected for a Firecracker guest; tap/proxy/artifact are not" do
      guest = base(vantage: :firecracker_guest, kind: :escape_matrix_attempt, vector: :fork_bomb)

      assert {:error, :host_ebpf_blind_inside_microvm} =
               Observe.normalize(Map.put(guest, :source, :host_ebpf))

      assert {:error, :host_ebpf_blind_inside_microvm} =
               Observe.from_host_ebpf(%{guest | vantage: "firecracker_guest"})

      for source <- [:tap, :proxy, :artifact] do
        assert {:ok, %EscapeMatrixAttempt{detail: detail}} =
                 Observe.normalize(Map.put(guest, :source, source))

        assert detail.source == source
        assert detail.vantage == :firecracker_guest
      end
    end

    test "artifact: unsigned/tampered module findings and timeout kills" do
      assert {:ok, %PolicyDeny{} = event} =
               Observe.normalize(
                 base(
                   source: :artifact,
                   kind: :policy_deny,
                   severity: :critical,
                   reason: :tampered_module,
                   sha256: "abc123"
                 )
               )

      assert event.severity == :critical
      assert event.detail == %{source: :artifact, reason: :tampered_module, sha256: "abc123"}

      assert {:ok, %PolicyDeny{detail: %{source: :artifact, reason: :unsigned_module}}} =
               Observe.from_artifact(base(kind: :policy_deny, reason: :unsigned_module))

      assert {:ok, %TimeoutKill{detail: detail}} =
               Observe.from_artifact(base(kind: :timeout_kill, descendants_killed: 2))

      assert detail == %{source: :artifact, timeout_ms: 1000, descendants_killed: 2}
    end

    test "unknown or missing source" do
      obs = base(kind: :egress_attempt, target: :dns)

      assert {:error, {:unknown_source, :carrier_pigeon}} =
               Observe.normalize(Map.put(obs, :source, :carrier_pigeon))

      assert {:error, {:unknown_source, "strace"}} =
               Observe.normalize(Map.put(obs, :source, "strace"))

      assert {:error, {:unknown_source, 5}} = Observe.normalize(Map.put(obs, :source, 5))
      assert {:error, {:missing_field, :source}} = Observe.normalize(obs)
    end

    test "hooks reject a contradicting source" do
      obs = base(source: :proxy, kind: :egress_attempt, target: :dns)
      assert {:error, {:source_mismatch, :tap, :proxy}} = Observe.from_tap(obs)
      assert {:error, {:source_mismatch, :artifact, :proxy}} = Observe.from_artifact(obs)
      assert {:error, {:source_mismatch, :host_ebpf, :proxy}} = Observe.from_host_ebpf(obs)
      assert {:ok, %EgressAttempt{}} = Observe.from_proxy(obs)
    end

    test "malformed observations" do
      for bad <- [nil, "tap", 1, [source: :tap], {:tap, %{}}, @t0] do
        assert {:error, :malformed_observation} = Observe.normalize(bad)
        assert {:error, :malformed_observation} = Observe.from_tap(bad)
        assert {:error, :malformed_observation} = Observe.from_proxy(bad)
        assert {:error, :malformed_observation} = Observe.from_host_ebpf(bad)
        assert {:error, :malformed_observation} = Observe.from_artifact(bad)
      end

      obs = base(source: :tap, kind: :egress_attempt, target: :dns)

      assert {:error, {:missing_field, :kind}} = Observe.normalize(Map.delete(obs, :kind))
      assert {:error, {:unknown_kind, :party}} = Observe.normalize(%{obs | kind: :party})
      assert {:error, {:missing_field, :tenant}} = Observe.normalize(Map.delete(obs, :tenant))
      assert {:error, {:missing_field, :id}} = Observe.normalize(Map.delete(obs, :id))

      assert {:error, {:invalid_field, :timestamp}} =
               Observe.normalize(%{obs | timestamp: "not-a-time"})

      assert {:error, {:missing_detail, :target}} = Observe.normalize(Map.delete(obs, :target))
      assert {:error, {:invalid_detail, :target}} = Observe.normalize(%{obs | target: :moon})
      assert {:error, {:invalid_field, :detail}} = Observe.normalize(Map.put(obs, :detail, 3))

      assert {:error, {:unknown_vantage, :orbit}} =
               Observe.normalize(Map.put(obs, :vantage, :orbit))
    end
  end

  describe "microVM blindness" do
    test "microvm_blindness/0 says host eBPF cannot see inside a Firecracker guest" do
      note = Observe.microvm_blindness()

      assert note.vantage == :firecracker_guest
      assert note.host_ebpf_observable == false
      assert note.observable_sources == [:tap, :proxy, :artifact]
      refute :host_ebpf in note.observable_sources
      assert note.note =~ "not observable via host eBPF"
      assert note.note =~ "TAP, proxy and artifact"
    end

    test "observable_sources/1 by vantage" do
      assert Observe.observable_sources(:firecracker_guest) == [:tap, :proxy, :artifact]
      assert Observe.observable_sources(:host_process) == [:tap, :proxy, :host_ebpf, :artifact]
      assert Observe.sources() == [:tap, :proxy, :host_ebpf, :artifact]
      assert {:error, {:unknown_vantage, :orbit}} = Observe.observable_sources(:orbit)
    end
  end

  describe "host eBPF status" do
    test "host_ebpf_available?/0 is false on this VM" do
      assert Observe.host_ebpf_available?() == false
    end

    test "host_ebpf_status/0 labels it unproven / not installed" do
      status = Observe.host_ebpf_status()
      assert status.available == false
      assert status.status == :unproven_not_installed
      assert status.reason =~ "unproven"
    end
  end

  describe "threshold/1 and default_thresholds/0" do
    test "builds a threshold with defaults" do
      assert {:ok, %Threshold{} = threshold} =
               Observe.threshold(kind: :egress_attempt, count: 2, window_seconds: 30)

      assert threshold == %Threshold{
               kind: :egress_attempt,
               count: 2,
               window_seconds: 30,
               level: :warn,
               tenant: :any
             }

      assert {:ok, %Threshold{level: :critical, tenant: "tenant-a", kind: :timeout_kill}} =
               Observe.threshold(%{
                 "kind" => "timeout_kill",
                 "count" => 1,
                 "window_seconds" => 5,
                 "level" => "critical",
                 "tenant" => "tenant-a"
               })
    end

    test "rejects invalid thresholds" do
      assert {:error, :invalid_attrs} = Observe.threshold(nil)
      assert {:error, {:missing_field, :kind}} = Observe.threshold(count: 1, window_seconds: 1)

      assert {:error, {:unknown_kind, :nope}} =
               Observe.threshold(kind: :nope, count: 1, window_seconds: 1)

      assert {:error, {:invalid_field, :count}} =
               Observe.threshold(kind: :policy_deny, count: 0, window_seconds: 1)

      assert {:error, {:missing_field, :window_seconds}} =
               Observe.threshold(kind: :policy_deny, count: 1)

      assert {:error, {:invalid_field, :window_seconds}} =
               Observe.threshold(kind: :policy_deny, count: 1, window_seconds: 1.5)

      assert {:error, {:invalid_field, :level}} =
               Observe.threshold(kind: :policy_deny, count: 1, window_seconds: 1, level: :loud)

      assert {:error, {:invalid_field, :tenant}} =
               Observe.threshold(kind: :policy_deny, count: 1, window_seconds: 1, tenant: :all)
    end

    test "defaults cover every kind and every level; escape matrix is critical at one" do
      defaults = Observe.default_thresholds()

      assert Enum.all?(defaults, &match?(%Threshold{tenant: :any}, &1))

      assert defaults |> Enum.map(& &1.kind) |> Enum.uniq() |> Enum.sort() ==
               Enum.sort(Observe.kinds())

      assert defaults |> Enum.map(& &1.level) |> Enum.uniq() |> Enum.sort() == [
               :critical,
               :info,
               :warn
             ]

      assert [%Threshold{count: 1, level: :critical}] =
               Enum.filter(defaults, &(&1.kind == :escape_matrix_attempt))
    end
  end

  describe "evaluate/3" do
    test "no events, no alerts" do
      assert {:ok, []} = Observe.evaluate([], Observe.default_thresholds(), @t0)
    end

    test "a single escape-matrix attempt fires critical under the defaults" do
      events = [escape!("e1", "tenant-a", @t0)]

      assert {:ok, [alert]} = Observe.evaluate(events, Observe.default_thresholds(), at(10))

      assert alert == %Alert{
               kind: :escape_matrix_attempt,
               tenant: "tenant-a",
               count: 1,
               window_seconds: 60,
               threshold: 1,
               level: :critical
             }
    end

    test "egress fires at the threshold and not below it" do
      four = for n <- 1..4, do: egress!("e#{n}", "tenant-a", at(n))
      assert {:ok, []} = Observe.evaluate(four, Observe.default_thresholds(), at(10))

      five = four ++ [egress!("e5", "tenant-a", at(5))]

      assert {:ok, [%Alert{kind: :egress_attempt, count: 5, threshold: 5, level: :warn}]} =
               Observe.evaluate(five, Observe.default_thresholds(), at(10))
    end

    test "events outside the window, or after now, do not count" do
      events = for n <- 1..5, do: egress!("e#{n}", "tenant-a", at(n))

      # Window is (now - 60s, now]: at now = t0+61 the event at t0+1 has aged out.
      assert {:ok, [%Alert{count: 5}]} =
               Observe.evaluate(events, Observe.default_thresholds(), at(60))

      assert {:ok, []} = Observe.evaluate(events, Observe.default_thresholds(), at(61))

      # At now = t0+4 the event stamped t0+5 is in the future.
      assert {:ok, []} = Observe.evaluate(events, Observe.default_thresholds(), at(4))
    end

    test "tenants are counted in isolation" do
      events =
        for(n <- 1..3, do: egress!("a#{n}", "tenant-a", at(n))) ++
          for n <- 1..3, do: egress!("b#{n}", "tenant-b", at(n))

      # Six egress events in total, three per tenant: neither reaches five.
      assert {:ok, []} = Observe.evaluate(events, Observe.default_thresholds(), at(10))

      more = events ++ for n <- 4..5, do: egress!("a#{n}", "tenant-a", at(n))

      assert {:ok, [%Alert{tenant: "tenant-a", count: 5}]} =
               Observe.evaluate(more, Observe.default_thresholds(), at(10))
    end

    test "a tenant-specific threshold replaces the :any rule for that tenant only" do
      {:ok, strict} =
        Observe.threshold(
          kind: :egress_attempt,
          count: 2,
          window_seconds: 60,
          level: :critical,
          tenant: "tenant-b"
        )

      thresholds = [strict | Observe.default_thresholds()]

      events =
        for(n <- 1..2, do: egress!("a#{n}", "tenant-a", at(n))) ++
          for n <- 1..2, do: egress!("b#{n}", "tenant-b", at(n))

      assert {:ok, [alert]} = Observe.evaluate(events, thresholds, at(10))

      assert alert == %Alert{
               kind: :egress_attempt,
               tenant: "tenant-b",
               count: 2,
               window_seconds: 60,
               threshold: 2,
               level: :critical
             }

      # A lenient per-tenant rule also silences the stricter default for that tenant.
      {:ok, lenient} =
        Observe.threshold(
          kind: :egress_attempt,
          count: 50,
          window_seconds: 60,
          tenant: "tenant-b"
        )

      many = for n <- 1..10, do: egress!("b#{n}", "tenant-b", at(n))
      assert {:ok, []} = Observe.evaluate(many, [lenient | Observe.default_thresholds()], at(20))
    end

    test "every firing threshold yields an alert, ordered tenant, kind, level" do
      kills =
        for n <- 1..10 do
          {:ok, event} =
            Observe.timeout_kill(base(id: "k#{n}", tenant: "tenant-b", timestamp: at(n)))

          event
        end

      events = kills ++ [escape!("x1", "tenant-b", at(1)), escape!("x2", "tenant-a", at(2))]

      assert {:ok, alerts} = Observe.evaluate(events, Observe.default_thresholds(), at(30))

      assert Enum.map(alerts, &{&1.tenant, &1.kind, &1.level, &1.count}) == [
               {"tenant-a", :escape_matrix_attempt, :critical, 1},
               {"tenant-b", :escape_matrix_attempt, :critical, 1},
               {"tenant-b", :timeout_kill, :warn, 10},
               {"tenant-b", :timeout_kill, :info, 10}
             ]

      # Same inputs in another order give the same answer.
      assert {:ok, ^alerts} =
               Observe.evaluate(
                 Enum.reverse(events),
                 Enum.reverse(Observe.default_thresholds()),
                 at(30)
               )
    end

    test "with no thresholds nothing fires" do
      assert {:ok, []} = Observe.evaluate([escape!("e1", "tenant-a", @t0)], [], @t0)
    end

    test "invalid arguments return errors" do
      event = escape!("e1", "tenant-a", @t0)

      assert {:error, {:invalid_event, :nope}} =
               Observe.evaluate([event, :nope], Observe.default_thresholds(), @t0)

      assert {:error, {:invalid_event, %EgressAttempt{}}} =
               Observe.evaluate(
                 [struct(EgressAttempt, id: "x", tenant: "t", task_id: "k", timestamp: "soon")],
                 [],
                 @t0
               )

      assert {:error, {:invalid_threshold, %{}}} = Observe.evaluate([event], [%{}], @t0)

      assert {:error, {:invalid_threshold, %Threshold{}}} =
               Observe.evaluate(
                 [event],
                 [%Threshold{kind: :policy_deny, count: 0, window_seconds: 1, level: :warn}],
                 @t0
               )

      assert {:error, {:invalid_field, :now}} = Observe.evaluate([event], [], "now")
      assert {:error, :invalid_arguments} = Observe.evaluate(:nope, [], @t0)
      assert {:error, :invalid_arguments} = Observe.evaluate([], nil, @t0)
    end
  end

  describe "to_tetragon/2" do
    test "has the Tetragon-shaped fields" do
      {:ok, event} =
        Observe.escape_matrix_attempt(
          base(
            detail: %{
              vector: :setuid,
              pid: 4242,
              binary: "/usr/bin/su",
              arguments: ["-", "root"],
              parent: %{pid: 4000, binary: "/bin/sh", arguments: "-c su", exec_id: "cGFyZW50"}
            }
          )
        )

      shape = Observe.to_tetragon(event, node_name: "node-1")

      assert Map.keys(shape) |> Enum.sort() ==
               ~w(action event_type node_name policy_name process synthetic timestamp)

      assert shape["event_type"] == "process_kprobe"
      assert shape["timestamp"] == "2026-12-11T12:00:00Z"
      assert shape["node_name"] == "node-1"
      assert shape["policy_name"] == "sandbox-observe-escape_matrix_attempt"
      assert shape["action"] == "KPROBE_ACTION_POST"
      assert shape["synthetic"] == true

      process = shape["process"]

      assert Map.keys(process) |> Enum.sort() ==
               ~w(arguments binary exec_id parent pid pod)

      assert process["exec_id"] == Base.encode64("node-1:evt-1")
      assert process["pid"] == 4242
      assert process["binary"] == "/usr/bin/su"
      assert process["arguments"] == "- root"
      assert process["pod"] == %{"namespace" => "tenant-a", "name" => "task-1"}

      assert process["parent"] == %{
               "exec_id" => "cGFyZW50",
               "pid" => 4000,
               "binary" => "/bin/sh",
               "arguments" => "-c su"
             }
    end

    test "absent process detail renders as nil; defaults and overrides apply" do
      {:ok, event} = Observe.timeout_kill(base())

      shape = Observe.to_tetragon(event)

      assert shape["event_type"] == "process_exit"
      assert shape["node_name"] == "unknown"
      assert shape["policy_name"] == "sandbox-observe-timeout_kill"

      assert shape["process"] == %{
               "exec_id" => Base.encode64("unknown:evt-1"),
               "pid" => nil,
               "binary" => nil,
               "arguments" => nil,
               "parent" => nil,
               "pod" => %{"namespace" => "tenant-a", "name" => "task-1"}
             }

      assert Observe.to_tetragon(event, policy_name: "custom")["policy_name"] == "custom"
    end

    test "event type per kind; the shape is JSON-encodable" do
      {:ok, egress} = Observe.egress_attempt(base(detail: %{target: :dns}))
      {:ok, deny} = Observe.policy_deny(base(detail: %{reason: :unsigned_module}))

      assert Observe.to_tetragon(egress)["event_type"] == "process_kprobe"
      assert Observe.to_tetragon(deny)["event_type"] == "policy_deny"
      assert Observe.to_tetragon(deny)["action"] == nil

      assert {:ok, json} = Jason.encode(Observe.to_tetragon(deny))
      assert Jason.decode!(json) == Observe.to_tetragon(deny)
    end

    test "rejects non-events" do
      assert {:error, :invalid_event} = Observe.to_tetragon(%{id: "x"})
      assert {:error, :invalid_event} = Observe.to_tetragon(nil)
      assert {:error, :invalid_event} = Observe.to_tetragon(@t0, node_name: "n")
    end
  end

  describe "to_json_map/1 and to_json/1" do
    test "event renders with string keys and JSON-native values" do
      {:ok, event} =
        Observe.egress_attempt(
          base(
            detail: %{
              :target => :metadata,
              "dst" => "169.254.169.254",
              :seen_at => @t0,
              :tags => [:a, "b", 3],
              :nested => %{ok: true, pair: {1, 2}},
              :raw => <<255, 254>>
            }
          )
        )

      assert Observe.to_json_map(event) == %{
               "id" => "evt-1",
               "tenant" => "tenant-a",
               "task_id" => "task-1",
               "timestamp" => "2026-12-11T12:00:00Z",
               "kind" => "egress_attempt",
               "severity" => "warn",
               "detail" => %{
                 "target" => "metadata",
                 "dst" => "169.254.169.254",
                 "seen_at" => "2026-12-11T12:00:00Z",
                 "tags" => ["a", "b", 3],
                 "nested" => %{"ok" => true, "pair" => "{1, 2}"},
                 "raw" => "<<255, 254>>"
               }
             }
    end

    test "to_json/1 is stable, key-sorted, and round-trips to to_json_map/1" do
      {:ok, event} = Observe.policy_deny(base(detail: %{reason: :tampered_module, b: 1, a: 2}))

      assert {:ok, json} = Observe.to_json(event)
      assert {:ok, ^json} = Observe.to_json(event)

      assert json ==
               ~s({"detail":{"a":2,"b":1,"reason":"tampered_module"},"id":"evt-1",) <>
                 ~s("kind":"policy_deny","severity":"warn","task_id":"task-1",) <>
                 ~s("tenant":"tenant-a","timestamp":"2026-12-11T12:00:00Z"})

      assert Jason.decode!(json) == Observe.to_json_map(event)
    end

    test "every kind encodes" do
      {:ok, egress} = Observe.egress_attempt(base(detail: %{target: :dns}))
      {:ok, escape} = Observe.escape_matrix_attempt(base(detail: %{vector: :log_abuse}))
      {:ok, kill} = Observe.timeout_kill(base(detail: %{descendants_killed: 3}))
      {:ok, deny} = Observe.policy_deny(base(detail: %{reason: :looping_module}))

      for event <- [egress, escape, kill, deny] do
        assert {:ok, json} = Observe.to_json(event)
        decoded = Jason.decode!(json)
        assert decoded["kind"] == Atom.to_string(event.kind)
        assert decoded == Observe.to_json_map(event)
      end
    end

    test "alerts encode too" do
      alert = %Alert{
        kind: :escape_matrix_attempt,
        tenant: "tenant-a",
        count: 1,
        window_seconds: 60,
        threshold: 1,
        level: :critical
      }

      assert Observe.to_json_map(alert) == %{
               "kind" => "escape_matrix_attempt",
               "tenant" => "tenant-a",
               "count" => 1,
               "window_seconds" => 60,
               "threshold" => 1,
               "level" => "critical"
             }

      assert {:ok, json} = Observe.to_json(alert)
      assert Jason.decode!(json) == Observe.to_json_map(alert)
    end

    test "non-events return an error" do
      assert {:error, :invalid_event} = Observe.to_json_map(%{id: "x"})
      assert {:error, :invalid_event} = Observe.to_json_map(nil)
      assert {:error, :invalid_event} = Observe.to_json(:nope)
      assert {:error, :invalid_event} = Observe.to_json(@t0)
    end
  end

  describe "Astra/Neon hardening regressions" do
    test "malformed %Alert{} returns error tuple, never raises" do
      good = %Alert{
        kind: :egress_attempt,
        tenant: "tenant-a",
        count: 5,
        window_seconds: 60,
        threshold: 5,
        level: :warn
      }

      for bad <- [
            %{good | kind: "bad"},
            %{good | kind: :nope},
            %{good | level: "warn"},
            %{good | tenant: {1, 2}},
            %{good | tenant: <<255>>},
            %{good | tenant: "  "},
            %{good | count: 0},
            %{good | count: "5"},
            %{good | count: 4},
            %{good | window_seconds: -1},
            %{good | threshold: nil}
          ] do
        assert {:error, :invalid_alert} = Observe.to_json_map(bad)
        assert {:error, :invalid_alert} = Observe.to_json(bad)
      end

      assert {:ok, _json} = Observe.to_json(good)
    end

    test "host_ebpf omitted vantage fails closed" do
      obs = base(source: :host_ebpf, kind: :escape_matrix_attempt, vector: :syscall)

      assert {:error, :host_ebpf_requires_host_process_vantage} = Observe.normalize(obs)

      assert {:error, :host_ebpf_requires_host_process_vantage} =
               Observe.from_host_ebpf(Map.delete(obs, :source))
    end

    test "host_ebpf provenance marker stamped, spoof overwritten, unmarked rejected" do
      assert {:ok, event} =
               Observe.normalize(
                 base(
                   source: :host_ebpf,
                   vantage: :host_process,
                   kind: :escape_matrix_attempt,
                   vector: :syscall,
                   detail: %{vector: :syscall, ebpf_verified: true, synthetic: false}
                 )
               )

      assert event.detail.ebpf_verified == false
      assert event.detail.synthetic == true
      assert event.detail.provenance == :unverified_host_ebpf_claim
      assert {:ok, json} = Observe.to_json(event)
      assert Jason.decode!(json)["detail"]["ebpf_verified"] == false

      unmarked = %{
        event
        | detail: %{vector: :syscall, source: :host_ebpf, vantage: :host_process}
      }

      assert {:error, :invalid_event} = Observe.to_json_map(unmarked)
      assert {:error, :invalid_event} = Observe.to_tetragon(unmarked)

      assert {:error, {:invalid_event, ^unmarked}} =
               Observe.evaluate([unmarked], Observe.default_thresholds(), @t0)

      assert {:error, :unmarked_host_ebpf_claim} =
               Observe.escape_matrix_attempt(
                 base(detail: %{vector: :syscall, source: :host_ebpf, vantage: :host_process})
               )

      verified = put_in(event.detail.ebpf_verified, true)
      assert {:error, :invalid_event} = Observe.to_json_map(verified)
    end

    test "duplicate event ids deduplicated per tenant in evaluate/3" do
      event = egress!("dup-1", "tenant-a", @t0)

      assert {:ok, []} =
               Observe.evaluate(List.duplicate(event, 5), Observe.default_thresholds(), at(10))

      five = for i <- 1..5, do: egress!("e#{i}", "tenant-a", @t0)

      assert {:ok, [%Alert{count: 5}]} =
               Observe.evaluate(five ++ five, Observe.default_thresholds(), at(10))

      # Same id under another tenant is a distinct event.
      other = for i <- 1..5, do: egress!("e#{i}", "tenant-b", @t0)
      assert {:ok, alerts} = Observe.evaluate(five ++ other, Observe.default_thresholds(), at(10))
      assert Enum.map(alerts, & &1.tenant) |> Enum.sort() == ["tenant-a", "tenant-b"]

      # Duplicate thresholds collapse to one alert.
      [threshold | _] = Observe.default_thresholds()
      escape = escape!("x1", "tenant-a", @t0)
      assert {:ok, [_one]} = Observe.evaluate([escape], [threshold, threshold], at(10))
    end

    test "malformed %DateTime{} rejected everywhere, never raises" do
      bad_dts = [
        %{@t0 | month: 13},
        %{@t0 | day: 32},
        %{@t0 | hour: 24},
        %{@t0 | minute: 60},
        %{@t0 | microsecond: {1_000_000, 6}},
        %{@t0 | microsecond: :nope},
        %{@t0 | time_zone: nil},
        %{@t0 | utc_offset: "0"},
        %{@t0 | year: "2026"}
      ]

      event = egress!("dt-1", "tenant-a", @t0)

      for bad <- bad_dts do
        assert {:error, {:invalid_field, :timestamp}} =
                 Observe.egress_attempt(base(timestamp: bad, detail: %{target: :dns}))

        malformed = %{event | timestamp: bad}
        assert {:error, :invalid_event} = Observe.to_json_map(malformed)
        assert {:error, :invalid_event} = Observe.to_json(malformed)
        assert {:error, :invalid_event} = Observe.to_tetragon(malformed)

        assert {:error, {:invalid_event, ^malformed}} =
                 Observe.evaluate([malformed], [], @t0)

        assert {:error, {:invalid_field, :now}} = Observe.evaluate([event], [], bad)
      end
    end

    test "ISO timestamps outside supported year range rejected at construction" do
      assert {:error, {:invalid_field, :timestamp}} =
               Observe.egress_attempt(
                 base(timestamp: "-0001-01-01T00:00:00Z", detail: %{target: :dns})
               )
    end

    test "window boundaries: now included, now-window excluded, offsets honoured" do
      {:ok, threshold} =
        Observe.threshold(kind: :egress_attempt, count: 1, window_seconds: 60, level: :warn)

      assert {:ok, [%Alert{count: 1}]} =
               Observe.evaluate([egress!("b1", "tenant-a", at(60))], [threshold], at(60))

      assert {:ok, []} =
               Observe.evaluate([egress!("b2", "tenant-a", @t0)], [threshold], at(60))

      {:ok, offset_event} =
        Observe.egress_attempt(
          base(id: "b3", timestamp: "2026-12-11T14:01:00+02:00", detail: %{target: :dns})
        )

      assert {:ok, [%Alert{count: 1}]} = Observe.evaluate([offset_event], [threshold], at(60))
    end

    test "task_id: false is invalid, not a mandate_id fallback" do
      assert {:error, {:invalid_field, :task_id}} =
               Observe.egress_attempt(
                 base(task_id: false, mandate_id: "m-1", detail: %{target: :dns})
               )

      assert {:error, {:invalid_field, :task_id}} =
               Observe.egress_attempt(
                 base()
                 |> Map.delete(:task_id)
                 |> Map.put(:mandate_id, false)
                 |> Map.put(:detail, %{target: :dns})
               )
    end

    test "normalize explicit detail wins across atom/string keys" do
      assert {:ok, event} =
               Observe.normalize(
                 base(
                   source: :proxy,
                   kind: :egress_attempt,
                   dst_ip: "folded",
                   detail: %{"target" => "dns", "dst_ip" => "explicit"}
                 )
               )

      assert event.detail["dst_ip"] == "explicit"
      refute Map.has_key?(event.detail, :dst_ip)
      assert Observe.to_json_map(event)["detail"]["dst_ip"] == "explicit"
    end

    test "improper lists rejected without raising" do
      event = egress!("imp-1", "tenant-a", @t0)
      assert {:error, :invalid_arguments} = Observe.evaluate([event | :bad], [], @t0)

      assert {:error, :invalid_arguments} =
               Observe.evaluate([], [hd(Observe.default_thresholds()) | :bad], @t0)

      assert {:error, :invalid_opts} = Observe.to_tetragon(event, [{:node_name, "n"} | :bad])
      assert {:error, :invalid_opts} = Observe.to_tetragon(event, %{node_name: "n"})
      assert {:error, :invalid_attrs} = Observe.egress_attempt([{:id, "x"} | :bad])

      {:ok, with_args} =
        Observe.escape_matrix_attempt(base(detail: %{vector: :setuid, arguments: ["a" | :bad]}))

      assert Observe.to_tetragon(with_args)["process"]["arguments"] == nil
    end

    test "non-UTF8 strings and opts cannot break JSON" do
      event = egress!("utf-1", "tenant-a", @t0)
      assert {:error, :invalid_event} = Observe.to_json_map(%{event | tenant: <<255>>})
      assert {:error, :invalid_event} = Observe.to_json_map(%{event | id: " "})
      assert {:error, :invalid_event} = Observe.to_json_map(%{event | detail: @t0})

      shape = Observe.to_tetragon(event, node_name: <<255>>, policy_name: "  ")
      assert shape["node_name"] == "unknown"
      assert {:ok, _json} = Jason.encode(shape)
    end

    test "nil entries and missing-field structs return errors, never raise" do
      event = egress!("nil-1", "tenant-a", @t0)
      [threshold | _] = Observe.default_thresholds()

      assert {:error, {:invalid_event, nil}} = Observe.evaluate([nil], [], @t0)
      assert {:error, {:invalid_threshold, nil}} = Observe.evaluate([event], [nil], @t0)
      assert {:error, {:invalid_threshold, nil}} = Observe.evaluate([], [nil, :bad], @t0)

      alert = %Alert{
        kind: :egress_attempt,
        tenant: "tenant-a",
        count: 5,
        window_seconds: 60,
        threshold: 5,
        level: :warn
      }

      assert {:error, :invalid_alert} = Observe.to_json(Map.delete(alert, :level))
      assert {:error, :invalid_event} = Observe.to_json(Map.delete(event, :id))
      assert {:error, :invalid_event} = Observe.to_tetragon(Map.delete(event, :detail))

      assert {:error, {:invalid_threshold, _}} =
               Observe.evaluate([event], [Map.delete(threshold, :level)], @t0)

      assert {:error, {:invalid_event, _}} =
               Observe.evaluate([Map.delete(event, :timestamp)], [], @t0)
    end

    test "atom/string duplicate provenance keys rejected (no null-marker export)" do
      detail = %{
        "vantage" => "host_process",
        "ebpf_verified" => false,
        "synthetic" => true,
        "provenance" => "unverified_host_ebpf_claim",
        vector: :syscall,
        source: :host_ebpf,
        vantage: nil,
        ebpf_verified: nil,
        synthetic: nil,
        provenance: nil
      }

      assert {:error, :conflicting_provenance_keys} =
               Observe.escape_matrix_attempt(base(detail: detail))

      {:ok, marked} =
        Observe.normalize(
          base(
            source: :host_ebpf,
            vantage: :host_process,
            kind: :escape_matrix_attempt,
            vector: :syscall
          )
        )

      dup = %{marked | detail: detail}
      assert {:error, :invalid_event} = Observe.to_json_map(dup)
      assert {:error, {:invalid_event, ^dup}} = Observe.evaluate([dup], [], @t0)
    end

    test "normalize rejects conflicting atom/string envelope provenance keys" do
      # Contradictory guest vantage must not be silently dropped
      # in favour of the atom-key host_process claim.
      assert {:error, :conflicting_provenance_keys} =
               Observe.normalize(
                 base(
                   source: :host_ebpf,
                   vantage: :host_process,
                   kind: :escape_matrix_attempt,
                   vector: :syscall
                 )
                 |> Map.put("vantage", "firecracker_guest")
               )

      # A string host_ebpf source claim beside atom :tap must not
      # evade the provenance stamp by precedence.
      assert {:error, :conflicting_provenance_keys} =
               Observe.normalize(
                 base(source: :tap, kind: :egress_attempt, target: :dns)
                 |> Map.put("source", "host_ebpf")
               )

      # Even agreeing duplicates are ambiguous representation.
      assert {:error, :conflicting_provenance_keys} =
               Observe.normalize(
                 base(source: :tap, kind: :egress_attempt, target: :dns)
                 |> Map.put("source", "tap")
               )

      # Nil atom beside a string claim is still a duplicate pair.
      assert {:error, :conflicting_provenance_keys} =
               Observe.from_host_ebpf(
                 base(
                   source: nil,
                   vantage: :host_process,
                   kind: :escape_matrix_attempt,
                   vector: :syscall
                 )
                 |> Map.put("source", "host_ebpf")
               )

      # Hooks: both-nil duplicate source pair rejects as well —
      # the hook must not drop both keys before the guard.
      for hook <- [:from_tap, :from_proxy, :from_host_ebpf, :from_artifact] do
        assert {:error, :conflicting_provenance_keys} =
                 apply(
                   Observe,
                   hook,
                   [
                     base(
                       source: nil,
                       vantage: :host_process,
                       kind: :egress_attempt,
                       target: :dns
                     )
                     |> Map.put("source", nil)
                   ]
                 )
      end

      # Detail-vs-envelope provenance disagreement rejects: a
      # guest vantage inside detail must not be erased by the
      # envelope host_process claim (microVM-blindness guard).
      assert {:error, :conflicting_provenance_keys} =
               Observe.normalize(
                 base(
                   source: :host_ebpf,
                   vantage: :host_process,
                   kind: :escape_matrix_attempt,
                   detail: %{vector: :syscall, vantage: :firecracker_guest}
                 )
               )

      assert {:error, :conflicting_provenance_keys} =
               Observe.normalize(
                 base(
                   source: :tap,
                   kind: :egress_attempt,
                   detail: %{target: :dns, source: :host_ebpf}
                 )
               )

      # Case-variant keys and values cannot bypass provenance.
      assert {:error, :conflicting_provenance_keys} =
               Observe.normalize(
                 base(source: :tap, kind: :egress_attempt, target: :dns)
                 |> Map.put("Vantage", "firecracker_guest")
               )

      assert {:error, :unmarked_host_ebpf_claim} =
               Observe.escape_matrix_attempt(
                 base(detail: %{vector: :syscall, source: "HOST_EBPF"})
               )

      # Case-variant atom / padded string source claims reject.
      for claim <- [:HOST_EBPF, :Host_Ebpf, "host_ebpf ", :"HOST_EBPF ", :" host_ebpf"] do
        assert {:error, :unmarked_host_ebpf_claim} =
                 Observe.escape_matrix_attempt(
                   base(detail: %{vector: :syscall, source: claim, synthetic: false})
                 )
      end

      # Non-boolean ebpf_verified is a verified claim.
      for claim <- ["true", 1] do
        assert {:error, :unverified_host_ebpf_claim} =
                 Observe.escape_matrix_attempt(
                   base(detail: %{vector: :syscall, ebpf_verified: claim})
                 )
      end

      # Non-provenance envelope duplicates reject too.
      assert {:error, {:conflicting_envelope_keys, :tenant}} =
               Observe.normalize(
                 base(source: :tap, kind: :egress_attempt, target: :dns)
                 |> Map.put("tenant", "tenant-b")
               )
    end
  end
end
