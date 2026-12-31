defmodule Cybernetic.Workloads.SDLC.Rules do
  @moduledoc """
  The standing rules of fleet proactivity (spec §6): the
  named, versioned instructions the owner authors in advance
  that say what proactive work the fleet may propose.

  Rules live in one file under version control —
  `priv/fleet/proactivity_rules.json` as shipped, its
  human-readable companion being
  `docs/FLEET-PROACTIVITY-RULES.md`. The JSON carries a
  `rules_version` for the file as a whole and, per Rule,
  the normative fields of §6.1: `id`, `version`,
  `trigger_scope`, `sender` (only `owner` is expressible),
  `allowed_kinds`, `repo_scope`, `caps`, `communication`,
  and `statement` — plus two fields the matching semantics
  need and the docs page explains: `kind_mode` (where the
  candidate worker kind comes from: `hinted` — the Item's
  hint block names it; `fixed:<kind>` — the Rule names
  it) and `requires` (`complete_hint` / `producing_repo` /
  `none`).

  A Rule never mints authority. Matching is bounded by
  the node's envelope: a Rule whose candidate kind the
  envelope does not allow is **inert** for that node —
  `{:inert, :rule_outside_envelope}` — never an error and
  never an admission. Rules attenuate; the envelope wins.
  """

  @kinds %{
    "triage" => :triage,
    "reviewer" => :reviewer,
    "tester" => :tester,
    "coder" => :coder,
    "tool" => :tool
  }

  @type t :: %__MODULE__{
          rules_version: pos_integer(),
          rules: [rule()]
        }

  @type rule :: %{
          id: binary(),
          version: pos_integer(),
          trigger_events: [binary()],
          trigger_repos: [binary()],
          sender: binary(),
          allowed_kinds: [atom()],
          repo_scope: [binary()],
          kind_mode: binary(),
          requires: binary(),
          caps: map(),
          communication: binary(),
          statement: binary()
        }

  @type match_context :: %{
          required(:event_type) => binary(),
          required(:repo) => binary(),
          required(:candidate_kind) => atom() | nil,
          required(:hint_complete?) => boolean(),
          required(:producing?) => boolean()
        }

  defstruct rules_version: 1, rules: []

  @doc """
  The shipped rules file's path.
  """
  @spec default_path() :: Path.t()
  def default_path do
    :cybernetic
    |> :code.priv_dir()
    |> Path.join("fleet/proactivity_rules.json")
  end

  @doc """
  Load and validate a rules file. Validation is total:
  every rule must carry every field with a sane value, or
  the whole file is refused — a partially loaded rule set
  could silently re-scope intake, so there is none.
  """
  @spec load(Path.t()) :: {:ok, t()} | {:error, term()}
  def load(path \\ default_path()) do
    with {:ok, body} <- File.read(path),
         {:ok, decoded} <- Jason.decode(body),
         {:ok, doc} <- validate(decoded) do
      {:ok, doc}
    else
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Load the rules file or raise — for boot paths that must
  not proceed on a rule set they could not read.
  """
  @spec load!(Path.t()) :: t()
  def load!(path \\ default_path()) do
    case load(path) do
      {:ok, doc} -> doc
      {:error, reason} -> raise "could not load proactivity rules: #{inspect(reason)}"
    end
  end

  @doc """
  Judge one Rule against a trigger context, optionally
  bounded by the node's envelope kinds:

  - `{:match, kind}` — the Rule covers this trigger; the
    candidate worker kind is `kind`;
  - `:no_match` — the Rule's scope does not cover it;
  - `{:inert, :rule_outside_envelope}` — the Rule would
    match, but the candidate kind is outside the envelope
    kinds given; the Rule is inert for this node.
  """
  @spec match(rule(), match_context(), [atom()] | nil) ::
          {:match, atom()} | :no_match | {:inert, :rule_outside_envelope}
  def match(rule, context, envelope_kinds \\ nil) do
    if in_scope?(rule, context) do
      kind = candidate_kind(rule, context)

      cond do
        kind == nil -> :no_match
        kind not in rule.allowed_kinds -> :no_match
        envelope_kinds != nil and kind not in envelope_kinds -> {:inert, :rule_outside_envelope}
        true -> {:match, kind}
      end
    else
      :no_match
    end
  end

  # ------------------------------------------------------------------
  # Matching internals
  # ------------------------------------------------------------------

  defp in_scope?(rule, context) do
    context.event_type in rule.trigger_events and
      repo_in?(context.repo, rule.trigger_repos) and
      repo_in?(context.repo, rule.repo_scope) and
      requirement_met?(rule.requires, context)
  end

  defp repo_in?(_repo, ["*"]), do: true
  defp repo_in?(repo, scope), do: repo in scope

  defp requirement_met?("complete_hint", context), do: context.hint_complete?
  defp requirement_met?("producing_repo", context), do: context.producing?
  defp requirement_met?("none", _context), do: true
  defp requirement_met?(_other, _context), do: false

  defp candidate_kind(%{kind_mode: "hinted"}, context), do: context.candidate_kind

  defp candidate_kind(%{kind_mode: "fixed:" <> kind_name}, _context),
    do: Map.get(@kinds, kind_name)

  defp candidate_kind(_rule, _context), do: nil

  # ------------------------------------------------------------------
  # Validation
  # ------------------------------------------------------------------

  defp validate(%{"rules_version" => version, "rules" => rules})
       when is_integer(version) and version > 0 and is_list(rules) do
    case Enum.reduce_while(rules, {:ok, []}, &validate_rule/2) do
      {:ok, validated} -> {:ok, %__MODULE__{rules_version: version, rules: validated}}
      {:error, _reason} = error -> error
    end
  end

  defp validate(_other), do: {:error, :malformed_rules_file}

  defp validate_rule(raw, {:ok, acc}) when is_map(raw) do
    with {:ok, id} <- fetch_string(raw, "id"),
         {:ok, version} <- fetch_positive_integer(raw, "version"),
         {:ok, events} <- fetch_string_list(raw, ["trigger_scope", "events"]),
         {:ok, trigger_repos} <- fetch_string_list(raw, ["trigger_scope", "repos"]),
         {:ok, "owner"} <- fetch_string(raw, "sender"),
         {:ok, kinds} <- fetch_kinds(raw),
         {:ok, repo_scope} <- fetch_string_list(raw, ["repo_scope"]),
         {:ok, kind_mode} <- fetch_string(raw, "kind_mode"),
         {:ok, requires} <- fetch_string(raw, "requires"),
         {:ok, communication} <- fetch_string(raw, "communication"),
         {:ok, statement} <- fetch_string(raw, "statement") do
      rule = %{
        id: id,
        version: version,
        trigger_events: events,
        trigger_repos: trigger_repos,
        sender: "owner",
        allowed_kinds: kinds,
        repo_scope: repo_scope,
        kind_mode: kind_mode,
        requires: requires,
        caps: Map.get(raw, "caps", %{}),
        communication: communication,
        statement: statement
      }

      {:cont, {:ok, acc ++ [rule]}}
    else
      _other -> {:halt, {:error, {:malformed_rule, raw["id"]}}}
    end
  end

  defp validate_rule(_raw, _acc), do: {:halt, {:error, :malformed_rule}}

  defp fetch_string(map, key) do
    case Map.get(map, key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _other -> :error
    end
  end

  defp fetch_positive_integer(map, key) do
    case Map.get(map, key) do
      value when is_integer(value) and value > 0 -> {:ok, value}
      _other -> :error
    end
  end

  defp fetch_string_list(map, keys) do
    value = get_in(map, keys)

    if is_list(value) and value != [] and Enum.all?(value, &is_binary/1) do
      {:ok, value}
    else
      :error
    end
  end

  defp fetch_kinds(raw) do
    case fetch_string_list(raw, ["allowed_kinds"]) do
      {:ok, names} ->
        kinds = Enum.map(names, &Map.get(@kinds, &1))
        if nil in kinds, do: :error, else: {:ok, kinds}

      :error ->
        :error
    end
  end
end
