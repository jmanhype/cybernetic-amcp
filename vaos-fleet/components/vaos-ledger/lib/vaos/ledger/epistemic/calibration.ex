defmodule Vaos.Ledger.Epistemic.Calibration do
  @moduledoc """
  Calibration harness for ledger confidence scores (item 25).

  Records `(score, outcome)` pairs and fits a monotone recalibration map:

    * **Platt scaling** — a two-parameter logistic map
      `p = 1 / (1 + exp(a * score + b))`, fitted by damped Newton
      iterations on the log-loss. Used below #{1000} pairs.
    * **Isotonic regression** — the pool-adjacent-violators algorithm
      (PAVA) over score-sorted pairs. Used at or above #{1000} pairs,
      where a non-parametric monotone map is well supported.

  ## Uncalibrated state

  Until at least #{20} pairs have been recorded (`@min_samples`),
  `calibrate/2` returns `{:uncalibrated, score}` with the score
  unchanged: the harness refuses to present a fitted probability it
  cannot support. At or above the threshold it returns
  `{:ok, calibrated_score}`.

  Pure and struct-based: no processes, no new dependencies.
  Outcomes may be `true`/`false` or `1`/`0`; scores are clamped to
  `[0, 1]`.
  """

  alias Vaos.Ledger.Epistemic.Models

  @min_samples 20
  @isotonic_threshold 1_000

  @type pair :: {float(), 0 | 1}
  @type t :: %__MODULE__{pairs: [pair()], fitted: map() | nil}

  defstruct pairs: [], fitted: nil

  @doc "Minimum number of recorded pairs before calibration is offered."
  def min_samples, do: @min_samples

  @doc "Pair count at or above which isotonic regression replaces Platt scaling."
  def isotonic_threshold, do: @isotonic_threshold

  @doc "An empty calibration harness."
  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc "Record one `(score, outcome)` pair."
  @spec record(t(), number(), boolean() | 0 | 1) :: t()
  def record(%__MODULE__{} = cal, score, outcome)
      when is_number(score) do
    pair = {Models.clamp(score / 1.0), normalize_outcome(outcome)}
    %{cal | pairs: [pair | cal.pairs], fitted: nil}
  end

  @doc "Record many pairs from a list of `{score, outcome}` tuples."
  @spec record_many(t(), [{number(), boolean() | 0 | 1}]) :: t()
  def record_many(%__MODULE__{} = cal, pairs) do
    Enum.reduce(pairs, cal, fn {score, outcome}, acc -> record(acc, score, outcome) end)
  end

  @doc "Number of recorded pairs."
  @spec count(t()) :: non_neg_integer()
  def count(%__MODULE__{pairs: pairs}), do: length(pairs)

  @doc """
  Fit a calibrator to the recorded pairs.

  Chooses isotonic regression (PAVA) when at least
  #{1000} pairs exist, Platt scaling otherwise. Returns the harness
  with `:fitted` populated; fitting with fewer than #{20} pairs still
  succeeds (so callers can inspect the would-be map) but `calibrate/2`
  keeps returning `:uncalibrated` until the threshold is met.
  """
  @spec fit(t()) :: t()
  def fit(%__MODULE__{pairs: pairs} = cal) do
    fitted =
      if length(pairs) >= @isotonic_threshold do
        %{type: :isotonic, blocks: pava(Enum.sort_by(pairs, &elem(&1, 0)))}
      else
        {a, b} = platt_fit(pairs)
        %{type: :platt, a: a, b: b}
      end

    %{cal | fitted: fitted}
  end

  @doc """
  Calibrate a raw score.

  Returns `{:uncalibrated, score}` (score unchanged, clamped) while
  fewer than #{20} pairs are recorded; otherwise fits on demand if
  needed and returns `{:ok, calibrated_score}`.
  """
  @spec calibrate(t(), number()) :: {:uncalibrated, float()} | {:ok, float()}
  def calibrate(%__MODULE__{} = cal, score) when is_number(score) do
    score = Models.clamp(score / 1.0)

    if count(cal) < @min_samples do
      {:uncalibrated, score}
    else
      cal = if cal.fitted, do: cal, else: fit(cal)
      {:ok, apply_fitted(cal.fitted, score)}
    end
  end

  @doc """
  Brier score of the recorded pairs using their raw scores:
  mean squared error between score and outcome. Lower is better;
  range `[0, 1]`. Returns `nil` with no pairs.
  """
  @spec brier(t() | [pair()]) :: float() | nil
  def brier(%__MODULE__{pairs: pairs}), do: brier(pairs)
  def brier([]), do: nil

  def brier(pairs) when is_list(pairs) do
    pairs = normalize_pairs(pairs)
    sum = Enum.reduce(pairs, 0.0, fn {s, o}, acc -> acc + (s - o) * (s - o) end)
    sum / length(pairs)
  end

  @doc """
  Brier score using calibrated predictions (fits on demand).
  Returns `nil` below the minimum sample threshold.
  """
  @spec brier_calibrated(t()) :: float() | nil
  def brier_calibrated(%__MODULE__{} = cal) do
    if count(cal) < @min_samples do
      nil
    else
      cal = if cal.fitted, do: cal, else: fit(cal)

      cal.pairs
      |> Enum.map(fn {s, o} -> {apply_fitted(cal.fitted, s), o} end)
      |> brier()
    end
  end

  @doc """
  Expected Calibration Error over `bins` equal-width bins of the raw
  scores: the sample-weighted mean of |mean score − outcome rate|
  per bin. Range `[0, 1]`; 0 is perfectly calibrated. Accepts the
  harness or a raw pair list. Returns `nil` with no pairs.
  """
  @spec ece(t() | [pair()], pos_integer()) :: float() | nil
  def ece(cal_or_pairs, bins \\ 10)
  def ece(%__MODULE__{pairs: pairs}, bins), do: ece(pairs, bins)
  def ece([], _bins), do: nil

  def ece(pairs, bins) when is_list(pairs) and is_integer(bins) and bins > 0 do
    pairs = normalize_pairs(pairs)
    n = length(pairs)

    pairs
    |> Enum.group_by(fn {s, _o} -> min(trunc(s * bins), bins - 1) end)
    |> Enum.reduce(0.0, fn {_bin, group}, acc ->
      m = length(group)
      mean_score = Enum.sum(Enum.map(group, &elem(&1, 0))) / m
      rate = Enum.sum(Enum.map(group, &elem(&1, 1))) / m
      acc + m / n * abs(mean_score - rate)
    end)
  end

  # -- fitted-map application --

  defp apply_fitted(%{type: :platt, a: a, b: b}, score) do
    Models.clamp(logistic(-(a * score + b)))
  end

  defp apply_fitted(%{type: :isotonic, blocks: blocks}, score) do
    case Enum.find(blocks, fn {upper, _v} -> score <= upper end) do
      {_upper, value} -> value
      nil -> blocks |> List.last() |> elem(1)
    end
  end

  # -- Platt scaling: damped Newton on (a, b) for log-loss --

  defp platt_fit([]), do: {0.0, 0.0}

  defp platt_fit(pairs) do
    # Platt's target smoothing: replace hard 0/1 targets with
    # (N+ + 1)/(N+ + 2) and 1/(N- + 2). Without it, separable data
    # (e.g. all outcomes identical) drives the Newton steps to
    # infinity.
    n_pos = Enum.count(pairs, fn {_s, o} -> o == 1 end)
    n_neg = length(pairs) - n_pos
    hi = (n_pos + 1) / (n_pos + 2)
    lo = 1.0 / (n_neg + 2)
    smoothed = Enum.map(pairs, fn {s, o} -> {s, if(o == 1, do: hi, else: lo)} end)

    # Initialize b so the map starts near the base rate.
    rate = Enum.sum(Enum.map(pairs, &elem(&1, 1))) / length(pairs)
    rate = min(max(rate, 1.0e-6), 1.0 - 1.0e-6)
    b0 = -:math.log(rate / (1.0 - rate))
    platt_newton(smoothed, {0.0, b0}, 0, 100)
  end

  defp platt_newton(_pairs, params, iter, max_iter) when iter >= max_iter, do: params

  defp platt_newton(pairs, {a, b}, iter, max_iter) do
    {ga, gb, haa, hab, hbb} =
      Enum.reduce(pairs, {0.0, 0.0, 0.0, 0.0, 0.0}, fn {s, o}, {ga, gb, haa, hab, hbb} ->
        p = logistic(-(a * s + b))
        d = p - o
        w = max(p * (1.0 - p), 1.0e-9)
        {ga + d * s, gb + d, haa + w * s * s, hab + w * s, hbb + w}
      end)

    # Ridge for stability.
    haa = haa + 1.0e-6
    hbb = hbb + 1.0e-6
    det = haa * hbb - hab * hab

    if abs(det) < 1.0e-12 do
      {a, b}
    else
      da = (hbb * ga - hab * gb) / det
      db = (haa * gb - hab * ga) / det
      # Damping + step clamping keep steps bounded on hard data.
      step = 1.0 / (1.0 + iter * 0.05)
      a2 = a - step * clamp_step(da)
      b2 = b - step * clamp_step(db)

      if abs(da) < 1.0e-8 and abs(db) < 1.0e-8 do
        {a2, b2}
      else
        platt_newton(pairs, {a2, b2}, iter + 1, max_iter)
      end
    end
  end

  defp clamp_step(x), do: min(max(x, -10.0), 10.0)

  # Numerically safe logistic.
  defp logistic(z) when z > 500.0, do: 1.0
  defp logistic(z) when z < -500.0, do: 0.0
  defp logistic(z), do: 1.0 / (1.0 + :math.exp(-z))

  # -- Isotonic regression: pool adjacent violators --

  # Input sorted by score. Output: [{block_upper_score, block_value}]
  # with non-decreasing values.
  defp pava(sorted_pairs) do
    blocks =
      Enum.reduce(sorted_pairs, [], fn {s, o}, blocks ->
        merge_violators([%{upper: s, sum: o / 1.0, n: 1} | blocks])
      end)

    blocks
    |> Enum.reverse()
    |> Enum.map(fn b -> {b.upper, b.sum / b.n} end)
  end

  defp merge_violators([b1, b2 | rest]) do
    if b2.sum / b2.n > b1.sum / b1.n do
      merged = %{upper: b1.upper, sum: b2.sum + b1.sum, n: b2.n + b1.n}
      merge_violators([merged | rest])
    else
      [b1, b2 | rest]
    end
  end

  defp merge_violators(blocks), do: blocks

  defp normalize_pairs(pairs) do
    Enum.map(pairs, fn {s, o} -> {Models.clamp(s / 1.0), normalize_outcome(o)} end)
  end

  defp normalize_outcome(true), do: 1
  defp normalize_outcome(false), do: 0
  defp normalize_outcome(1), do: 1
  defp normalize_outcome(0), do: 0

  defp normalize_outcome(other),
    do: raise(ArgumentError, "outcome must be true/false or 1/0, got: #{inspect(other)}")
end
