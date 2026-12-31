# Host contract

`vaos_ledger` is a library, not a service. Everything that touches
the outside world is a callback the host supplies; this document is
the contract those callbacks must satisfy. A host that does not meet
the sandbox requirements below must not run generated code through
the research pipeline at all.

## Callbacks

All callbacks are plain functions passed as options; the library
never reads provider configuration or API keys from the environment.

| Callback | Signature | Used by |
|---|---|---|
| `llm_fn` | `(prompt :: String.t() -> {:ok, String.t()} \| {:error, term()})` | Pipeline stages, Scorer (optional), Literature synthesis |
| `http_fn` | `(url :: String.t(), opts :: keyword() -> {:ok, map()} \| {:error, term()})` | Literature search (Semantic Scholar, OpenAlex) |
| `code_fn` | `(code :: String.t(), opts :: keyword() -> {:ok, %{stdout: String.t(), stderr: String.t()}} \| {:error, term()})` | CodeExecutor, ML Runner |
| `fix_fn` | same shape as `llm_fn`; repairs failing code between retries | CodeExecutor retry loop |
| `adversary_fn` | same signature as `llm_fn` | Grounding interrogation (layer 5) |
| `validate_fn` | `(result :: map(), score :: float() -> adjusted_score :: float())` | Scorer (layer 4) |
| embedding provider | a module implementing `Vaos.Ledger.Research.EmbeddingProvider` | Literature hybrid ranking (optional) |

Rules:

* Return `{:error, term()}` on failure; do not raise. (The library
  also contains raising callbacks — CodeExecutor runs `code_fn` in a
  monitored, unlinked task since item 20 — but a contract-abiding
  host does not rely on that.)
* `adversary_fn` **must not** be the same model instance, with the
  same system prompt, that generated the code under review. Use a
  different model, a different provider, or at minimum a dedicated
  adversarial system prompt. Self-review defeats layer 5.
* `code_fn` receives arbitrary, model-generated code. See below.

## Sandbox requirements (layer 6 of the defense)

The host **MUST** execute `code_fn` code in an air-gapped sandbox:

* **Network**: no outbound connections (network namespace with no
  route, or equivalent firewall DROP).
* **Filesystem**: read-only root; writable only inside an ephemeral
  per-run work directory. No access to the ledger store, eval
  suites, or any pipeline state files.
* **Processes**: no subprocess spawning (seccomp or equivalent);
  the whole process tree is killed when the run ends.
* **Time**: a hard deadline; CodeExecutor enforces `timeout_ms` on
  its side, and the sandbox must enforce its own as backstop.
* **Resources**: memory/CPU limits appropriate to the host; the
  library's `Vaos.Ledger.Research.Executor.Policy` (timeout,
  max output bytes, `network: :deny`) is the typed form of this
  contract inside the library, and `SandboxedExecutor` fails closed
  (`{:error, :policy_not_configured}`) when no policy is given.

Grounding's deterministic cheat detection catches code that *tries*
to escape (`import requests`, `os.system`, traversal, `eval`). It is
a filter, not the boundary. The sandbox is the boundary.

## Application configuration

| Key | Meaning |
|---|---|
| `:ledger_path` | Store path for the auto-started ledger (default `"ledger.json"`; `.db`/`.sqlite` select the SQLite store) |
| `:skip_ledger_start` | When `true`, the application starts its supervisor without the ledger child (used by the test suite; hosts embedding the library under their own supervision should set it and start `Vaos.Ledger.Epistemic.Ledger` themselves) |

## Naming and instances

The default ledger registers as `Vaos.Ledger.Epistemic.Ledger`.
Hosts running several ledgers pass `name:` to
`Vaos.Ledger.Epistemic.Ledger.start_link/1` and thread that server
reference through every call — Policy and Controller take the server
explicitly and never fall back to the default name (item 9). Policy
must never be invoked from inside the Ledger process itself; it
calls back into the ledger and would deadlock.
