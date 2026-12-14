defmodule Cybernetic.Trust.Intent do
  @moduledoc """
  One declared action, in vaos-kernel's own shape
  (`pkg/models.IntentRequest`): who, what action, on what
  resource, with what string parameters, and an optional
  human description.

  `fingerprint/1` reproduces the kernel's
  `internal/hash.Hasher.HashIntent/1` byte for byte: the
  fields canonicalized as Go's `encoding/json` marshals the
  kernel's normalized struct (fixed field order, parameters
  as key-sorted `[key, value]` pairs, empty parameters and
  empty description omitted, Go's HTML-safe string escaping),
  then BLAKE2b-256, hex encoded. The 2026-12-09 dogfood
  intent — fingerprinted by the Go kernel itself — is a test
  vector, so "same intent, same fingerprint, both systems"
  is a proven property here, not an aspiration.

  Two kernel surfaces to keep apart (verified against kernel
  master `b97db595`): the HTTP token endpoint accepts a
  client-computed `intent_hash`, so this module is what makes
  that hash the kernel's hash; the kernel's gRPC `execute`
  path recomputes the fingerprint *without* the description,
  so an intent that must also verify there has to leave
  `description` empty. The fleet loop uses the HTTP shape and
  carries the description deliberately.
  """

  alias Cybernetic.Trust.Blake2b

  @enforce_keys [:agent_id, :action, :resource]
  defstruct [:agent_id, :action, :resource, parameters: %{}, description: ""]

  @type t :: %__MODULE__{
          agent_id: String.t(),
          action: String.t(),
          resource: String.t(),
          parameters: %{optional(String.t()) => String.t()},
          description: String.t()
        }

  @doc """
  Build and validate an intent from attributes. The kernel
  refuses an empty agent, action, or resource; so does this,
  before any credential is contemplated. Parameters must be
  a string-to-string map — the kernel's type, and the reason
  a fingerprint can bind exact values rather than shapes.
  """
  @spec new(map()) :: {:ok, t()} | {:error, {:invalid_intent, atom()}}
  def new(attrs) when is_map(attrs) do
    intent = struct(__MODULE__, attrs)
    validate(intent)
  end

  @doc "Validate an intent, however it was built."
  @spec validate(t()) :: {:ok, t()} | {:error, {:invalid_intent, atom()}}
  def validate(%__MODULE__{} = intent) do
    cond do
      not non_empty?(intent.agent_id) ->
        {:error, {:invalid_intent, :agent_id_required}}

      not non_empty?(intent.action) ->
        {:error, {:invalid_intent, :action_required}}

      not non_empty?(intent.resource) ->
        {:error, {:invalid_intent, :resource_required}}

      not string_map?(intent.parameters) ->
        {:error, {:invalid_intent, :parameters_must_be_strings}}

      not is_binary(intent.description) ->
        {:error, {:invalid_intent, :description_must_be_a_string}}

      true ->
        {:ok, intent}
    end
  end

  @doc """
  The canonical JSON the kernel hashes: Go field order,
  sorted parameter pairs, `omitempty` honored, Go escaping.
  Exposed so a reviewer can see exactly what a fingerprint
  binds.
  """
  @spec canonical(t()) :: String.t()
  def canonical(%__MODULE__{} = intent) do
    fields =
      [
        {"agent_id", json_string(intent.agent_id)},
        {"action", json_string(intent.action)},
        {"resource", json_string(intent.resource)}
      ] ++ parameters_field(intent.parameters) ++ description_field(intent.description)

    body = Enum.map_join(fields, ",", fn {key, value} -> json_string(key) <> ":" <> value end)
    "{" <> body <> "}"
  end

  @doc "The kernel's intent fingerprint: lowercase hex BLAKE2b-256 of `canonical/1`."
  @spec fingerprint(t()) :: String.t()
  def fingerprint(%__MODULE__{} = intent) do
    intent |> canonical() |> Blake2b.hash256() |> Base.encode16(case: :lower)
  end

  defp parameters_field(parameters) when map_size(parameters) == 0, do: []

  defp parameters_field(parameters) do
    pairs =
      parameters
      |> Enum.sort_by(fn {key, _value} -> key end)
      |> Enum.map_join(",", fn {key, value} ->
        "[" <> json_string(key) <> "," <> json_string(value) <> "]"
      end)

    [{"parameters", "[" <> pairs <> "]"}]
  end

  defp description_field(""), do: []
  defp description_field(description), do: [{"description", json_string(description)}]

  # Go's encoding/json string escaping with HTML escaping on
  # (the json.Marshal default): quote, backslash, the three
  # short control escapes, < > & and U+2028/U+2029 as \uXXXX,
  # remaining controls as \u00XX, everything else verbatim.
  defp json_string(string) do
    escaped =
      for <<codepoint::utf8 <- string>>, into: "" do
        escape(codepoint)
      end

    "\"" <> escaped <> "\""
  end

  defp escape(?"), do: "\\\""
  defp escape(?\\), do: "\\\\"
  defp escape(?\n), do: "\\n"
  defp escape(?\r), do: "\\r"
  defp escape(?\t), do: "\\t"

  defp escape(codepoint) when codepoint in [?<, ?>, ?&, 0x2028, 0x2029],
    do: unicode_escape(codepoint)

  defp escape(codepoint) when codepoint < 0x20, do: unicode_escape(codepoint)
  defp escape(codepoint), do: <<codepoint::utf8>>

  defp unicode_escape(codepoint) do
    "\\u" <>
      (codepoint |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(4, "0"))
  end

  defp non_empty?(value), do: is_binary(value) and value != ""

  defp string_map?(parameters) when is_map(parameters) do
    Enum.all?(parameters, fn {key, value} -> is_binary(key) and is_binary(value) end)
  end

  defp string_map?(_other), do: false
end
