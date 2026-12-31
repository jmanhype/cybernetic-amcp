# Licenses and distribution terms (draft, not legal advice)

No sale is authorized by this file. A real legal review is still
required before selling; this records the kit's posture plainly.

## Components in this tarball

- **VAOS kernel (`components/vaos-kernel/`) — GPL-3.0.** Buildable corresponding source ships in the tarball as a
  filtered snapshot (92 of 112 tracked files; exclusions named in
  PROVENANCE.md, incl. a burned-secret config and a prebuilt
  binary — whether filtered conveyance satisfies GPL-3.0 is a
  named lawyer question; cleanest fix is re-snapshot from a
  cleaned commit), with `LICENSE`
  verbatim and `PROVENANCE.md` (commit `b55995ba`, local unpushed
  branch, exclusions by name, snapshot date 2026-12-10; product
  branch modifications are that commit's, dated 2026-12-10).
  No additional restrictions are placed on the kernel: recipients
  may copy, modify, redistribute, and resell that component under
  GPL-3.0. Charging for the kit does not remove those rights.
  The kernel runs as a **separate process over HTTP**, default off,
  and is not linked into the Elixir release — the strongest
  mere-aggregation posture available here; whether the whole kit
  is a combined work is the lawyer question, not settled here.
  Because source always ships, no separate written source offer
  is used. No warranty is offered beyond what GPL-3.0 states for
  the kernel; no trademark or name rights are granted.
- **VAOS ledger (`components/vaos-ledger/`) — MIT**, license and
  provenance in that directory.
- **Fleet and kit material** — no license grant is stated in this
  local package; terms are the owner's to set with counsel before
  any distribution; absence of a license does not by itself prove
  clean sole copyright in the fleet extraction. Do not read this draft as a proprietary EULA.

## Provenance gaps, as far as local records allow (2026-12-11)

- Kernel commit `b55995ba` history in the local clone: 32 commits,
  author names `Riley Test` 15, `jmanhype` 9, `Straughter Guthrie` 5,
  `Straughter "BatmanOsama" Guthrie` 2, `Cosmo` 1. No copyright-holder
  line in `LICENSE` or source headers (its PROVENANCE.md). Local
  records do **not** establish who `Riley Test` is, that the names are
  one person, sole copyright, or any assignment/CLA — so relicensing
  or a sole-holder claim is unproven, and AI-authored commits are a
  further counsel question. This corrects any earlier local summary
  that listed only the owner's identities plus Cosmo.
- Fleet source clone history (local, all refs): 263 commits,
  `jmanhype` 262 + `Straughter "BatmanOsama" Guthrie` 1. Author names
  alone still do not prove sole copyright in the extraction (copied
  or generated material would not show here).
- Ledger: MIT notice names Straughter Guthrie (its PROVENANCE.md);
  local history author names are that name's variants plus `jmanhype`.
- Filtered kernel snapshot (92/112, exclusions named) vs GPL-3.0
  complete corresponding source, combined-work vs mere aggregation,
  and the smoke script flagged below remain counsel questions.
  `components/vaos-kernel/scripts/agentic_jwt_smoke.py` is **still in
  this kit**: a counts-only scan found generic secret-assignment
  lines in it and its PROVENANCE.md calls them test/demo fixtures,
  but no manual review in this pass proved that — manual review (or
  exclusion in a re-snapshot) is owed before distribution. The same
  counts-only queue has one generic line in `installer/install.py`.

## Third-party dependencies (pinned, not vendored)

First build fetches these from Hex / the Go module proxy or seeded
caches; their own license texts arrive with them. Not vendored here
does not erase notice duties if a built binary is ever distributed.

### Hex (fleet/mix.lock, exact locked versions)

Declared license from each fetched package's own
`hex_metadata.config` on 2026-12-11 (spellings as declared), plus
the license files actually in the package. This replaces a
first-file guess table: it fills every former "not in package" gap
from metadata, corrects `uniq` (Apache-2.0, not MIT) and
`ranch` (ISC) / `recon` (BSD-3-Clause), and names multi-file cases
(`credentials_obfuscation`, `rabbit_common` bundled MIT/BSD files).
`exqlite` also bundles the SQLite amalgamation (`c_src/sqlite3.c`,
public-domain notice in that file). Packages with no license file
in the tarball rely on the metadata declaration alone — a notice
gap to close before binary distribution, not a classification gap.

| Package | Version | Declared license (Hex metadata) | License files in package |
|---|---|---|---|
| abnf_parsec | 2.1.0 | MIT | LICENSE |
| acceptor_pool | 1.0.0 | Apache v2.0 | LICENSE |
| amqp | 4.1.0 | MIT | LICENSE |
| amqp_client | 4.0.3 | MPL-2.0 | LICENSE, LICENSE-MPL-RabbitMQ |
| bloomex | 1.2.0 | MIT | LICENSE |
| cc_precompiler | 0.1.11 | Apache-2.0 | LICENSE |
| chatterbox | 0.15.1 | MIT | LICENSE |
| credentials_obfuscation | 3.4.0 | MPL2.0, ASL2 | LICENSE, LICENSE-APACHE2, LICENSE-MPL-RabbitMQ |
| ctx | 0.6.0 | Apache 2.0 | LICENSE |
| db_connection | 2.10.3 | Apache-2.0 | none in package |
| decimal | 3.1.2 | Apache-2.0 | LICENSE.txt |
| dotenvy | 1.2.1 | Apache-2.0 | LICENSE |
| ecto | 3.14.3 | Apache-2.0 | none in package |
| ecto_sql | 3.14.0 | Apache-2.0 | none in package |
| elixir_make | 0.9.0 | Apache-2.0 | none in package |
| elixir_uuid | 1.2.1 | Apache 2.0 | LICENSE |
| ex_aws_auth | 1.5.0 | Apache-2.0 | LICENSE |
| exqlite | 0.44.0 | MIT | LICENSE |
| finch | 0.25.0 | MIT | LICENSE.md |
| gproc | 0.9.1 | APL 2.0 | LICENSE |
| grpcbox | 0.17.1 | Apache 2.0 | LICENSE |
| hpack | 0.3.0 | MIT | LICENSE |
| hpax | 1.1.0 | Apache-2.0 | LICENSE.txt |
| idna | 8.0.0 | MIT | LICENSE |
| jason | 1.4.5 | Apache-2.0 | LICENSE |
| jsv | 0.28.3 | Apache-2.0 | LICENSE |
| mime | 2.0.7 | Apache-2.0 | LICENSE |
| mint | 1.11.0 | Apache-2.0 | LICENSE.txt |
| nanoid | 2.1.0 | MIT | LICENSE |
| nimble_options | 1.2.0 | Apache-2.0 | LICENSE.md |
| nimble_parsec | 1.4.2 | Apache-2.0 | none in package |
| nimble_pool | 1.2.0 | Apache-2.0 | none in package |
| opentelemetry | 1.6.0 | Apache-2.0 | LICENSE |
| opentelemetry_api | 1.4.1 | Apache-2.0 | LICENSE |
| opentelemetry_exporter | 1.9.0 | Apache-2.0 | LICENSE |
| phoenix_pubsub | 2.1.3 | MIT | LICENSE.md |
| plug | 1.20.5 | Apache-2.0 | LICENSE |
| plug_crypto | 2.2.1 | Apache-2.0 | LICENSE |
| postgrex | 0.22.4 | Apache-2.0 | none in package |
| rabbit_common | 4.0.3 | MPL-2.0 | LICENSE, LICENSE-BSD-recon, LICENSE-MIT-Erlware-Commons, LICENSE-MIT-Mochi, LICENSE-MPL-RabbitMQ |
| ranch | 2.1.0 | ISC | LICENSE |
| recon | 2.5.6 | BSD-3-Clause | LICENSE |
| req | 0.6.3 | Apache-2.0 | LICENSE.md |
| req_llm | 1.0.0 | Apache-2.0 | LICENSE |
| server_sent_events | 0.2.1 | MIT | LICENSE.md |
| splode | 0.2.10 | MIT | LICENSES |
| ssl_verify_fun | 1.1.9 | MIT | LICENSE |
| stream_data | 1.2.0 | Apache-2.0 | none in package |
| telemetry | 1.4.3 | Apache-2.0 | LICENSE |
| texture | 2.0.0 | Apache-2.0 | LICENSE |
| thoas | 1.2.1 | Apache 2.0 | LICENSE |
| tls_certificate_check | 1.29.0 | MIT | LICENSE |
| typed_struct | 0.3.0 | MIT | LICENSE.md |
| uniq | 0.7.0 | Apache-2.0 | LICENSE.md |
| zoi | 0.20.0 | Apache-2.0 | none in package |

Ledger standalone lock adds dev-only `ex_doc` 0.40.1 and its chain
(`earmark_parser`, `makeup`, `makeup_elixir`, `makeup_erlang`) plus
slightly different pins of packages above; not fetched or classified
in this pass because the fleet build does not use them. Classify
before distributing a standalone ledger build.

### Go (components/vaos-kernel/go.mod, exact pins)

Classified 2026-12-11 from the LICENSE file of each exact module
version in a local module cache (text markers: MIT grant phrase,
Apache-2.0 heading, BSD redistribution clauses with/without the
non-endorsement clause). Webhook endpoint has no Go dependencies.

| Module | Version | License |
|---|---|---|
| github.com/golang-jwt/jwt/v5 | v5.3.0 | MIT |
| github.com/gorilla/websocket | v1.5.3 | BSD-2-Clause |
| github.com/lib/pq | v1.11.2 | MIT |
| github.com/modelcontextprotocol/go-sdk | v1.4.1 | Apache-2.0 / MIT transition (its LICENSE: new code Apache-2.0, unconsented older contributions remain MIT, docs CC-BY-4.0) |
| github.com/rabbitmq/amqp091-go | v1.10.0 | BSD-2-Clause |
| golang.org/x/crypto | v0.31.0 | BSD-3-Clause |
| google.golang.org/grpc | v1.68.1 | Apache-2.0 (+NOTICE.txt) |
| google.golang.org/protobuf | v1.34.2 | BSD-3-Clause |
| github.com/google/jsonschema-go | v0.4.2 | MIT |
| github.com/segmentio/asm | v1.1.3 | MIT |
| github.com/segmentio/encoding | v0.5.4 | MIT |
| github.com/yosida95/uritemplate/v3 | v3.0.2 | BSD-3-Clause |
| golang.org/x/net | v0.29.0 | BSD-3-Clause |
| golang.org/x/oauth2 | v0.34.0 | BSD-3-Clause |
| golang.org/x/sys | v0.40.0 | BSD-3-Clause |
| golang.org/x/text | v0.21.0 | BSD-3-Clause |
| google.golang.org/genproto/googleapis/rpc | v0.0.0-20240903143218-8af14fe29dc1 | Apache-2.0 |

Remaining gaps, plainly: this is an inventory from declared
metadata and license-file markers, not a legal audit; per-file
headers inside dependencies, toolchain/runtime licenses (OTP,
Elixir, Go, Postgres), and CVE/advisory status were not inventoried.
