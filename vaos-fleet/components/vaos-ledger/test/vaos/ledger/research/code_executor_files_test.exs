defmodule Vaos.Ledger.Research.CodeExecutorFilesTest do
  use ExUnit.Case, async: true

  alias Vaos.Ledger.Research.CodeExecutor

  setup do
    dir =
      Path.join(System.tmp_dir!(), "ce_files_#{:rand.uniform(999_999)}")

    File.mkdir_p!(Path.join(dir, "sub"))
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  test "pre-existing files are not reported as generated", %{dir: dir} do
    File.write!(Path.join(dir, "old.csv"), "a,b\n")
    File.write!(Path.join(dir, "sub/old.png"), "png")

    code_fn = fn _code, _opts -> {:ok, %{stdout: "ok", stderr: ""}} end

    {:ok, result} = CodeExecutor.execute("code", code_fn, work_dir: dir)
    assert result.generated_files == []
  end

  test "newly created files are reported", %{dir: dir} do
    File.write!(Path.join(dir, "old.csv"), "a,b\n")
    new_file = Path.join(dir, "new.json")

    code_fn = fn _code, _opts ->
      File.write!(new_file, "{}")
      {:ok, %{stdout: "ok", stderr: ""}}
    end

    {:ok, result} = CodeExecutor.execute("code", code_fn, work_dir: dir)
    assert result.generated_files == [new_file]
  end

  test "modified files are reported", %{dir: dir} do
    target = Path.join(dir, "data.csv")
    File.write!(target, "before")

    code_fn = fn _code, _opts ->
      File.write!(target, "after - changed contents")
      {:ok, %{stdout: "ok", stderr: ""}}
    end

    {:ok, result} = CodeExecutor.execute("code", code_fn, work_dir: dir)
    assert result.generated_files == [target]
  end

  test "files with non-artifact extensions are still ignored", %{dir: dir} do
    txt = Path.join(dir, "notes.txt")

    code_fn = fn _code, _opts ->
      File.write!(txt, "hi")
      {:ok, %{stdout: "ok", stderr: ""}}
    end

    {:ok, result} = CodeExecutor.execute("code", code_fn, work_dir: dir)
    assert result.generated_files == []
  end
end
