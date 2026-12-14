defmodule Cybernetic.Trust.IntentTest do
  use ExUnit.Case, async: true

  alias Cybernetic.Trust.{Blake2b, Intent}

  doctest Blake2b

  defp hex(data), do: data |> Blake2b.hash256() |> Base.encode16(case: :lower)

  test "BLAKE2b-256 published and multi-block vectors" do
    assert hex("") == "0e5751c026e543b2e8ab2eb06099daa1d1e5df47778f7787faab45cdf12fe3a8"
    assert hex("abc") == "bddd813c634239723171ef3fee98579b94964e3bb1cb3e427262c8c068d52319"

    assert hex(String.duplicate("x", 200)) ==
             "7eb9c902d76f4876a0494066a9773bd4f8c0caf612f4683e352af66bc12af33e"
  end

  test "the dogfood intent fingerprints exactly as the Go kernel fingerprinted it" do
    {:ok, intent} =
      Intent.new(%{
        agent_id: "dogfood-organism-agent",
        action: "github.issue.create",
        resource: "jmanhype/recastroom-studio",
        parameters: %{
          "defect" => "sibling-guard-marker-set-missing-home-var-drive",
          "files" => "src/openjutsu/m3_completion.py,src/openjutsu/recipe_gallery.py"
        },
        description:
          "File a GitHub issue on jmanhype/recastroom-studio for the sibling-guard defect " <>
            "(DOGFOOD 2026-12-09: credential issued for proof only, never presented)"
      })

    # vaos-kernel internal/hash, dogfood 2026-12-09, recorded
    # in the audit trail before this module existed.
    assert Intent.fingerprint(intent) ==
             "ec73704161b7bbf1ca4b3b7dc1f5db1d77502643839b5fde1de3d1bab42808d0"
  end

  test "canonical form: sorted pairs, omitempty, Go HTML escaping" do
    {:ok, intent} =
      Intent.new(%{
        agent_id: "fleet",
        action: "github.issue.comment",
        resource: "owner/repo",
        parameters: %{"b" => "2", "a" => "<1&2>"}
      })

    assert Intent.canonical(intent) ==
             ~s({"agent_id":"fleet","action":"github.issue.comment","resource":"owner/repo",) <>
               ~s("parameters":[["a","\\u003c1\\u00262\\u003e"],["b","2"]]})
  end

  test "parameter order does not matter; values and description do" do
    base = %{agent_id: "fleet", action: "a", resource: "r", parameters: %{"x" => "1", "y" => "2"}}
    {:ok, one} = Intent.new(base)
    {:ok, two} = Intent.new(%{base | parameters: %{"y" => "2", "x" => "1"}})
    {:ok, other_value} = Intent.new(%{base | parameters: %{"x" => "9", "y" => "2"}})
    {:ok, described} = Intent.new(Map.put(base, :description, "why"))

    assert Intent.fingerprint(one) == Intent.fingerprint(two)
    assert Intent.fingerprint(one) != Intent.fingerprint(other_value)
    assert Intent.fingerprint(one) != Intent.fingerprint(described)
  end

  test "the kernel's refusals: empty fields and non-string parameters" do
    assert {:error, {:invalid_intent, :agent_id_required}} =
             Intent.new(%{agent_id: "", action: "a", resource: "r"})

    assert {:error, {:invalid_intent, :action_required}} =
             Intent.new(%{agent_id: "f", action: "", resource: "r"})

    assert {:error, {:invalid_intent, :parameters_must_be_strings}} =
             Intent.new(%{agent_id: "f", action: "a", resource: "r", parameters: %{"n" => 3}})
  end
end
