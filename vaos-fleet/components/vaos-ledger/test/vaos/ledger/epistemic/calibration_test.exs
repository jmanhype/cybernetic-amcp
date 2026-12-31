defmodule Vaos.Ledger.Epistemic.CalibrationTest do
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.Calibration

  test "uncalibrated below the minimum sample threshold" do
    cal = Calibration.new() |> Calibration.record_many(for _ <- 1..19, do: {0.9, true})
    assert Calibration.count(cal) == 19
    assert {:uncalibrated, 0.9} = Calibration.calibrate(cal, 0.9)
    assert Calibration.brier_calibrated(cal) == nil
  end

  test "calibrated at the minimum sample threshold" do
    cal = Calibration.new() |> Calibration.record_many(for _ <- 1..20, do: {0.9, true})
    assert {:ok, p} = Calibration.calibrate(cal, 0.9)
    assert p > 0.5 and p <= 1.0
  end

  test "Platt scaling improves Brier on a systematically overconfident sample" do
    # Scores claim 0.95 but the event only happens half the time.
    pairs =
      Enum.flat_map(1..100, fn i -> [{0.95, rem(i, 2) == 0}] end)

    cal = Calibration.new() |> Calibration.record_many(pairs) |> Calibration.fit()
    raw = Calibration.brier(cal)
    calibrated = Calibration.brier_calibrated(cal)
    assert calibrated < raw
    assert {:ok, p} = Calibration.calibrate(cal, 0.95)
    assert p < 0.75
  end

  test "ECE is in [0, 1] and near 0 for a well-calibrated sample" do
    # deterministic well-calibrated set: score 0.5, half true
    pairs = for i <- 1..200, do: {0.5, rem(i, 2) == 0}
    ece = Calibration.ece(pairs)
    assert ece >= 0.0 and ece <= 1.0
    assert ece < 0.05
  end

  test "ECE is large for a badly miscalibrated sample" do
    pairs = for _ <- 1..100, do: {0.99, false}
    assert Calibration.ece(pairs) > 0.9
  end

  test "brier/1 basic properties" do
    assert Calibration.brier([]) == nil
    assert Calibration.brier([{1.0, true}, {0.0, false}]) == 0.0
    assert_in_delta Calibration.brier([{0.5, true}]), 0.25, 1.0e-9
  end

  test "isotonic path is exercised with >= 1,000 pairs and stays monotone" do
    pairs =
      for i <- 1..1_200 do
        score = rem(i * 37, 100) / 100
        # outcome probability rises with score
        {score, rem(i * 91, 100) / 100 < score}
      end

    cal = Calibration.new() |> Calibration.record_many(pairs) |> Calibration.fit()
    assert cal.fitted.type == :isotonic

    {:ok, lo} = Calibration.calibrate(cal, 0.1)
    {:ok, mid} = Calibration.calibrate(cal, 0.5)
    {:ok, hi} = Calibration.calibrate(cal, 0.9)
    assert lo <= mid and mid <= hi
    assert lo >= 0.0 and hi <= 1.0
  end

  test "record/3 rejects invalid outcomes and clamps scores" do
    assert_raise ArgumentError, fn -> Calibration.new() |> Calibration.record(0.5, :maybe) end
    cal = Calibration.new() |> Calibration.record(1.7, true)
    assert cal.pairs == [{1.0, 1}]
  end
end
