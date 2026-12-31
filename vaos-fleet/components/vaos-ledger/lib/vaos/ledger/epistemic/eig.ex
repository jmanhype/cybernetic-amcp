defmodule Vaos.Ledger.Epistemic.EIG do
  @moduledoc """
  Real Expected Information Gain over competing claims (item 29).

  Implements the BED-LLM-style two-term mutual information over
  enumerated outcomes for a set of mutually exclusive claims:

      EIG(action) = H(current belief) − E_o[ H(posterior | o) ]

  where the expectation is over the predictive distribution
  `p(o) = Σ_i belief_i · P(o | claim_i)`. Both terms are computed.
  The predictive-entropy-only shortcut (using `H(predictive)` as if
  it were the gain) is explicitly NOT used: an action can have high
  predictive entropy while telling you nothing about which claim is
  true, and its EIG here is correctly ≈ 0.

  Entropies are in bits (log base 2), so for `n` equally likely
  competing claims the maximum EIG is `log2(n)`.

  ## Shapes

    * beliefs: `%{claim_id => probability}` (need not be perfectly
      normalized; it is normalized on entry, and must have positive
      total mass)
    * action: `%{observations: [%{id: term, likelihoods: %{claim_id => P(observation | claim)}}]}`
      Likelihoods for a claim need not sum to 1 across observations
      (unnormalized observation models still yield a valid predictive
      distribution after normalization of `p(o)`), but every claim in
      the belief map should appear in each observation's likelihoods;
      missing entries are treated as 0.

  ## Rejection filtering

  `reject/3` implements BED-LLM-style rejection filtering: given the
  full observation history (a list of likelihood maps, one per
  ingested observation), a claim's likelihood under the full history
  is the product of its per-observation likelihoods. Claims below
  the threshold are dropped and the survivors renormalized.
  """

  @default_reject_threshold 0.01

  @type beliefs :: %{optional(term()) => float()}
  @type observation :: %{id: term(), likelihoods: %{optional(term()) => float()}}
  @type action :: %{observations: [observation()]}

  @doc "Shannon entropy (bits) of a probability map/list."
  @spec entropy(Enumerable.t(float())) :: float()
  def entropy(probs) do
    Enum.reduce(probs, 0.0, fn p, acc ->
      if p > 0.0, do: acc - p * :math.log2(p), else: acc
    end)
  end

  @doc """
  Full EIG analysis for one candidate action.

  Returns `%{eig, prior_entropy, expected_posterior_entropy,
  predictive}` where `predictive` maps observation id → `p(o)`.
  """
  @spec analyze(beliefs(), action()) :: %{
          eig: float(),
          prior_entropy: float(),
          expected_posterior_entropy: float(),
          predictive: %{optional(term()) => float()}
        }
  def analyze(beliefs, %{observations: observations}) do
    beliefs = normalize!(beliefs)
    prior_entropy = entropy(Map.values(beliefs))

    predictive =
      Map.new(observations, fn obs ->
        p =
          Enum.reduce(beliefs, 0.0, fn {claim, b}, acc ->
            acc + b * likelihood(obs, claim)
          end)

        {obs.id, p}
      end)

    expected_posterior_entropy =
      Enum.reduce(observations, 0.0, fn obs, acc ->
        p_o = predictive[obs.id]

        if p_o > 0.0 do
          posterior =
            Map.new(beliefs, fn {claim, b} -> {claim, b * likelihood(obs, claim) / p_o} end)

          acc + p_o * entropy(Map.values(posterior))
        else
          acc
        end
      end)

    %{
      eig: max(prior_entropy - expected_posterior_entropy, 0.0),
      prior_entropy: prior_entropy,
      expected_posterior_entropy: expected_posterior_entropy,
      predictive: predictive
    }
  end

  @doc "Expected information gain (bits) of `action` under `beliefs`."
  @spec eig(beliefs(), action()) :: float()
  def eig(beliefs, action), do: analyze(beliefs, action).eig

  @doc """
  Posterior belief map after observing `observation_id` under
  `action`'s observation model. Returns `{:error, :unobservable}`
  when the observation has zero predictive probability.
  """
  @spec posterior(beliefs(), action(), term()) :: {:ok, beliefs()} | {:error, :unobservable}
  def posterior(beliefs, %{observations: observations}, observation_id) do
    beliefs = normalize!(beliefs)

    case Enum.find(observations, &(&1.id == observation_id)) do
      nil ->
        {:error, :unobservable}

      obs ->
        p_o =
          Enum.reduce(beliefs, 0.0, fn {claim, b}, acc -> acc + b * likelihood(obs, claim) end)

        if p_o <= 0.0 do
          {:error, :unobservable}
        else
          {:ok, Map.new(beliefs, fn {claim, b} -> {claim, b * likelihood(obs, claim) / p_o} end)}
        end
    end
  end

  @doc """
  Rejection filtering against the full observation history.

  `history` is a list of likelihood maps (`%{claim_id => P(obs | claim)}`),
  one per ingested observation. A claim's full-history likelihood is
  the product over the history. Claims with likelihood below
  `threshold` (default #{0.01}) are dropped; survivors are
  renormalized.

  Returns `{kept_beliefs, dropped_claim_ids}`. If every claim would
  be dropped, returns the original normalized beliefs and an empty
  dropped list — the filter never annihilates the competing set.
  """
  @spec reject(beliefs(), [%{optional(term()) => float()}], float()) ::
          {beliefs(), [term()]}
  def reject(beliefs, history, threshold \\ @default_reject_threshold) do
    beliefs = normalize!(beliefs)

    full_likelihood =
      Map.new(beliefs, fn {claim, _b} ->
        l =
          Enum.reduce(history, 1.0, fn likelihoods, acc ->
            acc * Map.get(likelihoods, claim, 0.0)
          end)

        {claim, l}
      end)

    {kept, dropped} =
      Enum.split_with(beliefs, fn {claim, _b} -> full_likelihood[claim] >= threshold end)

    if kept == [] do
      {beliefs, []}
    else
      {normalize!(Map.new(kept)), Enum.map(dropped, &elem(&1, 0))}
    end
  end

  defp likelihood(%{likelihoods: likelihoods}, claim), do: Map.get(likelihoods, claim, 0.0) / 1.0

  defp normalize!(beliefs) do
    total = Enum.sum(Map.values(beliefs))

    if total <= 0.0 do
      raise ArgumentError, "belief distribution must have positive total mass"
    end

    Map.new(beliefs, fn {k, v} -> {k, v / total} end)
  end
end
