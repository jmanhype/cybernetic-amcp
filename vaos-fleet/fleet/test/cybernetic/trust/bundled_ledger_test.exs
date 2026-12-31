defmodule Cybernetic.Trust.BundledLedgerTest do
  @moduledoc """
  Stream F: the real bundled vaos-ledger (d49adf2c, local
  path dependency) behind the library adapter, with a temp
  store path -- no stub, no fake ledger. Plus the
  default-off supervision decision.
  """

  use ExUnit.Case, async: false

  alias Cybernetic.Trust.{Attack, Evidence}
  alias Cybernetic.Trust.Ledger.{Library, Supervision}

  @now ~U[2026-12-10 14:00:00Z]

  setup do
    name = :"bundled_ledger_#{System.unique_integer([:positive])}"

    path =
      Path.join(
        System.tmp_dir!(),
        "vaos_fleet_ledger_#{System.unique_integer([:positive])}.json"
      )

    start_supervised!({Vaos.Ledger.Epistemic.Ledger, path: path, name: name})

    on_exit(fn ->
      for suffix <- ["", ".gen1", ".gen2", ".gen3"], do: File.rm(path <> suffix)
    end)

    {:ok, client} = Library.new(%{server: name})
    %{client: client, name: name, path: path}
  end

  defp supported_claim(client, title) do
    {:ok, claim} =
      Library.register_claim(client, %{
        title: title,
        statement: "The probe result holds.",
        metadata: %{"trigger_identity" => "fleet:v1:owner/repo:issues:7:v1"}
      })

    {:ok, _evidence} =
      Library.register_evidence(client, claim.id, %Evidence{
        summary: "Probe supported it cleanly",
        direction: :support,
        strength: 1.0
      })

    claim
  end

  test "the bundled ledger is present, not refused as unbundled", %{client: client} do
    assert client.ledger_module == Vaos.Ledger.Epistemic.Ledger
    assert {:ok, _client} = Library.new(%{server: client.server})
  end

  test "supported claim passes the real consistency gate", %{client: client} do
    claim = supported_claim(client, "Cleanly supported")
    assert :ok = Library.consistency_gate(client, claim.id)

    assert {:ok, digest} = Library.digest(client, [], @now)
    assert [entry] = digest.proposes
    assert entry.claim_id == claim.id
    assert entry.status == :supported
    assert entry.consistency_gate == :pass
    assert digest.needs_you == []
  end

  test "open attack blocks the real gate", %{client: client} do
    claim = supported_claim(client, "Attacked")

    assert {:ok, attack} =
             Library.register_attack(client, claim.id, %Attack{
               description: "Ingress validation may block the flow",
               attack_kind: :undermine,
               severity: 0.1
             })

    assert {:blocked, reasons} = Library.consistency_gate(client, claim.id)
    assert {:open_attack, attack.id} in reasons
  end

  test "contradicting evidence blocks as unresolved contradiction", %{client: client} do
    claim = supported_claim(client, "Contested")

    assert {:ok, _} =
             Library.register_evidence(client, claim.id, %Evidence{
               summary: "Counter-probe contradicted it",
               direction: :contradict,
               strength: 0.6
             })

    assert {:blocked, reasons} = Library.consistency_gate(client, claim.id)
    assert :unresolved_contradiction in reasons
  end

  test "unknown claim is a plain not_found", %{client: client} do
    assert {:error, :not_found} = Library.consistency_gate(client, "missing")
  end

  test "supervision is empty by default and refuses an enabled config without a path" do
    assert Supervision.children() == []
    assert Supervision.children(enabled: false, ledger_path: "/tmp/x.json") == []
    assert_raise ArgumentError, fn -> Supervision.children(enabled: true) end

    assert [spec] = Supervision.children(enabled: true, ledger_path: "/tmp/x.json")
    assert spec.restart == :permanent

    assert {Supervision, :start_link, ["/tmp/x.json", _name]} = spec.start

    # The ledger OTP application is not auto-started.
    refute :vaos_ledger in Enum.map(Application.started_applications(), &elem(&1, 0))
  end

  # Materialization (2026-12-13): a producing boot that
  # admits nothing must still leave the store file on
  # disk; absence must mean misconfiguration, not "no
  # claim yet".
  defp supervised_start(path) do
    name = :"bundled_ledger_#{System.unique_integer([:positive])}"

    on_exit(fn ->
      for suffix <- ["", ".gen1", ".gen2", ".gen3"], do: File.rm(path <> suffix)
    end)

    [spec] = Supervision.children(enabled: true, ledger_path: path, ledger_name: name)
    {module, function, args} = spec.start
    {apply(module, function, args), name}
  end

  defp tmp_ledger_path do
    Path.join(
      System.tmp_dir!(),
      "vaos_fleet_ledger_mat_#{System.unique_integer([:positive])}.json"
    )
  end

  test "supervision start materializes an absent store file" do
    path = tmp_ledger_path()
    refute File.exists?(path)

    assert {{:ok, pid}, name} = supervised_start(path)
    assert File.exists?(path)
    assert {:ok, payload} = path |> File.read!() |> Jason.decode()
    assert is_map(payload)
    assert Vaos.Ledger.Epistemic.Ledger.list_claims(name) == []
    GenServer.stop(pid)
  end

  test "supervision start never rewrites or rotates an existing store" do
    path = tmp_ledger_path()
    assert {{:ok, pid}, name} = supervised_start(path)

    {:ok, client} = Library.new(%{server: name})
    claim = supported_claim(client, "Already there")
    GenServer.stop(pid)

    bytes = File.read!(path)
    gen1 = if File.exists?(path <> ".gen1"), do: File.read!(path <> ".gen1")

    assert {{:ok, pid2}, name2} = supervised_start(path)
    assert File.read!(path) == bytes
    assert if(File.exists?(path <> ".gen1"), do: File.read!(path <> ".gen1")) == gen1
    assert [%{id: id}] = Vaos.Ledger.Epistemic.Ledger.list_claims(name2)
    assert id == claim.id
    GenServer.stop(pid2)
  end

  test "supervision start fails closed when the store cannot be materialized" do
    # Parent is a regular file: the ledger's persist
    # mkdir_p cannot create the store directory under it.
    blocker =
      Path.join(
        System.tmp_dir!(),
        "vaos_fleet_ledger_blocker_#{System.unique_integer([:positive])}"
      )

    File.write!(blocker, "not a directory")
    on_exit(fn -> File.rm(blocker) end)
    path = Path.join(blocker, "ledger.json")

    assert {{:error, {:ledger_materialization_failed, _reason}}, name} =
             supervised_start(path)

    assert GenServer.whereis(name) == nil
    refute File.exists?(path)
  end

  test "absent store with generation residue refuses, untouched" do
    path = tmp_ledger_path()
    File.write!(path <> ".gen1", "last acknowledged state")
    on_exit(fn -> File.rm(path <> ".gen1") end)

    assert {{:error, {:ledger_store_missing_with_residue, [".gen1"]}}, name} =
             supervised_start(path)

    assert GenServer.whereis(name) == nil
    refute File.exists?(path)
    assert File.read!(path <> ".gen1") == "last acknowledged state"
  end

  test "dangling symlink at the store path refuses, link intact" do
    path = tmp_ledger_path()
    target = path <> ".unmounted-target"
    File.ln_s!(target, path)
    on_exit(fn -> File.rm(path) end)

    assert {{:error, {:ledger_store_dangling_symlink, ^path}}, name} =
             supervised_start(path)

    assert GenServer.whereis(name) == nil
    assert File.read_link!(path) == target
    refute File.exists?(target)
  end

  test "under a supervisor, a killed ledger restarts without rewriting the store" do
    path = tmp_ledger_path()
    name = :"bundled_ledger_#{System.unique_integer([:positive])}"

    on_exit(fn ->
      for suffix <- ["", ".gen1", ".gen2", ".gen3"], do: File.rm(path <> suffix)
    end)

    [spec] = Supervision.children(enabled: true, ledger_path: path, ledger_name: name)
    {:ok, supervisor} = Supervisor.start_link([spec], strategy: :one_for_one)
    on_exit(fn -> if Process.alive?(supervisor), do: Supervisor.stop(supervisor) end)

    assert File.exists?(path)
    pid = GenServer.whereis(name)
    bytes = File.read!(path)

    Process.exit(pid, :kill)

    new_pid =
      Enum.reduce_while(1..100, nil, fn _, _ ->
        case GenServer.whereis(name) do
          nil ->
            Process.sleep(20)
            {:cont, nil}

          ^pid ->
            Process.sleep(20)
            {:cont, nil}

          other ->
            {:halt, other}
        end
      end)

    assert is_pid(new_pid)
    assert File.read!(path) == bytes
    refute File.exists?(path <> ".gen1")
    Supervisor.stop(supervisor)
  end
end
