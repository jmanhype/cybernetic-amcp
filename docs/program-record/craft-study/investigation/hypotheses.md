# Hypotheses

## hyp_1 (Testing)

Cybernetic.VSM.System5.SOPEngine.handle_info({:s4_suggestions, …}) calls its own public create/1, which is GenServer.call(__MODULE__, …); a server calling itself blocks until the default 5 s timeout and then exits. Static reading only — never run.

Prediction: If an {:s4_suggestions, %{sop_suggestions: [_ | _]}} message were delivered to SOPEngine with a non-empty list, the process would block in handle_info for ~5 s, then crash with a timeout exit; with an empty list Enum.each does nothing and no self-call occurs.

Supporting: ev_d799dc296a9e2eb725536f0128b554955f2fb33c478731e65b9e6db3934cbf5e, ev_a8ed8699975b684c0c24ca09102c8c45bc18f3a9dd2dccd3049767dae9109b5f

## hyp_2 (Refuted)

H1: cache.ex is a GenServer wrapping ContextGraph.put_triple/query (i.e. a front-end to the CRDT store).

Prediction: Cache.get would call ContextGraph.query on miss, and put_triple would call ContextGraph.put_triple.

Contradicting: ev_2d29b7543eab427ab69d3d3ad2983ac0d060c01d78abdc7d9c90fc8a7148c3a9, ev_637df865922e3eb989eede742eeaa36fff43c00043aaa9e2b2df7944eab14190

- Refuted: cache.ex is a standalone LRU+TTL key/value GenServer with no reference to Graph or ContextGraph.
## hyp_3 (Refuted)

H2: graph_queries.ex is the in-scope driver of Graph.merge/get_state (the only thing that would make Graph "distributed").

Prediction: GraphQueries would call Graph.merge/1 or Graph.get_state/0 somewhere. Refuted: the only Graph functions called are get_node, get_edge, get_all_nodes, get_outgoing_edges, get_incoming_neighbors, get_outgoing_neighbors, get_all_neighbors — all read-only local ETS reads.

Contradicting: ev_1667c0f510628d9daf1727922b214d560ccf064b15706ebbfe08bffb19e5d439, ev_ff7f37e3d6a70f900fc1421f87cbb4309798f9364f10188251a859db1aedb924, ev_ffddcee0996036a8cedf505b3805d1b3901e28fd39419e9c25d8171f7e940030

- Refuted: GraphQueries only performs read-only local ETS reads via Graph; never merge/get_state.
## hyp_4 (Refuted)

H3: server.ex registers tools via a real Hermes.Server / MCP SDK.

Prediction: `use Hermes.Server` would be live. Refuted: it is commented out; a hand-written init/handle_tool compatibility layer exists, and nothing in scope calls Server.init or Server.handle_tool.

Contradicting: ev_3876c7f73c495952d6cfc7054e7d0a42b201afff3b4fe123c033aa5a624e1324

- Refuted: `use Hermes.Server` is commented out ("Uncomment when Hermes.Server is available"); hand-written compatibility layer with hard-coded VSM results.
## hyp_5 (Supported)

H4: handler.ex dispatches tool calls to in-scope modules via the Registry (real routing), not to stubs.

Prediction: process/1 would call Registry.invoke_tool/list_tools. Supported: it does — but the result of a tool_request is always `{:ok, invocation_id}`, never the tool's result (Registry.invoke_tool is async), so the "tool_response" carries an invocation id, not a result.

Supporting: ev_d6a617ecbdbdb40d4402e748e9e324a9ec65012f36283419de1d0c4c04206664

- Supported with a caveat: Handler routes to Registry.invoke_tool/list_tools, but invoke_tool replies {:ok, invocation_id} (async Task), so the tool_response never contains a tool result.
## hyp_6 (Refuted)

H5: hermes_client.ex is a real HTTP/SSE MCP client.

Prediction: Would contain HTTPoison/Req/Finch/:httpc or Hermes client calls, connection state, JSON-RPC framing. Refuted: no Hermes.* reference, fixed returns, call_tool → {:error, :not_implemented}, start_link returns self().

Contradicting: ev_ecd269546653a87966cbaddbf7a6081842245bcc5f47af2be45356789d3bdf76

- Refuted: fixed returns (:pong, empty tools, {:error, :not_implemented}); start_link returns self(); no Hermes reference; comment "Basic MCP client functions that tests expect".
## hyp_7 (Supported)

H1: The default provider is Providers.Null (application.ex child 22), so the default LLMBridge path is a stub (returns "noop summary").

Prediction: Null.analyze_episode returns {:ok, %{summary: "noop summary...", recommendations: [], sop_suggestions: []}}; LLMBridge therefore never sends to SOPEngine by default (empty sop_suggestions).

Supporting: ev_25966e56f2c358522b4266f133842bfb397b33e2e523183fe404be8b7c947bdc, ev_06f2c1754f7e20c000bbf9ff597a6c73d714bb530349ce986d74a2e07c5ef457

- Confirmed: application.ex starts LLMBridge with provider: Providers.Null (fnd_7 child 22); Null.analyze_episode returns {:ok, %{summary: "noop summary...", recommendations: [], sop_suggestions: []}} (ev_06f2c175). LLMBridge itself (ev_3c968f46) delegates to @provider.analyze_episode and forwards sop_suggestions to SOPEngine; with Null nothing is forwarded. Note LLMBridge is a separate path from Service/Router (Service starts real providers by default).
## hyp_8 (Supported)

H3: S4 router.ex / pipeline steps are rule-based (keyword/regex/capability scoring), not LLM-driven; the planner in capabilities/ is template/graph-based.

Prediction: router.ex contains a scoring function over capabilities() maps (modes/strengths) or keyword matching on episode.kind; no LLM call in routing.

- Confirmed for routing: Router.route uses a static kind→chain table (ev_03ba8498); Service uses detect_task_type kind/substring table + @provider_rules + breaker-health sort (ev_59a250ec); Pipeline.Steps.Router maps every kind/op to :anthropic (ev_cf98034c). No LLM call anywhere in routing. Planner half still pending (capabilities/).
- Planner confirmed: Planner.Collaboration is a contribution-collection/merge coordinator (request → contributions → priority-sorted flat_map of submitted steps); it performs no decomposition, no capability lookup and no LLM call (ev_af4a1389, ev_d4bded2f). Whether any other module calls request_plan is unknown (supervisor.ex / handoff.ex / llm_cdn.ex / mcp_router.ex still to read).
## hyp_9 (Supported)

H2: Embeddings/HNSW are name-only or linear-scan: providers Null/Anthropic return {:error, :embeddings_not_supported}; OpenAI/Ollama/Together implement embed/2 via HTTP but no HNSW index library is referenced in scope.

Prediction: capabilities/registry.ex and planner/ use keyword/manifest matching; any 'embedding' mention is a function stub or external service, not an in-process HNSW index.

Supporting: ev_06f2c1754f7e20c000bbf9ff597a6c73d714bb530349ce986d74a2e07c5ef457, ev_c1a410f85f1342a5bcb4d12b46f6c6a12cd3be46e63577f4420021b8f5f54d96, ev_4d34cf3cd466429d517302620146faf5f9d2d941494d2dc7032904d5d2fcdc0f

- Confirmed in Registry: generate_embedding is a SHA-256-derived 16-float pseudo-vector (ev_1376da19), discovery is a linear cosine scan over an in-memory map with keyword fallback (ev_e3a97634, ev_d1b3c5df); no index structure at all. Providers: Null/Anthropic/ReqLLMProvider return not-supported/not_implemented for embed (ev_06f2c175, ev_c1a410f8, ev_c759f68e); OpenAI/Ollama/Together implement embed via HTTP (ev_f365879a, ev_b2a59dfc, ev_f3c6b969) but nothing in scope calls them. Still to check: llm_cdn/mcp_router/collaboration/handoff for 'hnsw'/'embedding'.
## hyp_10 (Supported)

Each of the three headless-CMS connectors (Sanity, Strapi, Contentful) is a read-only but genuine HTTP API integration: every public callback issues a real `Req.get` against the vendor's documented endpoint, so "stub" is the wrong label; none implements create/update/delete against the CMS, so none is "full".

Prediction: If the claim is true, a byte search of each file for TODO/FIXME/placeholder/stub/simulate/not implemented will return zero matches, and a search for the HTTP verbs or write endpoints (POST, PUT, DELETE, /entries, /data/query, /api/) will show only GET reads; the behaviour's @moduledoc in connector.ex will claim "bidirectional operations" while no connector defines a create/update/publish callback.

Supporting: ev_b3606fb3c274e5823bbfd2f81546653480cf72e4f318f14f6f37a32e49b3c991, ev_f3c0aab9d7ce5fc2b1ac693c1a7e965a2b5e0f00f06ce969e7f6f6691a4b130b, ev_adccc1bef2d60caf93af116c3f65597d33fb6b4210bf9f8589c2bceeac447a2c, ev_678863ee37c33c80977fb2e3079c2eb6b4883917cc550306689ca32fcb3039f3, ev_83ce8b9f1de0e08772d62941c1ccf25ae5658ffa3c358f10da213280638824d8, ev_de6a925924fb5733f12cc4edd4b041d334b9d1d0be942e1ab39647a44dcc7737, ev_882017b59aa8219c2f336f2a18687476e78319517a2386ef6d486b593c48de1f, ev_de654dd4812e9687fd46cdf0d032b6c7284a641eb354f379d5936902e8cbcf2a, ev_084337d2ba8543817795dc846056baeebf4ba7a75adc26c255843893985e7ae3, ev_08f027578e7ad7902808a776491a1152e91c7a7b06bca91b334e3b8b089f12d7, ev_f55330649b6f4883428bc08a953ec944dc2649b7b54f64febba3883dbebb6610, ev_19aab261ac7d1cbdb66feb89180ff0272fe6c73714356b783ba6580e780ec298, ev_8c26383849b1305d123af2b95027a36a538f8179236126acfcc7d186cc88d272, ev_3a09111e068a87320f7980a451ce982fc33f73770feb2295b3e7527df8fdb3a2, ev_d66ec4f930cdb3eede4be6b56ed456cac276722123c3781ad5531b47cd095bd5, ev_ff842d644d3a30a57b006963887f2704d68c3592b9b50aa55188e30af5d42f8b, ev_57d0feb600cd3f0ec503057f0b38ae20df4f9d78299b07bc370249603e1d0731, ev_0ac13fa4c1ee2d0bc94a34b04cfb3117f05819b8ebe073316cb8dd581d89c53e, ev_4cc9ae1f26070ce6fd0cbf98e6c275a5d30de7faa5ff70aab6e2f576ac493955, ev_083fffa90d1afd62d7bebd969f70f92a9e131246c5a73b0efb61f63fc1942070

- Prediction held: zero matches for TODO/FIXME/placeholder/stub/simulate (and the regex-OR byte pattern) in all three files; exactly three `Req.` call sites per file and zero Req.post/put/delete/request; connector.ex @moduledoc claims "bidirectional operations" and lists Contentful as "(GraphQL)" though contentful.ex has zero "GraphQL" hits and uses REST CDA; no connector defines create/update/delete. supervisor.ex list_connectors/0 returns only WordPress and GoogleDrive, and its moduledoc names only those two — the three headless-CMS connectors are not registered there.
## hyp_11 (Supported)

The "HNSW capability index" the question refers to is not in lib/cybernetic/capabilities/ at all; it lives in another subtree (prior unknown unk_9454ec4b mentions `Cybernetic.Intelligence.HNSW.Index`, outside this scope), and within capabilities/ the only "index" is the registry's in-memory map + brute-force cosine scan.

Prediction: supervisor.ex starts only Registry (and maybe MCPRouter/LLMCDN); no Index child; no HNSW/Index module alias anywhere in capabilities/.

Supporting: ev_709c4e4e1fdf8016bde48073f722de896644cc3e7707ec499d745cdd5a0b7609, ev_7710ebda7f9383499db175cfc26f0f048b01c909ff120d6c4a3803883b79aafb, ev_a5e9391344a7a18f5aa72cbc9d6d6c2896fdc86a87d4e510934b2c2d64dcedd9, ev_4963d2fcbfc957af56c3f1b7f73e645e8ea769723a5998372e63ba7163896fb5

- Confirmed: supervisor.ex (ev_4963d2fc) starts only Registry, Planner.Collaboration, Execution.Handoff, MCPRouter, LLMCDN — no Index/HNSW child; "HNSW" 0 hits in all 7 files. The real HNSW module (if any) is outside the named directory.
## hyp_12 (Testing)

H1 (most likely): ci-cd.yml's `test` job fails after `mix test` at "Generate test coverage report" → `mix coveralls.html`, because the `test` step ran `mix test --cover` (built-in cover, writes cover/ directly) and never ran `mix coveralls` — coveralls.html needs the coveralls data file produced by `mix coveralls` (or `mix coveralls.html` itself running the suite). Whether this fails depends on mix.exs test_coverage + excoveralls config (out of scope). Confirm: CI log shows "Test Suite" red with the last green step "Run tests" and red "Generate test coverage report" (or coveralls "coverage data not found" / task undefined).

Prediction: If H1: in the Actions log the `test` job's "Run tests" step is green and "Generate test coverage report" is the red step; `build`, `integration`, deploy jobs are then all skipped (needs: test).

## hyp_13 (Testing)

H2 (likely, independent of H1): ci-cd.yml's `integration` job fails on main/develop pushes because it uses the `docker-compose` v1 binary (`docker-compose up -d`, `exec`, `ps`, `logs`, `down`) and the "Set up Docker Compose" step runs `docker-compose --version` — on ubuntu-latest in 2025/2026 the Compose v1 standalone binary is no longer preinstalled (only `docker compose` v2 plugin), so the version check exits 127 and the job fails before any tests. Confirm: log shows "docker-compose: command not found" in "Set up Docker Compose".

Prediction: If H2: `integration` job is red with "Set up Docker Compose" as the failing step (exit code 127), or `docker-compose` "command not found".

## hyp_14 (Testing)

H3 (likely, independent): ci-cd.yml's `deploy-staging`/`deploy-production` "Run smoke tests" step does `curl -f https://staging.cybernetic.example.com/health || exit 1` / `https://cybernetic.example.com/health || exit 1` — `example.com` subdomains are placeholders that do not serve /health, so the curl fails and the job exits 1 whenever it runs (push to develop/main after build+integration succeed). Confirm: log shows curl "(22) The requested URL returned error: 404" or "(6) Could not resolve host".

Prediction: If H3: deploy job green "Deploy to ... environment" (echo only) then red "Run smoke tests" with a curl error.

## hyp_15 (Testing)

H4 (plausible): ci-cd.yml's `build` job fails on non-PR events because `build-args: BUILD_DATE=${{ github.event.head_commit.timestamp }}` evaluates to empty on `release: created` events (no head_commit on release payload) — harmless if the Dockerfile only ARGs it — OR, more likely, because `file: docker/Dockerfile` / `context: ..` are referenced but the existence of docker/Dockerfile and docker-compose.yml is unverified (out of scope). If docker/Dockerfile or docker-compose.yml is missing, build / integration fail with "file not found". Confirm: log shows docker/build-push-action "failed to solve: ... docker/Dockerfile: not found" or compose "no configuration file provided".

Prediction: If H4: `build` step "Build and push Docker image" is red with a Dockerfile-not-found / path error; or integration red with compose config error.

## hyp_16 (Testing)

H5 (plausible): ci.yml's `credo` job fails because it runs `./scripts/credo_ratchet.sh` — (a) if scripts/credo_ratchet.sh lacks the executable bit, GitHub fails with "Permission denied"; (b) it is a ratchet, so it fails whenever credo issue counts rise above the recorded baseline (e.g. after the self-improve.yml bot or a large merge added code); (c) the script is referenced but whether it exists is unverified (out of scope). Confirm: log shows "Permission denied" in "Credo Ratchet Check", or credo output with "increased"/"regression" wording.

Prediction: If H5: `credo` job red at "Credo Ratchet Check"; test/format jobs unaffected.

## hyp_17 (Testing)

H6 (plausible): ci.yml's `test` job fails at "Run Transport Tests" / "Run System Probe" (`AMQP_HOST=localhost mix cyb.test.io` / `mix cyb.probe`) because the RabbitMQ service is 3.13-management with default guest/guest credentials and the code's AMQP config under MIX_ENV=test is unknown (out of scope); or `mix cyb.test.*` aliases do not exist in mix.exs (then "The task ... could not be found"). Confirm: log shows ** (Mix) "The task cyb.test.core could not be found" or an AMQP connection refused / access refused (403 PLAIN) error.

Prediction: If H6: `test` job red at the first `mix cyb.*` step with a Mix "task could not be found" or AMQP CONNECTION_BLOCKED/ACCESS_REFUSED error; "Compile" green.

## hyp_18 (Testing)

H7 (plausible, docs): on push to main the two Pages workflows (deploy-pages.yml publishing ./docs and mkdocs.yml publishing ./site) both deploy to the `github-pages` environment; the later one overwrites the former and, if run concurrently, deploy-pages can error because another deployment is in progress ("Deployment failed due to an existing deployment in progress" / conflict) — despite cancel-in-progress: false the group only serialises them. Confirm: Actions log shows one Pages workflow red with a "conflict"/"in progress" error, or mkdocs build red on a missing mkdocs.yml / broken nav.

Prediction: If H7: one of the two Pages workflows is red on main pushes with a deployment conflict or mkdocs build error.

## hyp_19 (Testing)

H8 (self-improve.yml, scheduled): the "Trigger Qodo Review" step's `if:` references `steps.anthropics-claude-code-action.outputs.pr_number` — a step id that does not exist in the job (the Claude step has no `id:`), so the expression evaluates to empty and the step is always skipped; and `claude-code-action@v1`'s actual output name is `pr_number`? — unverified. Also allowedTools omits `mix`/`elixir`, so the agent cannot run the Elixir test suite. This does not make CI "fail" (skipped step is green) unless the Claude step itself fails (missing CLAUDE_CODE_OAUTH_TOKEN secret → action error). Confirm: log shows the Qodo step as "skipped" and, if the secret is absent, the claude-code-action step red.

Prediction: If H8: self-improve runs show "Trigger Qodo Review" skipped; job red only when the OAuth secret is missing.

## hyp_20 (Supported)

The named directory contains Telegram agent implementation, with start_link and possibly other agents.

Prediction: Directory inventory and file contents reveal agent modules and their start paths.

Supporting: ev_3cf0c7473fd184d0f73bfa573bb012dd0bdc8d23e2d572788996636c7838f51a, ev_a7e372fa66e4893b888161cc5e78806651c1faa6bd3168bbc0289df9b3ce976f

## hyp_21 (Refuted)

Adaptive thresholds and predictive analytics affect breaker decisions.

Prediction: The adaptive breaker collects outcome data, computes thresholds and predictive signals, and uses them in admission or transition decisions.

Supporting: ev_91df599d1f33e0d695d76c9d7c35ab2938d01ff9fa99246ef9bb1888bb3a1fac

Contradicting: ev_6ee1b8de1f97ead2c0cea080e68e8ed61675d97ac6e37c0cb9326e37883d6a43, ev_66ea12db0db972b403b5aa77f68b438b0a1a71f26229112e9301b95fcdcd0aa5

- Threshold changes affect opening, but stored histories do not feed prediction or decisions; health event producer remains unverified.
## hyp_22 (Refuted)

The scoped memory code implements substantive retention, compression, and tiering.

Prediction: Source contains data storage and removal, actual compression, and movement between storage tiers.

Supporting: ev_a427367acb210d642eef98af271c6774b4104631895e14dc37ff492dc516680a, ev_d812a48f807e903d5824f28c5c105ea611e7cb2286fd801fba684f0e52d36d89

Contradicting: ev_a427367acb210d642eef98af271c6774b4104631895e14dc37ff492dc516680a, ev_d812a48f807e903d5824f28c5c105ea611e7cb2286fd801fba684f0e52d36d89, ev_0a7aeb5624e5507f82bfa47aac6a7ae8be19ba59dc7e0efed39793bd36a4a828

- ETS storage, per-episode window and timed cleanup exist; full source shows no compression or storage-tier migration. Semantic search and CRDT broadcast are placeholders.
## hyp_23 (Abandoned)

Goldrush-named files process events and forward them to a telemetry pipeline.

Prediction: Their source contains event handling and explicit forwarding to a receiving pipeline.

Contradicting: ev_fe759ffacff8a7d9fa5de9d7032549be620e5af0e0c58213642d2c4ab3ea01be

- No basename matches the literal requested scope; inventory cannot establish implementation or event destinations.
## hyp_24 (Supported)

A routed administrative LiveView provides management functionality

Prediction: Web router exposes admin LiveView routes with render and event handlers connected to management operations.

Supporting: ev_bb808bce30d2ddd2f875eec8799d9ac89509d804d5293338c758ce26018e1ef9, ev_55c139c7995bee8d796afd3cb2dde6db4d948c4e17e95dd525ff594a9b9987dc

- Routed root LiveView contains actual command and file-writing handlers, though success is unverified.
## hyp_25 (Supported)

GoldRush contains actual event processing and delivery paths.

Prediction: The named sources implement event matching and invoke concrete destinations, with supervised startup.

Supporting: ev_a77631cb95a74ec5f25f88aef18446f5bbe6398644b679085900d40625b77ffb, ev_c215db8f87e5da886e5d7f5240b1b333155a5d61d5a1494b4a59985b254df1cc

Contradicting: ev_e657508339d6769020c47dd2ed5321dd6a013cfb8f1971a62929f3bf9b2e672a

- Pipeline is substantive; bridge does not execute pattern actions. Runtime delivery unverified.
## hyp_26 (Refuted)

Repository contains a substantive k6 or Artillery load-testing harness.

Prediction: A whole-tree inventory will identify scenario/config files or runner and SLO validation wiring.

Contradicting: ev_79bdbb2f510e2b1c01fa99621c3033fe5d4d3e8a968df86278feba72e2b8224e, ev_a8445aa4fc83b4482b4ad69b5f33d18313faecb4daa60e596b554ba56102239f

- No k6/Artillery implementation identified by exact scans; separate in-memory burst test exists. Working execution unverified.
## hyp_27 (Refuted)

The scoped source implements the named zombie detection and drain flow.

Prediction: Search will find heartbeat or gossip detection, suspect marking, and a drain controller connected to callers.

Contradicting: ev_f3091def6bc686ec11026ea16c841d54aca5eb0562230edd1b153002eef9b56c, ev_dfef2008365b8b96a1d9e8b748d8cb43b56445f27c993e4d0d6d26093c425758

- Process-level heartbeat detection exists; no complete node suspicion and drain flow identified in scoped search.
## hyp_28 (Refuted)

Repository implements the named live stream relay components.

Prediction: A whole-repository inventory and content search will identify RTMP ingest, WebRTC gateway, stream events, and a Telegram notification path.

Contradicting: ev_0b0fb52ba88002c7a20540038d051b5417c89c6e61427c03977864953dac267c, ev_de943dff334663d5a0d5ac4cb8609c2c3833ea6c723bc24d926b7cfeb9d8efaf

- Actual PubSub emitter and raw audio buffer exist, but named media servers and stream-specific Telegram integration were not identified in the 697 text-like files searched; source's protocol claim is documentation.
## hyp_29 (Refuted)

The repository implements a Twitter/X Spaces client, scheduler, and announcements.

Prediction: Whole-repository inventory and content searches will identify Spaces-specific API calls, scheduling, and announcement wiring.

Contradicting: ev_de943dff334663d5a0d5ac4cb8609c2c3833ea6c723bc24d926b7cfeb9d8efaf

- Identified Spaces implementation uses mock metadata and unconditional live status; whole-tree literal searches found no separate clearly named implementation. Runtime not tested.
## hyp_30 (Refuted)

The repository includes consumer-facing platform SDK implementations.

Prediction: Whole-tree inventory reveals SDK package directories or manifests and client source implementing protocol, retries, or SSE.

Contradicting: ev_4a9e05b86a1800c8fda8e3fb89b47c538ae409583126f7c0b254d6f74fecaf8f, ev_c8ddce82b1bb34e2f81459fe50aa4732faca016eb699b11ea372292c2fb6b345, ev_5e93c69eff4410b1f7739ac0d8389a300a97b20333a540e49da158ccbc1dcc71, ev_d59bcc4fa556e5e1b9ba6ebfeaa59a838bf4629b91a257302864ec96331f8286, ev_c4e8cf04f361a73c28bcd7c4b793eb556b56aebe4e0ad4b9a93aff3e30dc1a02, ev_3dbf0e35b1ab0c5611077c4ce55d411c9909fa58f7832cd203a031da46446e4f, ev_a23d5b7ac604dcdba74b60f18bc9d045717a230ad05ba39142987e5c99fc62f1

- Inventory shows no SDK-named directory or independent consumer package; candidate Rust, JS and Elixir files are validator, test and internal external-MCP client. Runtime unverified.
## hyp_31 (Refuted)

The scoped source implements a rule-package catalog or marketplace layer.

Prediction: A source inventory and literal searches will locate rule-package format, registry, signature verification, and loading into the rule engine.

Contradicting: ev_acbcd2fa05ada67ce38b1cb117cca7b2ad77f728d8a11c43931bb6725875ef74, ev_9619deef2a04c257e51e105e859af75e49db1037be1953a89057f8cba2ad3fe4, ev_bcc02fb0bb40451734eeffc9c892e0d354a6435c6a37208e6e024560692141ce

- No named marketplace implementation identified; literal scans and filenames cannot exclude different terminology.
## hyp_32 (Refuted)

The scoped artifacts define the claimed production stack and a fresh-clone three-command path.

Prediction: Compose defines all four services, Dockerfile builds a release, and documented commands provide required configuration and paths.

Supporting: ev_52b7262f4e86727e5591d36e83cc1596f0d1cff2b2c60fedcb9e3ff242733437

Contradicting: ev_bbb35f7bed4122e69a0ba2d3c87cd8210471f598297e0f59cb9d0ce9d24ce9ed, ev_13c2f0240113e1e0f1569e8b40a69d9137d9d5a4d33f0dc7c43854824f0eb91c, ev_e81ee3a42a1d719ae8b094ad59ecd70a5acfeb0b770535c54f08f3f134d24d79

- Real stack and release build exist, but pg16 and configuration/documentation gaps contradict the complete claim; runtime not tested.
