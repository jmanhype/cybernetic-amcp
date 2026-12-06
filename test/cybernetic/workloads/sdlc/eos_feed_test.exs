defmodule Cybernetic.Workloads.SDLC.EOSFeedTest do
  @moduledoc """
  The EOS feed composition (post-build directive 2):
  for EOS-carrying repos the board joins the node's E1
  — ready cards attach to the GitHub items they name
  (or join the queue themselves), board state rides
  the snapshot's `:eos` key, and demand is recomputed
  over the merged queue. For repos without a board the
  snapshot passes through untouched.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Workloads.SDLC.EOSFeed

  defp tmp_repo(with_board: board?) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "eos_feed_test_#{suffix}")
    File.mkdir_p!(dir)

    if board? do
      File.mkdir_p!(Path.join(dir, "eos"))
      File.write!(Path.join([dir, "eos", "epic.py"]), "# stub\n")
    end

    dir
  end

  defp base_feed(items) do
    fn -> {:ok, %{demand: length(items), quota_headroom: 0.9, items: items}} end
  end

  defp github_items do
    [
      %{id: "issue-4", kind: :issue, number: 4, age_days: 1, labels: ["bug"]},
      %{id: "issue-9", kind: :issue, number: 9, age_days: 3, labels: []}
    ]
  end

  defp board_runner do
    fn _executable, argv, _cd ->
      cond do
        "ready" in argv ->
          {Jason.encode!(%{
             "cards" => [
               %{
                 "id" => "S1-01",
                 "title" => "Fix clamp [issue-4]",
                 "lane" => nil,
                 "stream" => nil,
                 "priority" => 1
               },
               %{
                 "id" => "S1-02",
                 "title" => "Board-only chore",
                 "lane" => nil,
                 "stream" => nil,
                 "priority" => nil
               }
             ]
           }), 0}

        "stale" in argv ->
          {Jason.encode!(%{"count" => 0, "items" => []}), 0}

        true ->
          {"", 0}
      end
    end
  end

  test "without a board the snapshot passes through byte-for-byte" do
    repo = tmp_repo(with_board: false)
    feed = EOSFeed.wrap(base_feed(github_items()), repo, epic: "specs/EPIC_001_SDL")

    assert {:ok, snapshot} = feed.()
    assert snapshot == %{demand: 2, quota_headroom: 0.9, items: github_items()}
    refute Map.has_key?(snapshot, :eos)
  end

  test "ready cards attach to their issues; unreferenced cards join the queue; demand is recomputed" do
    repo = tmp_repo(with_board: true)

    feed =
      EOSFeed.wrap(base_feed(github_items()), repo,
        epic: "specs/EPIC_001_SDL",
        eos_opts: [runner: board_runner()]
      )

    assert {:ok, snapshot} = feed.()

    issue4 = Enum.find(snapshot.items, &(&1.id == "issue-4"))
    assert issue4.eos_card == "S1-01"
    assert issue4.eos_epic == "specs/EPIC_001_SDL"

    board_item = Enum.find(snapshot.items, &(&1.id == "eos-S1-02"))
    assert board_item.eos_card == "S1-02"
    assert board_item.title == "Board-only chore"

    # 2 GitHub items + 1 board-only card; the attached
    # card is not double-counted.
    assert snapshot.demand == 3
    assert length(snapshot.items) == 3

    assert snapshot.eos.epic == "specs/EPIC_001_SDL"
    assert snapshot.eos.ready == %{cards: ["S1-01", "S1-02"]}
    assert snapshot.eos.stale == %{count: 0, items: []}
    assert snapshot.eos.inbox == %{present: false, pending: 0}
  end

  test "a failing board read degrades to an error slice; the base queue survives" do
    repo = tmp_repo(with_board: true)

    failing = fn _executable, _argv, _cd -> {"board exploded", 1} end

    feed =
      EOSFeed.wrap(base_feed(github_items()), repo,
        epic: "specs/EPIC_001_SDL",
        eos_opts: [runner: failing]
      )

    assert {:ok, snapshot} = feed.()
    assert snapshot.demand == 2
    assert snapshot.items == github_items()
    assert %{error: _} = snapshot.eos.ready
    assert %{error: _} = snapshot.eos.stale
  end

  test "a base feed error passes through untouched" do
    repo = tmp_repo(with_board: true)
    feed = EOSFeed.wrap(fn -> {:error, :github_down} end, repo, epic: "specs/EPIC_001_SDL")
    assert {:error, :github_down} = feed.()
  end
end
