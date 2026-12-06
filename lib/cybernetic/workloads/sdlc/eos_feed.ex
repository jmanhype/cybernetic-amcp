defmodule Cybernetic.Workloads.SDLC.EOSFeed do
  @moduledoc """
  Feed composition for EOS-carrying repos (post-build
  directive 2): the SDLC node's E1 is its target repo's
  own environment, and when that repo carries an EOS
  board, the board is part of the environment — the
  ready queue (`epic.py ready`), the stale-evidence
  scan (`epic.py stale`), and the Owner Inbox
  (`_eos/OWNER_INBOX.md`) are things ChildS4's scan
  should see alongside the GitHub queue.

  `wrap/3` composes a base feed (in production,
  `Cybernetic.Workloads.SDLC.GitHubFeed`) with the
  board:

  - **No board, no change.** If the repo has no
    `eos/epic.py`, the base snapshot passes through
    untouched — the honest degradation for non-EOS
    repos, byte for byte the pre-adapter behavior.
  - **Ready cards join the queue.** A ready card whose
    title references a GitHub issue (`[issue-4]`) is
    attached to that item (`:eos_card`, `:eos_epic`) —
    the link the coder's claim-before-edit keys on. A
    ready card with no matching issue becomes a queue
    item of its own (`eos-<card_id>`), triaged like any
    other item. Demand is recomputed over the merged
    items, because ChildS4 reads demand and only
    demand: board work is real local demand.
  - **Board state rides the snapshot.** The `:eos` key
    carries the ready card ids, the stale scan, and the
    inbox state for the workload's audit record. A
    failed board read degrades to an `{:error, _}`
    slice inside `:eos` — recorded, never fabricated,
    and never allowed to darken the base feed: the
    GitHub queue is still the queue.
  """

  alias Cybernetic.Workloads.SDLC.EOS

  @doc """
  Wrap `base_feed` (a 0-arity feed fun) with the EOS
  board at `repo_path`. Options: `:epic` (required —
  the repo-relative epic folder whose board feeds the
  node) and `:eos_opts` (passed to the EOS client —
  the runner seam for tests).
  """
  @spec wrap((-> {:ok, map()} | {:error, term()}), Path.t(), keyword()) ::
          (-> {:ok, map()} | {:error, term()})
  def wrap(base_feed, repo_path, opts)
      when is_function(base_feed, 0) and is_binary(repo_path) do
    epic = Keyword.fetch!(opts, :epic)
    eos_opts = Keyword.get(opts, :eos_opts, [])

    fn ->
      case base_feed.() do
        {:ok, snapshot} -> enrich(snapshot, repo_path, epic, eos_opts)
        other -> other
      end
    end
  end

  defp enrich(snapshot, repo_path, epic, eos_opts) do
    if EOS.available?(repo_path) do
      {:ok, merge_board(snapshot, repo_path, epic, eos_opts)}
    else
      {:ok, snapshot}
    end
  end

  defp merge_board(snapshot, repo_path, epic, eos_opts) do
    ready = EOS.ready(repo_path, epic, eos_opts)
    stale = EOS.stale(repo_path, eos_opts)
    inbox = EOS.inbox(repo_path, epic)

    items = merge_items(snapshot.items || [], ready, epic)

    snapshot
    |> Map.put(:items, items)
    |> Map.put(:demand, length(items))
    |> Map.put(:eos, %{
      epic: epic,
      ready: ready_slice(ready),
      stale: stale_slice(stale),
      inbox: inbox_slice(inbox)
    })
  end

  # Attach ready cards to the items they reference;
  # unreferenced ready cards join as items of their own.
  defp merge_items(items, {:ok, cards}, epic) do
    Enum.reduce(cards, items, fn card, items -> merge_card(items, card, epic) end)
  end

  defp merge_items(items, {:error, _reason}, _epic), do: items

  defp merge_card(items, card, epic) do
    case issue_ref(card.title) do
      nil -> items ++ [board_item(card, epic)]
      item_id -> Enum.map(items, &attach_card(&1, item_id, card, epic))
    end
  end

  defp board_item(card, epic) do
    %{
      id: "eos-#{card.id}",
      kind: :issue,
      number: nil,
      title: card.title,
      labels: [],
      age_days: 0,
      eos_card: card.id,
      eos_epic: epic
    }
  end

  defp attach_card(item, item_id, card, epic) do
    if item[:id] == item_id do
      item |> Map.put(:eos_card, card.id) |> Map.put(:eos_epic, epic)
    else
      item
    end
  end

  # The card↔issue link convention: the card title
  # names its GitHub issue as `[issue-<n>]` (or bare
  # `issue-<n>`), the same id shape the feeds use.
  defp issue_ref(title) when is_binary(title) do
    case Regex.run(~r/issue-(\d+)/, title) do
      [_, number] -> "issue-#{number}"
      _ -> nil
    end
  end

  defp issue_ref(_other), do: nil

  defp ready_slice({:ok, cards}), do: %{cards: Enum.map(cards, & &1.id)}
  defp ready_slice({:error, reason}), do: %{error: inspect(reason)}

  defp stale_slice({:ok, stale}), do: %{count: stale.count, items: stale.items}
  defp stale_slice({:error, reason}), do: %{error: inspect(reason)}

  defp inbox_slice({:ok, inbox}) do
    %{present: inbox.present, pending: inbox.pending}
  end

  defp inbox_slice({:error, reason}), do: %{error: inspect(reason)}
end
