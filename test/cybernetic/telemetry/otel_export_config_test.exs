defmodule Cybernetic.Telemetry.OTELExportConfigTest do
  @moduledoc """
  Track F, part 2: trace export is endpoint-driven.
  The test environment configures no OTLP endpoint
  (`traces_exporter: :none`, config/test.exs and the
  test branch of config/runtime.exs), so export must
  report itself off — the same reading a production
  boot without OTEL_EXPORTER_OTLP_ENDPOINT gets —
  while `setup/0` still succeeds: boot never depends
  on a collector existing.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Telemetry.OTEL

  test "export_configured?/0 is false when no exporter is configured" do
    assert Application.get_env(:opentelemetry, :traces_exporter) == :none
    assert OTEL.export_configured?() == false
  end

  test "setup/0 succeeds with export off" do
    assert :ok = OTEL.setup()
  end
end
