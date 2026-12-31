defmodule Cybernetic.Workloads.SDLC.TriagePolicy do
  @moduledoc """
  The auto-admit triage policy for hintless events
  (B3 UNI-hlok): which signed events auto-admit without
  an owner hint, which stay hint-gated, and which are
  refused outright — inside the envelope grants, with an
  audited decision receipt per event.

  ## Why this exists

  Intake's standing Rules assess a hintless event by its
  candidate kind: an owner PR on a producing repo
  proposes `reviewer` work (`pr-review-request`), but a
  hintless issue proposes `triage`, matches no Rule, and
  defers to the backstop (`deferred_to_backstop`). That
  deferral is the safe default — and it is also the whole
  of the old behaviour: no configuration anywhere said
  "this class of hintless event may come in on its own."
  This policy is that configuration. It is the third
  leg of the doorbell seam, after the claim (UNI-c52l's
  discipline) and the envelope gate (B1): claim →
  envelope → **triage** → intake.

  ## The policy is data, versioned, and hashed

  A policy is a JSON-shaped map (string keys, the
  envelope's own shape discipline):

      %{
        "policy" => "hlok_triage_policy",
        "version" => 1,
        "classes" => [
          %{
            "name" => "owner-issues-on-fleet-repos",
            "decision" => "auto_admit",
            "sources" => ["github_app_webhook"],
            "event_types" => ["issues"],
            "actions" => ["opened", "reopened"],
            "repos" => ["example-owner/example-repo"],
            "actor_classes" => ["owner"]
          }
        ]
      }

  Each class names a `decision` — `"auto_admit"`,
  `"hint_gated"`, or `"refuse"` — and any subset of the
  match dimensions `sources`, `event_types`, `actions`,
  `repos`, `actor_classes`. An absent dimension matches
  everything; `"*"` in a list matches everything on that
  dimension; `repos` additionally honors the envelope's
  one glob shape, `"prefix/**"`. Classes are tried in
  file order and the **first class matching on every
  stated dimension wins** — order is meaning, exactly as
  in a firewall ruleset, and a broad early class shadows
  a narrow later one by the author's own choice.

  An event no class matches is **hint-gated** — the
  pre-policy behaviour, never auto-admission. A policy
  with an empty class list is valid and auto-admits
  nothing. There is no configuration under which an
  unnamed event class auto-admits.

  The policy carries its `version` and a content hash
  (`policy_hash/1`: SHA-256 over the canonical JSON of
  the material exactly as presented, the
  `EnvelopePolicy` receipt-hash discipline). Both ride
  in every decision record, so the audit chain shows
  which policy — down to the byte — decided what.
  Unknown fields are ignored by validation but are part
  of the hashed material: a policy that differs anywhere
  hashes differently, and the chain can tell.

  ## Fail-closed, totally

  Validation is total, in the `Rules.load/1` posture:
  the name pin, a positive integer version, and every
  class fully well-formed (unique bounded names, a
  decision from the closed vocabulary, bounded string
  lists, actor classes from the closed vocabulary
  `owner` / `user` / `bot` / `any`) — or the whole
  policy is `{:error, :malformed_policy}`. Totality
  covers the hash as well: material canonical JSON
  cannot encode (a tuple in a field validation ignores,
  an invalid-UTF-8 binary) is malformed, so no valid
  policy ever carries the zero hash — that value appears
  only on the seam's record of a policy that was refused
  as malformed. There is no partial read: a malformed
  policy classifies **every** event as refused, and the
  doorbell seam refuses every candidate while one is
  configured (see `DoorbellIntake`). A policy that
  cannot be read decides nothing in anyone's favour.

  ## Actor classes

  The descriptor's actor class is derived, never
  asserted by the event: `owner` when the sender is the
  configured owner login (the same Intake app-env owner
  `Intake`'s sender lock reads; unconfigured, nobody is
  the owner), else `bot` when the sender type is
  `"Bot"`, else `user`. Intake's own sender lock still
  refuses non-owner senders downstream regardless of
  what triage decided — triage is a class policy, not a
  sender lock, and an `auto_admit` for actor class `any`
  admits a stranger's event only as far as intake's
  standing refusal, which is recorded after it.

  ## What this module does not do

  It writes nothing and decides nothing by itself: it is
  a pure function over (policy, descriptor). The seam
  that consults it (`DoorbellIntake`) records every
  decision in the audit chain **before** intake acts on
  it, and a decision that cannot be recorded is not
  acted on. Hinted events are outside its domain
  entirely — a complete hint block is the owner's
  per-item instruction and outranks any class policy;
  the seam records those as `hint_path` and never
  classifies them. And the envelope gate runs before
  this policy is consulted and is never waived by it:
  an `auto_admit` class for a repo the signed envelope
  does not grant is refused at the envelope, before
  triage is reached. This policy attenuates and routes;
  the envelope still wins.
  """

  alias Cybernetic.Trust.EnvelopeVerify

  @policy_name "hlok_triage_policy"
  @decisions %{"auto_admit" => :auto_admit, "hint_gated" => :hint_gated, "refuse" => :refuse}
  @actor_classes ["owner", "user", "bot", "any"]
  @max_text_bytes 256
  @max_list_entries 64
  @max_classes 64

  @type decision :: :auto_admit | :hint_gated | :refuse

  @type class :: %{
          name: binary(),
          decision: decision(),
          sources: [binary()] | nil,
          event_types: [binary()] | nil,
          actions: [binary()] | nil,
          repos: [binary()] | nil,
          actor_classes: [binary()] | nil
        }

  @type t :: %__MODULE__{
          version: pos_integer(),
          hash: binary(),
          classes: [class()]
        }

  @type descriptor :: %{
          required(:source) => binary() | nil,
          required(:event_type) => binary() | nil,
          required(:action) => binary() | nil,
          required(:repo) => binary() | nil,
          required(:sender) => binary() | nil,
          required(:sender_type) => binary() | nil,
          required(:owner) => binary() | nil
        }

  @type classification :: %{
          decision: decision(),
          class: binary() | nil,
          actor_class: binary(),
          policy_version: pos_integer(),
          policy_hash: binary()
        }

  defstruct version: nil, hash: nil, classes: []

  # ------------------------------------------------------------------
  # Construction (total validation)
  # ------------------------------------------------------------------

  @doc """
  Validate raw policy material into a policy. Total:
  any malformation — wrong name pin, missing or
  non-positive version, a class list that is not a
  list, one malformed class among many — refuses the
  whole policy as `{:error, :malformed_policy}`. There
  is no partial policy.
  """
  @spec new(term()) :: {:ok, t()} | {:error, :malformed_policy}
  def new(%{"policy" => @policy_name, "version" => version, "classes" => classes} = raw)
      when is_integer(version) and version > 0 and is_list(classes) and
             length(classes) <= @max_classes do
    with {:ok, validated} <- validate_classes(classes),
         {:ok, hash} <- material_hash(raw) do
      {:ok, %__MODULE__{version: version, hash: hash, classes: validated}}
    else
      :error -> {:error, :malformed_policy}
    end
  end

  def new(_other), do: {:error, :malformed_policy}

  # The hash a validated policy carries is computed from
  # the canonical encoding itself, and material that
  # canonical JSON cannot encode at all — a tuple or an
  # invalid-UTF-8 binary hiding in a field validation
  # ignores — is malformed, never a policy carrying the
  # zero hash: its decisions could not be recorded under
  # a hash that identifies it, which is the property the
  # decision records exist to provide.
  defp material_hash(raw) do
    case EnvelopeVerify.canonical_json(raw) do
      {:ok, json} ->
        {:ok, "sha256:" <> (:crypto.hash(:sha256, json) |> Base.encode16(case: :lower))}

      {:error, _reason} ->
        :error
    end
  end

  @doc """
  The content hash of policy material exactly as
  presented: SHA-256 over its canonical JSON, in the
  `sha256:<hex>` shape the envelope receipts use.
  Material canonical JSON cannot encode hashes to the
  zero hash — a value no real policy can carry, so a
  record bearing it is visibly the record of an
  unhashable (hence malformed) policy.
  """
  @spec policy_hash(term()) :: binary()
  def policy_hash(material) do
    case EnvelopeVerify.canonical_json(material) do
      {:ok, json} ->
        "sha256:" <> (:crypto.hash(:sha256, json) |> Base.encode16(case: :lower))

      {:error, _reason} ->
        "sha256:" <> String.duplicate("0", 64)
    end
  end

  defp validate_classes(classes) do
    Enum.reduce_while(classes, {:ok, [], MapSet.new()}, fn raw, {:ok, acc, names} ->
      case validate_class(raw) do
        {:ok, class} ->
          if MapSet.member?(names, class.name) do
            {:halt, :error}
          else
            {:cont, {:ok, acc ++ [class], MapSet.put(names, class.name)}}
          end

        :error ->
          {:halt, :error}
      end
    end)
    |> case do
      {:ok, validated, _names} -> {:ok, validated}
      :error -> :error
    end
  end

  defp validate_class(raw) when is_map(raw) do
    with {:ok, name} <- fetch_text(raw, "name"),
         {:ok, decision} <- fetch_decision(raw),
         {:ok, sources} <- fetch_dimension(raw, "sources"),
         {:ok, event_types} <- fetch_dimension(raw, "event_types"),
         {:ok, actions} <- fetch_dimension(raw, "actions"),
         {:ok, repos} <- fetch_dimension(raw, "repos"),
         {:ok, actor_classes} <- fetch_actor_classes(raw) do
      {:ok,
       %{
         name: name,
         decision: decision,
         sources: sources,
         event_types: event_types,
         actions: actions,
         repos: repos,
         actor_classes: actor_classes
       }}
    end
  end

  defp validate_class(_raw), do: :error

  defp fetch_text(map, key) do
    case Map.get(map, key) do
      value when is_binary(value) and value != "" and byte_size(value) <= @max_text_bytes ->
        {:ok, value}

      _other ->
        :error
    end
  end

  defp fetch_decision(raw) do
    case Map.fetch(@decisions, Map.get(raw, "decision")) do
      {:ok, decision} -> {:ok, decision}
      :error -> :error
    end
  end

  # An absent dimension is nil (matches everything). A
  # present dimension must be a non-empty bounded list
  # of bounded strings — an empty list would be a class
  # dimension that matches nothing wearing the shape of
  # one that matches everything, and it refuses the
  # policy rather than being read either way.
  defp fetch_dimension(raw, key) do
    case Map.fetch(raw, key) do
      :error ->
        {:ok, nil}

      {:ok, values} when is_list(values) and values != [] and
                           length(values) <= @max_list_entries ->
        if Enum.all?(values, fn value ->
             is_binary(value) and value != "" and byte_size(value) <= @max_text_bytes
           end) do
          {:ok, values}
        else
          :error
        end

      {:ok, _other} ->
        :error
    end
  end

  defp fetch_actor_classes(raw) do
    case fetch_dimension(raw, "actor_classes") do
      {:ok, nil} -> {:ok, nil}
      {:ok, values} -> if Enum.all?(values, &(&1 in @actor_classes)), do: {:ok, values}, else: :error
      :error -> :error
    end
  end

  # ------------------------------------------------------------------
  # Classification
  # ------------------------------------------------------------------

  @doc """
  Classify one event descriptor under a validated
  policy: the first class matching on every stated
  dimension decides; no match is the default
  `:hint_gated` with `class: nil`. The classification
  carries the derived actor class and the policy's
  version and hash, ready to be recorded.
  """
  @spec classify(t(), descriptor()) :: classification()
  def classify(%__MODULE__{} = policy, descriptor) when is_map(descriptor) do
    actor = actor_class(descriptor)

    matched =
      Enum.find(policy.classes, fn class ->
        dimension_match?(class.sources, descriptor_value(descriptor, :source)) and
          dimension_match?(class.event_types, descriptor_value(descriptor, :event_type)) and
          dimension_match?(class.actions, descriptor_value(descriptor, :action)) and
          repo_match?(class.repos, descriptor_value(descriptor, :repo)) and
          actor_match?(class.actor_classes, actor)
      end)

    %{
      decision: if(matched, do: matched.decision, else: :hint_gated),
      class: if(matched, do: matched.name, else: nil),
      actor_class: actor,
      policy_version: policy.version,
      policy_hash: policy.hash
    }
  end

  @doc """
  The descriptor's actor class, derived from the
  configured owner login and the sender type — never
  from a class the event claims for itself. An
  unconfigured (or blank) owner makes nobody the
  owner, the sender lock's own fail-closed posture.
  """
  @spec actor_class(descriptor()) :: binary()
  def actor_class(descriptor) when is_map(descriptor) do
    owner = descriptor_value(descriptor, :owner)
    sender = descriptor_value(descriptor, :sender)

    cond do
      is_binary(owner) and owner != "" and is_binary(sender) and sender == owner -> "owner"
      descriptor_value(descriptor, :sender_type) == "Bot" -> "bot"
      true -> "user"
    end
  end

  defp descriptor_value(descriptor, key) do
    case Map.get(descriptor, key) do
      value when is_binary(value) -> value
      _other -> nil
    end
  end

  # A stated dimension the event carries no value for
  # does not match (an action-scoped class does not
  # catch an actionless event); `"*"` matches any value
  # the event does carry.
  defp dimension_match?(nil, _value), do: true
  defp dimension_match?(_values, nil), do: false
  defp dimension_match?(values, value), do: "*" in values or value in values

  defp repo_match?(nil, _repo), do: true
  defp repo_match?(_globs, nil), do: false

  defp repo_match?(globs, repo) do
    Enum.any?(globs, fn
      "*" -> true
      glob -> glob_match?(glob, repo)
    end)
  end

  # The envelope's one glob shape: "prefix/**" matches
  # the prefix and everything under it; anything else is
  # an exact match. No other wildcard is honored.
  defp glob_match?(glob, path) do
    case String.split(glob, "/**", parts: 2) do
      [prefix, ""] -> path == prefix or String.starts_with?(path, prefix <> "/")
      _other -> glob == path
    end
  end

  defp actor_match?(nil, _actor), do: true
  defp actor_match?(classes, actor), do: "any" in classes or actor in classes
end
