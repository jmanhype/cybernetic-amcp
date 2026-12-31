defmodule Vaos.Ledger.Research.FakeEmbeddingProvider do
  @behaviour Vaos.Ledger.Research.EmbeddingProvider

  # Deterministic, network-free fake. Dimensions count synonym groups:
  # [alpha|aleph, beta|beth, gamma]. "aleph"/"beth" are semantic matches
  # for "alpha"/"beta" with zero lexical overlap.
  @impl true
  def embed(texts, _opts) do
    {:ok,
     Enum.map(texts, fn text ->
       tokens =
         text
         |> String.downcase()
         |> String.replace(~r/[^a-z0-9\s]+/u, " ")
         |> String.split(~r/\s+/, trim: true)

       [
         Enum.count(tokens, &(&1 in ["alpha", "aleph"])),
         Enum.count(tokens, &(&1 in ["beta", "beth"])),
         Enum.count(tokens, &(&1 in ["gamma"]))
       ]
     end)}
  end

  @impl true
  def model_id(_opts), do: "fake-embed-1"

  @impl true
  def dimension(_opts), do: 3
end

defmodule Vaos.Ledger.Research.BrokenEmbeddingProvider do
  @behaviour Vaos.Ledger.Research.EmbeddingProvider

  @impl true
  def embed(_texts, _opts), do: {:error, :provider_down}

  @impl true
  def model_id(_opts), do: "broken-1"

  @impl true
  def dimension(_opts), do: 3
end

defmodule Vaos.Ledger.Research.LiteratureHybridTest do
  use ExUnit.Case, async: true

  alias Vaos.Ledger.Research.Literature

  defp paper(id, title, abstract, source \\ :semantic_scholar) do
    %{
      paper_id: id,
      title: title,
      authors: [],
      year: nil,
      abstract: abstract,
      url: nil,
      citation_count: 0,
      source: source
    }
  end

  # Lexical order for context "alpha beta": X (6) > Z (3) > Y (0).
  # Embedding order: Y (cos 1.0) > X (0.816) > Z (0.707).
  defp papers do
    [
      paper("Y", "Aleph beth", "completely different wording"),
      paper("Z", "Alpha", ""),
      paper("X", "Alpha beta gamma", "")
    ]
  end

  test "without a provider, ranking is purely lexical (unchanged behaviour)" do
    ranked = Literature.rank_papers(papers(), "alpha beta")
    assert Enum.map(ranked, & &1.paper_id) == ["X", "Z", "Y"]
  end

  test "with a provider, RRF fusion lets the semantic match overtake" do
    ranked =
      Literature.rank_papers(papers(), "alpha beta",
        embedding_provider: {Vaos.Ledger.Research.FakeEmbeddingProvider, []}
      )

    assert Enum.map(ranked, & &1.paper_id) == ["X", "Y", "Z"]
  end

  test "global admission threshold drops low-similarity papers" do
    ranked =
      Literature.rank_papers(papers(), "alpha beta",
        embedding_provider: {Vaos.Ledger.Research.FakeEmbeddingProvider, []},
        min_embedding_similarity: 0.9
      )

    assert Enum.map(ranked, & &1.paper_id) == ["Y"]
  end

  test "per-corpus admission thresholds apply per source" do
    mixed = [
      paper("Y", "Aleph beth", "completely different wording", :semantic_scholar),
      paper("X", "Alpha beta gamma", "", :openalex)
    ]

    ranked =
      Literature.rank_papers(mixed, "alpha beta",
        embedding_provider: {Vaos.Ledger.Research.FakeEmbeddingProvider, []},
        admission_thresholds: %{semantic_scholar: 0.9, openalex: 0.0}
      )

    # Y passes its corpus threshold (1.0 >= 0.9); X (0.816) passes openalex's 0.0.
    assert Enum.sort(Enum.map(ranked, & &1.paper_id)) == ["X", "Y"]

    ranked_strict =
      Literature.rank_papers(mixed, "alpha beta",
        embedding_provider: {Vaos.Ledger.Research.FakeEmbeddingProvider, []},
        admission_thresholds: %{openalex: 0.9}
      )

    # X (0.816 < 0.9) is now excluded by its corpus threshold.
    assert Enum.map(ranked_strict, & &1.paper_id) == ["Y"]
  end

  test "provider failure falls back to the lexical ranking" do
    ranked =
      Literature.rank_papers(papers(), "alpha beta",
        embedding_provider: {Vaos.Ledger.Research.BrokenEmbeddingProvider, []}
      )

    assert Enum.map(ranked, & &1.paper_id) == ["X", "Z", "Y"]
  end
end
