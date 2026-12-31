defmodule Vaos.Ledger.Research.LiteratureRecencyTest do
  use ExUnit.Case, async: true

  alias Vaos.Ledger.Research.Literature

  defp current_year, do: Date.utc_today().year

  defp paper(id, year) do
    %{
      paper_id: id,
      title: "Identical Title Words",
      authors: [],
      year: year,
      abstract: "identical abstract words",
      url: nil,
      citation_count: 0,
      source: :semantic_scholar
    }
  end

  describe "rank_papers recency (relative to current year)" do
    test "current-year paper outranks a much older identical paper" do
      cy = current_year()

      ranked =
        Literature.rank_papers([paper("old", cy - 30), paper("new", cy)], "identical title")

      assert hd(ranked).paper_id == "new"
    end

    test "semi-recent paper outranks an old identical paper" do
      cy = current_year()

      ranked =
        Literature.rank_papers([paper("old", cy - 30), paper("semi", cy - 7)], "identical title")

      assert hd(ranked).paper_id == "semi"
    end

    test "recency windows are configurable via opts" do
      cy = current_year()
      papers = [paper("old", cy - 30), paper("mid", cy - 12)]

      # Default windows (recent 5y, semi-recent 10y): neither gets a bonus,
      # so input order is preserved on the tie.
      assert hd(Literature.rank_papers(papers, "identical title")).paper_id == "old"

      # Wider windows: mid (12y ago) earns the full bonus, old (30y) the semi bonus.
      ranked =
        Literature.rank_papers(papers, "identical title", recent_years: 20, semi_recent_years: 40)

      assert hd(ranked).paper_id == "mid"
    end
  end

  describe "search_openalex publication floor" do
    test "floor defaults to 15 years before the current year" do
      test_pid = self()

      http_fn = fn _url, opts ->
        send(test_pid, {:params, Keyword.get(opts, :params)})
        {:ok, %{"results" => []}}
      end

      {:ok, []} = Literature.search_openalex("q", http_fn)
      assert_received {:params, params}
      filter = params |> Map.new() |> Map.fetch!("filter")
      assert filter =~ "from_publication_date:#{current_year() - 15}-01-01"
    end

    test "floor is configurable via :floor_years_ago" do
      test_pid = self()

      http_fn = fn _url, opts ->
        send(test_pid, {:params, Keyword.get(opts, :params)})
        {:ok, %{"results" => []}}
      end

      {:ok, []} = Literature.search_openalex("q", http_fn, floor_years_ago: 3)
      assert_received {:params, params}
      filter = params |> Map.new() |> Map.fetch!("filter")
      assert filter =~ "from_publication_date:#{current_year() - 3}-01-01"
    end
  end
end
