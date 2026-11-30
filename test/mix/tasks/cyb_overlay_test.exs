defmodule Mix.Tasks.Cyb.OverlayTest do
  use ExUnit.Case
  import ExUnit.CaptureIO

  @static_data %{
    "traces" => [
      %{
        "functions" => [
          %{
            "module" => "Elixir.TestModule",
            "function" => "public_func",
            "arity" => 1,
            "file" => "lib/test.ex",
            "line" => 10,
            "type" => "public"
          },
          %{
            "module" => "Elixir.TestModule",
            "function" => "unused_func",
            "arity" => 0,
            "file" => "lib/test.ex",
            "line" => 15,
            "type" => "public"
          }
        ]
      }
    ],
    "orphan_functions" => []
  }

  @dynamic_data %{
    "traces" => [
      %{
        "trace_id" => "test123",
        "spans" => [
          %{
            "module" => "Elixir.TestModule",
            "function" => "public_func",
            "arity" => 1,
            "file" => "lib/test.ex",
            "line" => 10,
            "timestamp" => 1_234_567_890,
            "duration_us" => 100
          },
          %{
            "module" => "Elixir.DynamicModule",
            "function" => "dynamic_func",
            "arity" => 2,
            "file" => "lib/dynamic.ex",
            "line" => 5,
            "timestamp" => 1_234_567_891,
            "duration_us" => 50
          }
        ]
      }
    ]
  }

  describe "run/1" do
    setup do
      # Create temporary files with test data
      static_path = System.tmp_dir!() |> Path.join("test_static.json")
      dynamic_path = System.tmp_dir!() |> Path.join("test_dynamic.json")

      File.write!(static_path, Jason.encode!(@static_data))
      File.write!(dynamic_path, Jason.encode!(@dynamic_data))

      on_exit(fn ->
        File.rm(static_path)
        File.rm(dynamic_path)
      end)

      {:ok, static_path: static_path, dynamic_path: dynamic_path}
    end

    test "runs successfully with default options", context do
      output =
        capture_io(fn ->
          Mix.Tasks.Cyb.Overlay.run(
            ~w(--static=#{context.static_path} --dynamic=#{context.dynamic_path})
          )
        end)

      # The default output is the JSON analysis of the fixtures:
      # the statically-known unused_func/0 is never traced (dead
      # code), DynamicModule.dynamic_func/2 is traced but unknown
      # to the static data (ghost path), TestModule sits at 50%.
      assert {:ok, data} = Jason.decode(output)
      assert data["summary"]["dead_code_count"] == 1
      assert data["summary"]["ghost_path_count"] == 1
      assert data["summary"]["modules_analyzed"] == 1
      assert data["summary"]["avg_coverage_pct"] == 50.0

      assert [%{"module" => "Elixir.TestModule", "function" => "unused_func", "arity" => 0}] =
               data["dead_code"]

      assert [%{"module" => "Elixir.DynamicModule", "function" => "dynamic_func", "arity" => 2}] =
               data["ghost_paths"]
    end

    test "parses command line arguments", context do
      output =
        capture_io(fn ->
          Mix.Tasks.Cyb.Overlay.run(
            ~w(--static=#{context.static_path} --dynamic=#{context.dynamic_path} --format=json)
          )
        end)

      # Should output valid JSON
      assert {:ok, _data} = Jason.decode(output)
    end

    test "handles custom input files", context do
      # A different fixture pair under different paths: the output
      # must reflect THIS data, not the setup fixtures.
      custom_static = %{
        "traces" => [
          %{
            "functions" => [
              %{
                "module" => "Elixir.OtherModule",
                "function" => "used_func",
                "arity" => 0,
                "file" => "lib/other.ex",
                "line" => 3,
                "type" => "public"
              },
              %{
                "module" => "Elixir.OtherModule",
                "function" => "custom_dead",
                "arity" => 2,
                "file" => "lib/other.ex",
                "line" => 9,
                "type" => "public"
              }
            ]
          }
        ],
        "orphan_functions" => []
      }

      custom_dynamic = %{
        "traces" => [
          %{
            "trace_id" => "custom123",
            "spans" => [
              %{
                "module" => "Elixir.OtherModule",
                "function" => "used_func",
                "arity" => 0,
                "file" => "lib/other.ex",
                "line" => 3,
                "timestamp" => 1_234_567_890,
                "duration_us" => 42
              }
            ]
          }
        ]
      }

      static_path = System.tmp_dir!() |> Path.join("custom_static.json")
      dynamic_path = System.tmp_dir!() |> Path.join("custom_dynamic.json")
      File.write!(static_path, Jason.encode!(custom_static))
      File.write!(dynamic_path, Jason.encode!(custom_dynamic))

      on_exit(fn ->
        File.rm(static_path)
        File.rm(dynamic_path)
      end)

      output =
        capture_io(fn ->
          Mix.Tasks.Cyb.Overlay.run(~w(--static=#{static_path} --dynamic=#{dynamic_path}))
        end)

      assert {:ok, data} = Jason.decode(output)

      assert [%{"module" => "Elixir.OtherModule", "function" => "custom_dead", "arity" => 2}] =
               data["dead_code"]

      assert data["summary"]["dead_code_count"] == 1
    end

    test "handles custom thresholds", context do
      # TestModule's coverage is 50.0%: with the default thresholds
      # (hot 75 / cold 25) it is neither hot nor cold. A hot
      # threshold of 40 must flip it to a hot module.
      output =
        capture_io(fn ->
          Mix.Tasks.Cyb.Overlay.run(
            ~w(--static=#{context.static_path} --dynamic=#{context.dynamic_path} --format=json --hot-threshold=40 --cold-threshold=20)
          )
        end)

      assert {:ok, data} = Jason.decode(output)

      assert [%{"module" => "Elixir.TestModule", "coverage_pct" => 50.0} = coverage] =
               data["module_coverage"]

      assert coverage["hot_path"] == true
      assert coverage["cold_path"] == false
      assert data["summary"]["hot_module_count"] == 1
      assert data["summary"]["cold_module_count"] == 0
    end

    test "generates valid JSON output", context do
      output =
        capture_io(fn ->
          Mix.Tasks.Cyb.Overlay.run(
            ~w(--static=#{context.static_path} --dynamic=#{context.dynamic_path} --format=json)
          )
        end)

      assert {:ok, data} = Jason.decode(output)
      assert Map.has_key?(data, "summary")
      assert Map.has_key?(data, "dead_code")
      assert Map.has_key?(data, "ghost_paths")
      assert Map.has_key?(data, "module_coverage")
    end

    test "writes to specified file", context do
      output_path = System.tmp_dir!() |> Path.join("overlay_output.json")

      capture_io(fn ->
        Mix.Tasks.Cyb.Overlay.run(
          ~w(--static=#{context.static_path} --dynamic=#{context.dynamic_path} --output=#{output_path})
        )
      end)

      assert File.exists?(output_path)

      {:ok, content} = File.read(output_path)
      assert {:ok, _data} = Jason.decode(content)

      File.rm!(output_path)
    end

    test "raises error for unknown format", context do
      assert_raise Mix.Error, ~r/Unknown format/, fn ->
        capture_io(fn ->
          Mix.Tasks.Cyb.Overlay.run(
            ~w(--static=#{context.static_path} --dynamic=#{context.dynamic_path} --format=xml)
          )
        end)
      end
    end
  end
end
