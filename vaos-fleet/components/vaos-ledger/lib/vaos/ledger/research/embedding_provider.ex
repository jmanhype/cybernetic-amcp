defmodule Vaos.Ledger.Research.EmbeddingProvider do
  @moduledoc """
  Behaviour for semantic embedding providers (item #26).

  A host application implements this behaviour to give the literature
  ranking a semantic signal. Implementations must be deterministic for a
  given (model, text) pair and must return exactly one vector per input
  text, in order, each of length `dimension/1`.

  Model identity matters: vectors from different models (or different
  dimensions) are NOT comparable. Hosts should version their stored vectors
  by `model_id/1` and `dimension/1` and re-embed when either changes.

  ## Future work

  An optional Bumblebee-based local adapter is planned as a SEPARATE
  package (it would pull in Bumblebee/Nx/EXLA dependencies); it is
  deliberately not part of this library, which stays dependency-light and
  callback-driven. Hosts that want local embeddings today can implement
  this behaviour in their own application using any model stack.
  """

  @callback embed(texts :: [String.t()], opts :: keyword()) ::
              {:ok, [[number()]]} | {:error, term()}

  @callback model_id(opts :: keyword()) :: String.t()

  @callback dimension(opts :: keyword()) :: pos_integer()
end
