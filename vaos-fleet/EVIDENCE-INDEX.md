# VAOS Evidence Index

A hashed index of the VAOS fleet's evidence store. The fleet's closure records live in the operator workspace, not in this repo: every closure recorded on `main` traces to a leg folder on the operator machine. This index is the bridge — each row names one evidence item by its workspace path, its sha256 content hash, and a pointer to where the record lives. **Paths + hashes + pointers only** — the index references the evidence store; it does not copy file contents, and it carries no secrets and no live state.

- **Generated:** 2027-01-01T03:51:44Z (UTC)
- **Generator:** `vaos-fleet/tools/build_evidence_index.py`
- **Store root:** `/home/hatch/workspace`
- **Source counts:** 282 `vaos-*/` evidence folders scanned (kit and live tree excluded, see rule (D)); 283 items found under the rule; 283 items indexed.

## Item rule

An **evidence item** is a file meeting any of (A), (B), or (C), subject to (D).

- **(A) Folder-root primary records:** the file sits directly in the root of a
  top-level `vaos-*/` folder under the store root (`~/workspace/`), and its
  basename is in a record family (matched case-insensitively):
  - receipt family: `RECEIPT.md`, `RECEIPTS.md`, or `*-RECEIPT.md`;
  - closure family: any `.md` basename containing `CLOSURE`
    (`CLOSURE-RECORD.md`, `RULING-CLOSURE.md`, ...).
- **(B) Named records** (folder root, named explicitly):
  - `vaos-ruling-session-pack-2026-12-15/JAY-RULINGS-2026-12-15.md` — the
    canonical rulings file (Decisions 1–25);
  - `vaos-output-test-2026-12-31/PLAN.md` — the Decision 25 output-test run
    plan (its `RECEIPT.md` is caught by (A) as its records land).
- **(C) Seat-review machinery**, at the root of `vaos-seat-review-form/`:
  `lint_bundle.py`, `build_delta_bundle.py`, `seat-call.sh`, `REVIEW-FORM.md`,
  and every root `.md` whose basename contains `ADDENDUM` or `AMENDMENT`.
- **(D) Exclusions:** `vaos-fleet-product/` (this kit) and
  `vaos-fleet-jay-test/` (the live tree — live state, never indexed) are not
  evidence folders. Files nested below a folder root are not items, and
  neither are timestamped per-tick receipts at a folder root
  (`receipt-<timestamp>.md` — e.g. the score chain's hourly ticks): bulk
  machine records, raw seat votes, prompts, logs and evidence bundles are
  working material the primary records cite, not primary records
  themselves.

## Regeneration

Run on the operator machine (the machine that holds the store):

```
python3 vaos-fleet/tools/build_evidence_index.py
```

The script is read-only against the store; its only write is this file. Regenerate and commit the refreshed index **whenever a closure lands, a leg receipt is written, or a kit snapshot is pushed** — a stale index is another photograph of the past, which is the failure this file exists to end. A changed hash for an existing row means the record on disk changed after it was indexed (receipts are append-only, so a changed hash should be an append, never a rewrite — investigate any shrink).

## Index

| # | Workspace path | sha256 | Bytes | Record lives at |
|---|---|---|---|---|
| 1 | `vaos-0n1o-3ulc-2026-12-15/RECEIPT.md` | `65c9074cc1392dd13089168c4f1bcc2ca824a182b549febd9f2d46331dae3fff` | 1998 | `/home/hatch/workspace/vaos-0n1o-3ulc-2026-12-15/RECEIPT.md` |
| 2 | `vaos-aapp-slice-2026-12-14/RECEIPT.md` | `92c5e2d5080f9d4260bb161b17373118a17e109bf04f973d70adfc529df7ec41` | 3180 | `/home/hatch/workspace/vaos-aapp-slice-2026-12-14/RECEIPT.md` |
| 3 | `vaos-aapp-slice-2026-12-14/RULING-CLOSURE.md` | `09fef252e2a9732574208f4b9cfe863e833849230f9c8c9bed7f1cb92cfdaaf9` | 1136 | `/home/hatch/workspace/vaos-aapp-slice-2026-12-14/RULING-CLOSURE.md` |
| 4 | `vaos-ack-anchor-audit-2026-12-15/RECEIPT.md` | `69a32dbd21b4804932eabbd62a22ece76e1032f06d8efd5e6b537cafa9f1a2a3` | 3680 | `/home/hatch/workspace/vaos-ack-anchor-audit-2026-12-15/RECEIPT.md` |
| 5 | `vaos-alarm-ack-2026-12-15/RECEIPT.md` | `18779344c72c9cfc15f65faefef0b16e61b158f413c555934164eeb9246a4274` | 6552 | `/home/hatch/workspace/vaos-alarm-ack-2026-12-15/RECEIPT.md` |
| 6 | `vaos-anchor-review-2026-12-14/RECEIPT.md` | `19c23e58abaa89a40fb93ee816367eb5816deec8b06488670c46e4395ce02a4a` | 2742 | `/home/hatch/workspace/vaos-anchor-review-2026-12-14/RECEIPT.md` |
| 7 | `vaos-anchor-wire-2026-12-14/RECEIPT.md` | `b268fe074fc6709cf772ce7a91987b417b3b248bc608deb8180e3d6267ff0884` | 4943 | `/home/hatch/workspace/vaos-anchor-wire-2026-12-14/RECEIPT.md` |
| 8 | `vaos-audit-append-f2i3-2026-12-15/RECEIPT.md` | `6da95529ac1014a85041cd64ccfde17ba7d924fd0330163160f2d5eedac285bc` | 4573 | `/home/hatch/workspace/vaos-audit-append-f2i3-2026-12-15/RECEIPT.md` |
| 9 | `vaos-audit-hash-verifier-2026-12-15/RECEIPT.md` | `d3aa3208a8dbb2bcad485b878fc7cb931557af0d0b42d209a1bf6fdb290a3236` | 4609 | `/home/hatch/workspace/vaos-audit-hash-verifier-2026-12-15/RECEIPT.md` |
| 10 | `vaos-autonomous-legs2-2026-12-15/RECEIPT.md` | `2cc8958cb3c72e8ae6099737dc70bd61b80bc22a0f3b9d2645e545603e2aeab3` | 1766 | `/home/hatch/workspace/vaos-autonomous-legs2-2026-12-15/RECEIPT.md` |
| 11 | `vaos-autonomous-legs2-2026-12-15/observe-receipt.md` | `199ff9d4fb3f79f9096245de23fa62377f1cebfe671b3017a04b2d85cc6d9bfe` | 815 | `/home/hatch/workspace/vaos-autonomous-legs2-2026-12-15/observe-receipt.md` |
| 12 | `vaos-autoreset-slice-2026-12-14/RECEIPT.md` | `e4af110f4a145716b28e05dafc26d657748184a70f5e4bee25b6060ed7dc4762` | 2481 | `/home/hatch/workspace/vaos-autoreset-slice-2026-12-14/RECEIPT.md` |
| 13 | `vaos-b1-commit-executor-2026-12-16/RECEIPT.md` | `c6af0b887635e359711b986698204ee03556f08441f00d5d740b821a54e2ce03` | 5542 | `/home/hatch/workspace/vaos-b1-commit-executor-2026-12-16/RECEIPT.md` |
| 14 | `vaos-b1-dual-failure-2026-12-16/RECEIPT.md` | `2b209b141a450cd8ec77cafbf0bc5dc57cc341f08274602ecbf53f948c44dbcb` | 5977 | `/home/hatch/workspace/vaos-b1-dual-failure-2026-12-16/RECEIPT.md` |
| 15 | `vaos-b1-exit-review-2026-12-16/RECEIPT.md` | `3ecb417ac9595c1c6cfe9badfd40764efb55553c27d543267fbe86478b2dd65b` | 1744 | `/home/hatch/workspace/vaos-b1-exit-review-2026-12-16/RECEIPT.md` |
| 16 | `vaos-b1-failure-injection-2026-12-16/RECEIPT.md` | `510d279877deac27f38088bb59b51837556801959a529e76c5c25ce48e256b23` | 7091 | `/home/hatch/workspace/vaos-b1-failure-injection-2026-12-16/RECEIPT.md` |
| 17 | `vaos-b1-formal-closure-2026-12-16/RECEIPT.md` | `da1bc93e78cbfc00b12121d94b1de230a3e08349deaf7225ca92064ee3b9f994` | 3882 | `/home/hatch/workspace/vaos-b1-formal-closure-2026-12-16/RECEIPT.md` |
| 18 | `vaos-b1-gap-fix-2026-12-16/RECEIPT.md` | `c00a4e4b442039c184a22a0f02d934afd3af60e55217ed7d5797f29cca3240fc` | 6155 | `/home/hatch/workspace/vaos-b1-gap-fix-2026-12-16/RECEIPT.md` |
| 19 | `vaos-b1-gate-order-2026-12-16/RECEIPT.md` | `21234a52c8a9cd40b1f4ae0987e95ddaf666a514c4931afe2946ee0fbd4a694f` | 5595 | `/home/hatch/workspace/vaos-b1-gate-order-2026-12-16/RECEIPT.md` |
| 20 | `vaos-b1-live-drills-2026-12-16/RECEIPT.md` | `fd5e384762212d2df0e76ba409182aa1e2da08eb065a58d4a5e3fc6b133afd82` | 3962 | `/home/hatch/workspace/vaos-b1-live-drills-2026-12-16/RECEIPT.md` |
| 21 | `vaos-b1-live-pass-2026-12-16/RECEIPT.md` | `8e95a7ad88fb9ec5411c480e26a996212916772cac1d3b3b8b35144ebddf081b` | 3548 | `/home/hatch/workspace/vaos-b1-live-pass-2026-12-16/RECEIPT.md` |
| 22 | `vaos-b1-rj4k-review-2026-12-16/RECEIPT.md` | `fee408818f7908345db2298593a8d5b8c491fb966e9cbfe86e91d359fc27c991` | 1478 | `/home/hatch/workspace/vaos-b1-rj4k-review-2026-12-16/RECEIPT.md` |
| 23 | `vaos-b1-slice2-envelope-2026-12-15/RECEIPT.md` | `84fdbe799fd6a601073313f5eed5d4c9314a88bc4d291a20626bb8eae0268de9` | 4208 | `/home/hatch/workspace/vaos-b1-slice2-envelope-2026-12-15/RECEIPT.md` |
| 24 | `vaos-b1-slice3-promotion-2026-12-15/RECEIPT.md` | `dbcf4d6b172b244350870a6c40ac8d4779698335d8c9f054a3b74e1a5843edfb` | 3662 | `/home/hatch/workspace/vaos-b1-slice3-promotion-2026-12-15/RECEIPT.md` |
| 25 | `vaos-b1-slice4-live-promotion-2026-12-15/RECEIPT.md` | `15e922e5372318f325e06013ed705d22d0c1828e3b3131c9183618af0e24d143` | 2772 | `/home/hatch/workspace/vaos-b1-slice4-live-promotion-2026-12-15/RECEIPT.md` |
| 26 | `vaos-b1-slice5-kill-stops-2026-12-15/RECEIPT.md` | `cb5c60e4970cd81ee72090580efc11a17b11603929c91030e86770cc34320e42` | 1732 | `/home/hatch/workspace/vaos-b1-slice5-kill-stops-2026-12-15/RECEIPT.md` |
| 27 | `vaos-b2-closure-review-2026-12-16/RECEIPT.md` | `ffa4813542897f70ab2bb7300f5e0da0573d6b1fa2738cf507fe3100673218ad` | 1629 | `/home/hatch/workspace/vaos-b2-closure-review-2026-12-16/RECEIPT.md` |
| 28 | `vaos-b2-closure-review-2026-12-18/RECEIPT.md` | `9ea67afe0665a8a8fa6b22d133cbb8c3df5aeb5df54dfc53859fe78828799178` | 3995 | `/home/hatch/workspace/vaos-b2-closure-review-2026-12-18/RECEIPT.md` |
| 29 | `vaos-b2-closure-review-2026-12-19/RECEIPT.md` | `8998251587afb6087169b9288ed8a0615b547d63cc2a44383726b590f283c0d3` | 4702 | `/home/hatch/workspace/vaos-b2-closure-review-2026-12-19/RECEIPT.md` |
| 30 | `vaos-b2-closure-review3-2026-12-19/RECEIPT.md` | `c120e1d4d418a1b8880fcf9780e59a6fa19d3fdc74257be34008c6cd8914dcae` | 5288 | `/home/hatch/workspace/vaos-b2-closure-review3-2026-12-19/RECEIPT.md` |
| 31 | `vaos-b2-closure-review4-2026-12-19/RECEIPT.md` | `1cff5d52ff30c5ff75e4342c55de56e03bd63c8441412848e8b4595417fb002a` | 5086 | `/home/hatch/workspace/vaos-b2-closure-review4-2026-12-19/RECEIPT.md` |
| 32 | `vaos-b2-cycle-honesty-2026-12-16/RECEIPT.md` | `53945a031e290335a605794da0664309dc1497f8aae42002bbb3b4cd7179e865` | 2034 | `/home/hatch/workspace/vaos-b2-cycle-honesty-2026-12-16/RECEIPT.md` |
| 33 | `vaos-b2-cycle-selfheal-2026-12-16/RECEIPT.md` | `ca6a0249b467f0168e1a1e55cc660b9c3f35acf87a90d5042dfe2ab47c8ab714` | 3114 | `/home/hatch/workspace/vaos-b2-cycle-selfheal-2026-12-16/RECEIPT.md` |
| 34 | `vaos-b2-cycle1-2026-12-16/RECEIPT.md` | `7fd323120dd4e1ae9ae7021970ab7507519c7af15de26c0a9f648e317d92ec9d` | 3666 | `/home/hatch/workspace/vaos-b2-cycle1-2026-12-16/RECEIPT.md` |
| 35 | `vaos-b2-dispatch-fix-2026-12-19/RECEIPT.md` | `a37bc7ac9c0d92fcc513d12b664c5ed370a3e634238e3aec7786fb9e31114ed8` | 11017 | `/home/hatch/workspace/vaos-b2-dispatch-fix-2026-12-19/RECEIPT.md` |
| 36 | `vaos-b2-final-closure-2026-12-19/RECEIPT.md` | `42d9da03e9e217bf97007737b6b32af49657f306ca7479bc53aa28c589edbc9a` | 7266 | `/home/hatch/workspace/vaos-b2-final-closure-2026-12-19/RECEIPT.md` |
| 37 | `vaos-b2-gallery-seed-2026-12-16/RECEIPT.md` | `4aea6afbe7e991892ff39e2c5856515d880e366ecdf4c9a7eb1b2a09db30dc10` | 5235 | `/home/hatch/workspace/vaos-b2-gallery-seed-2026-12-16/RECEIPT.md` |
| 38 | `vaos-b2-gate-evidence-2026-12-16/RECEIPT.md` | `bb65ef704c958a8a9646c54e8bbff2b96047d8a55022a6057940d767573b09f8` | 2600 | `/home/hatch/workspace/vaos-b2-gate-evidence-2026-12-16/RECEIPT.md` |
| 39 | `vaos-b2-issue27-addendum-2026-12-18/RECEIPT.md` | `7bbd3d7a9fa0c602924b86c8a883c18641b162ca81f22e2b1d370b7dd943ccb5` | 5540 | `/home/hatch/workspace/vaos-b2-issue27-addendum-2026-12-18/RECEIPT.md` |
| 40 | `vaos-b2-issue27-dig-2026-12-18/RECEIPT.md` | `ea634a4dca30f3c97bea0686b13344aa08de0fa3ee232b3b844add14d5ee35c1` | 10263 | `/home/hatch/workspace/vaos-b2-issue27-dig-2026-12-18/RECEIPT.md` |
| 41 | `vaos-b2-issue27-fourth-2026-12-19/RECEIPT.md` | `394f900a7213dbf81217330db8037005265efc9b0173c359504359d0a3797378` | 8616 | `/home/hatch/workspace/vaos-b2-issue27-fourth-2026-12-19/RECEIPT.md` |
| 42 | `vaos-b2-issue27-seventh-2026-12-19/RECEIPT.md` | `2776f2177c4a6e0713f537bd32e8aa9237d1e244b494964e0b5d25354c45dc65` | 8207 | `/home/hatch/workspace/vaos-b2-issue27-seventh-2026-12-19/RECEIPT.md` |
| 43 | `vaos-b2-issue27-sixth-2026-12-19/RECEIPT.md` | `e7c8ebcc1e5973beab23d846951d4cce0227861812dc42e4db312a7a14589add` | 7361 | `/home/hatch/workspace/vaos-b2-issue27-sixth-2026-12-19/RECEIPT.md` |
| 44 | `vaos-b2-issue27-third-2026-12-19/RECEIPT.md` | `c8a043e197b201f6cab6080d5470d905358aaf6f7fd1d74f34d735c70c1d4440` | 7903 | `/home/hatch/workspace/vaos-b2-issue27-third-2026-12-19/RECEIPT.md` |
| 45 | `vaos-b2-opening-2026-12-16/RECEIPT.md` | `bd946dbec1de7825caf2204fcbc15edb8ec978654efc52f87264506e96cd0555` | 3317 | `/home/hatch/workspace/vaos-b2-opening-2026-12-16/RECEIPT.md` |
| 46 | `vaos-b2-ratchet-ledger-2026-12-19/RECEIPT.md` | `95c988ab3151a6eb1dce99d5eab6af949c31521d35b86dd1d6c9a2c921ae9b9f` | 6164 | `/home/hatch/workspace/vaos-b2-ratchet-ledger-2026-12-19/RECEIPT.md` |
| 47 | `vaos-b2-refill-a-seed-2026-12-16/RECEIPT.md` | `6a00b679e0494a089ed95fd53f8360c8db101ecf711587bf1baa39807f6d4432` | 2423 | `/home/hatch/workspace/vaos-b2-refill-a-seed-2026-12-16/RECEIPT.md` |
| 48 | `vaos-b2-refill-b-ready-2026-12-16/RECEIPT.md` | `a5a63821b5b905e4367949deb133e40627c33a4cc69003fac39adab3c7ec160a` | 1902 | `/home/hatch/workspace/vaos-b2-refill-b-ready-2026-12-16/RECEIPT.md` |
| 49 | `vaos-b2-reroute-mini-2026-12-18/RECEIPT.md` | `5c6f8ee16b8112643113243867f1a3a3a8017c3189cd6fec118c468d7513ea97` | 6535 | `/home/hatch/workspace/vaos-b2-reroute-mini-2026-12-18/RECEIPT.md` |
| 50 | `vaos-b2-seed-cycle-2026-12-16/RECEIPT.md` | `55e518aa080ea8d61b96e9bedfb183b52a86c95a783d6fef9fbffb0ecd0b0eaa` | 6043 | `/home/hatch/workspace/vaos-b2-seed-cycle-2026-12-16/RECEIPT.md` |
| 51 | `vaos-b2-seed2-2026-12-16/RECEIPT.md` | `de2bb5cf652cee55f1a8bcb5ae24553257d6dacd0024c68716f022854e29633f` | 5330 | `/home/hatch/workspace/vaos-b2-seed2-2026-12-16/RECEIPT.md` |
| 52 | `vaos-b2-unattended-proof-2026-12-19/RECEIPT.md` | `cad3a2bf0d03707845330ba39231e712e675ba8d098309e44b255ececd8df666` | 6737 | `/home/hatch/workspace/vaos-b2-unattended-proof-2026-12-19/RECEIPT.md` |
| 53 | `vaos-b2-union-amendment-2026-12-18/RECEIPT.md` | `3fccb5927741e148666da6fe09f556f641de7cb513abec69d8c4a4231eabce68` | 4194 | `/home/hatch/workspace/vaos-b2-union-amendment-2026-12-18/RECEIPT.md` |
| 54 | `vaos-b2-union-executor-2026-12-18/RECEIPT.md` | `8c613c0eb03ae6929ee5263d6b485e20a5bda1dfc2dc5ce3014b3409cb831b1a` | 6958 | `/home/hatch/workspace/vaos-b2-union-executor-2026-12-18/RECEIPT.md` |
| 55 | `vaos-b2-union-opus-fixes-2026-12-18/RECEIPT.md` | `9cc920a5ff5d6c1a2f7cd970b67e5f53b63065ec1b31059253639f7ae0acb87e` | 5905 | `/home/hatch/workspace/vaos-b2-union-opus-fixes-2026-12-18/RECEIPT.md` |
| 56 | `vaos-b2-union-opus-seat-2026-12-18/RECEIPT.md` | `5e0b7129cc13a1164b9de957eac2d754b44822ba6f96eb8d4fb2be5d2bdaaab3` | 4384 | `/home/hatch/workspace/vaos-b2-union-opus-seat-2026-12-18/RECEIPT.md` |
| 57 | `vaos-b2-union-seed-2026-12-16/RECEIPT.md` | `3dbb8ff0151adf590a0fcda02976c4b549417d00ae4f05a3ffe309385051a199` | 6805 | `/home/hatch/workspace/vaos-b2-union-seed-2026-12-16/RECEIPT.md` |
| 58 | `vaos-b2-union-signing-2026-12-18/RECEIPT.md` | `48d0ca04af142477acb352eb9e1f976d7684cd42a2f98abe68919fa491b2490b` | 10615 | `/home/hatch/workspace/vaos-b2-union-signing-2026-12-18/RECEIPT.md` |
| 59 | `vaos-b2-union-tree-2026-12-18/RECEIPT.md` | `501d26b5c4e33d6fc302cd76a3ed0d2ecdef836740fa08ccb1c678fed9be7456` | 4893 | `/home/hatch/workspace/vaos-b2-union-tree-2026-12-18/RECEIPT.md` |
| 60 | `vaos-b2-watch27-2026-12-18/RECEIPT.md` | `d1cfd8b3959a8cd39d11756ce3c4d5151a80a536d9da56b6b56a385a48d7b647` | 7671 | `/home/hatch/workspace/vaos-b2-watch27-2026-12-18/RECEIPT.md` |
| 61 | `vaos-b3-asy3-boundary-witness-2026-12-25/RECEIPT.md` | `0520f5fac60ad995e4466f7cb533f6794fd2302e20934e35bf6a8ed2d35dc427` | 14076 | `/home/hatch/workspace/vaos-b3-asy3-boundary-witness-2026-12-25/RECEIPT.md` |
| 62 | `vaos-b3-asy3-ceiling-baseline-2026-12-24/RECEIPT.md` | `babb2f925dea080fcdc097bd23e4da0d5727e2afe5e7cfca1e077e2dd2b809c0` | 13993 | `/home/hatch/workspace/vaos-b3-asy3-ceiling-baseline-2026-12-24/RECEIPT.md` |
| 63 | `vaos-b3-asy3-closure-cures-2026-12-25/RECEIPT.md` | `0be9ee7de8eab44494671a5d6acc47d2451291298ed9782f3d9f5992bb299d59` | 14785 | `/home/hatch/workspace/vaos-b3-asy3-closure-cures-2026-12-25/RECEIPT.md` |
| 64 | `vaos-b3-asy3-closure-review-2026-12-25/CLOSURE-RECORD.md` | `34b6f4a25e2f3bf0018580f19881efce087d8b008dd8b58e0d6d314cdb73ec28` | 6114 | `/home/hatch/workspace/vaos-b3-asy3-closure-review-2026-12-25/CLOSURE-RECORD.md` |
| 65 | `vaos-b3-asy3-closure-review-2026-12-25/RECEIPT.md` | `2b8211360881c5eca9f6f5a1f3c84ba8ea59c8eca860e07875f91e38d39cc784` | 15399 | `/home/hatch/workspace/vaos-b3-asy3-closure-review-2026-12-25/RECEIPT.md` |
| 66 | `vaos-b3-asy3-cutover-package-2026-12-23/RECEIPT.md` | `cf761114f571a303bd184eec8059782175cabc5c9d7784a88e38b459cf77e843` | 6573 | `/home/hatch/workspace/vaos-b3-asy3-cutover-package-2026-12-23/RECEIPT.md` |
| 67 | `vaos-b3-asy3-enablement-2026-12-24/RECEIPT.md` | `c57cabc0b6099946306d409f705fbc172ef055e0f3e4f441e8c1e28b587072e7` | 9110 | `/home/hatch/workspace/vaos-b3-asy3-enablement-2026-12-24/RECEIPT.md` |
| 68 | `vaos-b3-asy3-fence-health-2026-12-24/RECEIPT.md` | `025eb50e0aa7bb6ed723cffe390cab557d8a3cbfe024acd7d63a66f585231572` | 12123 | `/home/hatch/workspace/vaos-b3-asy3-fence-health-2026-12-24/RECEIPT.md` |
| 69 | `vaos-b3-asy3-recovery-cure-2026-12-24/RECEIPT.md` | `b394077f4dfe65e396868b02bcae70bb058d06ac6c1d63b11ad49cc67028e046` | 15365 | `/home/hatch/workspace/vaos-b3-asy3-recovery-cure-2026-12-24/RECEIPT.md` |
| 70 | `vaos-b3-asy3-wiring-2026-12-24/RECEIPT.md` | `c1dfb4ba68a13c27fef2605f63b9b99a40fd43fccc0fccd7c968a27b79894a36` | 24939 | `/home/hatch/workspace/vaos-b3-asy3-wiring-2026-12-24/RECEIPT.md` |
| 71 | `vaos-b3-c52l-closure-rereview-2026-12-20/RECEIPT.md` | `da06713c04bd752d51e376a5ebcb9177532ba17af63162e38f72931a43563360` | 9723 | `/home/hatch/workspace/vaos-b3-c52l-closure-rereview-2026-12-20/RECEIPT.md` |
| 72 | `vaos-b3-c52l-closure-review-2026-12-20/RECEIPT.md` | `bd943a4e158a482b65f9821cae22aed6575d71f2a829c484eb55c51c7611f897` | 10300 | `/home/hatch/workspace/vaos-b3-c52l-closure-review-2026-12-20/RECEIPT.md` |
| 73 | `vaos-b3-c52l-deploy-2026-12-20/RECEIPT.md` | `90ebf85376d098a0f28d097015e52ecb109ffed119255318fad425f0b2c155ec` | 7856 | `/home/hatch/workspace/vaos-b3-c52l-deploy-2026-12-20/RECEIPT.md` |
| 74 | `vaos-b3-c52l-stage-2026-12-16/RECEIPT.md` | `4db64487c0f1aac5a9b3b5ab7855d962a1caf4453770a6c57729fd23c651172c` | 4448 | `/home/hatch/workspace/vaos-b3-c52l-stage-2026-12-16/RECEIPT.md` |
| 75 | `vaos-b3-canonicalization-2026-12-23/RECEIPT.md` | `8b3dff0befb00e14429e570c4fd7959c2c48ea5f91309cabb3c7938fa6967649` | 13444 | `/home/hatch/workspace/vaos-b3-canonicalization-2026-12-23/RECEIPT.md` |
| 76 | `vaos-b3-eubx-closure-review-2026-12-21/RECEIPT.md` | `ca8ffc0b12c044040fdb1c863e72d0c6231370d6593889c622ad7d269eab8645` | 13366 | `/home/hatch/workspace/vaos-b3-eubx-closure-review-2026-12-21/RECEIPT.md` |
| 77 | `vaos-b3-eubx-creation-2026-12-21/RECEIPT.md` | `385b8262b8355724ad50f01bbd689b5b6acb11a3689dcb75b5f5d129e5cf3b9c` | 16102 | `/home/hatch/workspace/vaos-b3-eubx-creation-2026-12-21/RECEIPT.md` |
| 78 | `vaos-b3-eubx-deploy-exercise-2026-12-21/RECEIPT.md` | `cf7163d9b219a14480dd9c8483eba7af4a5203dfab1de8dfa22d8d55d18abb50` | 15031 | `/home/hatch/workspace/vaos-b3-eubx-deploy-exercise-2026-12-21/RECEIPT.md` |
| 79 | `vaos-b3-eventgate-audit-append-2026-12-20/RECEIPT.md` | `2a990b9b59ee703246ea1da43a9df59bc4089fd4dff1d8774a76ebc4170304b5` | 23467 | `/home/hatch/workspace/vaos-b3-eventgate-audit-append-2026-12-20/RECEIPT.md` |
| 80 | `vaos-b3-g647-closure-rereview-2026-12-21/RECEIPT.md` | `e585b52c0cece40f10ed02391f593794d1557f729a7831aea6c4443219dee694` | 7504 | `/home/hatch/workspace/vaos-b3-g647-closure-rereview-2026-12-21/RECEIPT.md` |
| 81 | `vaos-b3-g647-closure-review-2026-12-20/RECEIPT.md` | `b73e06c9cf35a1aa407ecac99b3056d8efd79de26283e22c1b6365e8f180ea6f` | 11227 | `/home/hatch/workspace/vaos-b3-g647-closure-review-2026-12-20/RECEIPT.md` |
| 82 | `vaos-b3-goldrush-origination-2026-12-20/RECEIPT.md` | `98db8202f83137a5201e5103bfdba001abac8908ba8cc3a5df3ad6afe33db542` | 25329 | `/home/hatch/workspace/vaos-b3-goldrush-origination-2026-12-20/RECEIPT.md` |
| 83 | `vaos-b3-hlok-closure-review-2026-12-24/RECEIPT.md` | `0e83ea8ccf85a4089f2a490de81458178636c1fce34dd4ea64930f03e9a803c9` | 19648 | `/home/hatch/workspace/vaos-b3-hlok-closure-review-2026-12-24/RECEIPT.md` |
| 84 | `vaos-b3-hlok-cure-2026-12-24/RECEIPT.md` | `c5c603074cc21fcef12c82db88fff8b3e9da88df5eb0c172d80faadba2e4bb22` | 16309 | `/home/hatch/workspace/vaos-b3-hlok-cure-2026-12-24/RECEIPT.md` |
| 85 | `vaos-b3-hlok-deploy-2026-12-24/RECEIPT.md` | `7d0f03765879f2eb5a68972c556cc60be9f2970cd429a367b946e80834f79972` | 10126 | `/home/hatch/workspace/vaos-b3-hlok-deploy-2026-12-24/RECEIPT.md` |
| 86 | `vaos-b3-hlok-policy-2026-12-21/RECEIPT.md` | `b799c6c0c7a62ca1dc7bcdf1af1b0fdf357786dba0b426ddab5f23fcfcd2e9ad` | 12691 | `/home/hatch/workspace/vaos-b3-hlok-policy-2026-12-21/RECEIPT.md` |
| 87 | `vaos-b3-j0h2-closure-review-2026-12-21/RECEIPT.md` | `56c462ead91b0fcc91bc5e4b11d421912cf2d2bb43b2aa4abf717275cccf6a9f` | 11754 | `/home/hatch/workspace/vaos-b3-j0h2-closure-review-2026-12-21/RECEIPT.md` |
| 88 | `vaos-b3-j0h2-deploy-exercise-2026-12-21/RECEIPT.md` | `f0c5f4b78b26e919ba0bd901ce91746a4a22dd02ff9832275d09efa1a4b32d8b` | 11083 | `/home/hatch/workspace/vaos-b3-j0h2-deploy-exercise-2026-12-21/RECEIPT.md` |
| 89 | `vaos-b3-j0h2-reconcile-2026-12-21/RECEIPT.md` | `131b7e30f71b4f15bfbb15c16afb99b0e01eabb6a7af9c56417859e58138981c` | 9789 | `/home/hatch/workspace/vaos-b3-j0h2-reconcile-2026-12-21/RECEIPT.md` |
| 90 | `vaos-b3-opening-2026-12-16/RECEIPT.md` | `99358d6e849c006eb2e963ada2393224aa15cdf9551247c2a70486456f95cb84` | 8007 | `/home/hatch/workspace/vaos-b3-opening-2026-12-16/RECEIPT.md` |
| 91 | `vaos-b3-reconcile-registry-ca-2026-12-21/RECEIPT.md` | `d8a27e46d9ee1fc773d6dcf8fc2efc15961370569b9def27f920ee88ec9c7f4c` | 8684 | `/home/hatch/workspace/vaos-b3-reconcile-registry-ca-2026-12-21/RECEIPT.md` |
| 92 | `vaos-b3-spend-reconciled-2026-12-21/RECEIPT.md` | `3984eb82f3fd52429c10036585e2bf158a94c87720b33c0291f941b6bce0246f` | 13860 | `/home/hatch/workspace/vaos-b3-spend-reconciled-2026-12-21/RECEIPT.md` |
| 93 | `vaos-b3-spend-reconciled-deploy-2026-12-21/RECEIPT.md` | `633301d969f014063083a9c93270db8e0ae817e1d7e182b0478897668f0e4284` | 6597 | `/home/hatch/workspace/vaos-b3-spend-reconciled-deploy-2026-12-21/RECEIPT.md` |
| 94 | `vaos-b3-spend-reconciled-proof-2026-12-21/RECEIPT.md` | `8aee8d76b1029da6de5b8a0266635cae483d489c51e3502d6d4317e72663f14e` | 4222 | `/home/hatch/workspace/vaos-b3-spend-reconciled-proof-2026-12-21/RECEIPT.md` |
| 95 | `vaos-b3-x49v-closure-review-2026-12-21/RECEIPT.md` | `a8ebf1b31491315e15e24e499e9fdec3069f2135312f8beda8ac1143c75386f5` | 9432 | `/home/hatch/workspace/vaos-b3-x49v-closure-review-2026-12-21/RECEIPT.md` |
| 96 | `vaos-b3-x49v-deploy-exercise-2026-12-21/RECEIPT.md` | `1e2358ceecef7c5b5ae19c6a01711fe768e99aa2cdb16208f67f15b8087f759c` | 10372 | `/home/hatch/workspace/vaos-b3-x49v-deploy-exercise-2026-12-21/RECEIPT.md` |
| 97 | `vaos-b3-x49v-scoring-audit-2026-12-21/RECEIPT.md` | `b2f3e063070c93e879d3d1c49ccf9ac4af88e19651a35c0ca3ecc37e06369d92` | 8419 | `/home/hatch/workspace/vaos-b3-x49v-scoring-audit-2026-12-21/RECEIPT.md` |
| 98 | `vaos-b3-zrca-closure-review-2026-12-24/RECEIPT.md` | `0bff77ba6df7f6a426318ba0bc3d9f5eeab1f9215e918e2cfd02289cc481cb27` | 16716 | `/home/hatch/workspace/vaos-b3-zrca-closure-review-2026-12-24/RECEIPT.md` |
| 99 | `vaos-b3-zrca-deploy-2026-12-23/RECEIPT.md` | `643a78b61ccdbc31498d4bf6d95bf4845e4e38ffe68b1102199ba4abae1bd9b1` | 20726 | `/home/hatch/workspace/vaos-b3-zrca-deploy-2026-12-23/RECEIPT.md` |
| 100 | `vaos-b3-zrca-intake-2026-12-21/RECEIPT.md` | `e39d2815c9a142ed670e33d962bc77cb80426dacae316b9fe1cb39e20073c8fe` | 7515 | `/home/hatch/workspace/vaos-b3-zrca-intake-2026-12-21/RECEIPT.md` |
| 101 | `vaos-b3-zrca-intake-2026-12-21/app-creation-receipt.md` | `54813b682520ffd7590755be235bcdfcd67affad18ac3cdee8bb14f9fa01a331` | 1798 | `/home/hatch/workspace/vaos-b3-zrca-intake-2026-12-21/app-creation-receipt.md` |
| 102 | `vaos-b3-zrca-outbox-consumer-2026-12-21/RECEIPT.md` | `d6c7a1489cd19a4f046c8287230b97059a86ae4ab9a65e53b042ecef8b962c82` | 10046 | `/home/hatch/workspace/vaos-b3-zrca-outbox-consumer-2026-12-21/RECEIPT.md` |
| 103 | `vaos-b3-zrca-seam-2026-12-23/RECEIPT.md` | `d46c9b4dc3cc924290a9afc6d799d76079c7cc430530d52ce7003c9414304e40` | 12536 | `/home/hatch/workspace/vaos-b3-zrca-seam-2026-12-23/RECEIPT.md` |
| 104 | `vaos-b3-zrca-seam-cure-2026-12-23/RECEIPT.md` | `840256dedc99bfc66ce26270242f1a5cb7746f0d383bbbe6e8c5d05f35c7435f` | 12473 | `/home/hatch/workspace/vaos-b3-zrca-seam-cure-2026-12-23/RECEIPT.md` |
| 105 | `vaos-b3-zrca-seam-deploy-2026-12-23/RECEIPT.md` | `2d5240d6e7e571cbff61877a65452343177e5b91ebcf34d10cc9a3842ec42556` | 5250 | `/home/hatch/workspace/vaos-b3-zrca-seam-deploy-2026-12-23/RECEIPT.md` |
| 106 | `vaos-b3-zrca-seam-deploy2-2026-12-24/RECEIPT.md` | `3776d7bb7aba4392c2382b2ed9724ba9648824c98c602d1dc45fc781ab6ab949` | 5456 | `/home/hatch/workspace/vaos-b3-zrca-seam-deploy2-2026-12-24/RECEIPT.md` |
| 107 | `vaos-b3-zrca-workers-port-2026-12-21/RECEIPT.md` | `10777980a421d3f56d48747748ef3a0769a0d10d6207188334e87b466e7d023d` | 8622 | `/home/hatch/workspace/vaos-b3-zrca-workers-port-2026-12-21/RECEIPT.md` |
| 108 | `vaos-b4-amendment-prep-2026-12-24/CURE-RECEIPT.md` | `0cf659b72aa473cf7ea303e21fd3a651c70fa7e90d18e33730c0e9c9f46a189b` | 9419 | `/home/hatch/workspace/vaos-b4-amendment-prep-2026-12-24/CURE-RECEIPT.md` |
| 109 | `vaos-b4-amendment-prep-2026-12-24/CURE2-RECEIPT.md` | `4501a54a8298d45176173c9df015337b44279c2eaddd8c385186060bf0753b42` | 10104 | `/home/hatch/workspace/vaos-b4-amendment-prep-2026-12-24/CURE2-RECEIPT.md` |
| 110 | `vaos-b4-amendment-prep-2026-12-24/RECEIPT.md` | `777ecb5dba8c9a68326eee5d8736e9c002e6dec24ee9b7b7ec780326544f0fee` | 11957 | `/home/hatch/workspace/vaos-b4-amendment-prep-2026-12-24/RECEIPT.md` |
| 111 | `vaos-b4-dwaz-accrual-2026-12-27/RECEIPT.md` | `925205f185c1a4f04f5d850b747fbb5ed7c61197a1d869c02842d3abff6e41f7` | 13614 | `/home/hatch/workspace/vaos-b4-dwaz-accrual-2026-12-27/RECEIPT.md` |
| 112 | `vaos-b4-dwaz-pytest-cure-2026-12-27/RECEIPT.md` | `c48cac4bba1c6516f3b0dcbec4149fe6fe1e2480d200a53286554fef0eb69cd9` | 12810 | `/home/hatch/workspace/vaos-b4-dwaz-pytest-cure-2026-12-27/RECEIPT.md` |
| 113 | `vaos-b4-leg-tg-2026-12-26/RECEIPT.md` | `21c675eb08756a6a589905c2c46d3a86cc506f49197e70b078c95ac9fe9118eb` | 12353 | `/home/hatch/workspace/vaos-b4-leg-tg-2026-12-26/RECEIPT.md` |
| 114 | `vaos-b4-leg-th-2026-12-28/CLOSURE-RECORD.md` | `c7c7e14bc0fe8106690c66efee41f9bbad73b88aaf87df0db5b9f62515c6e889` | 4092 | `/home/hatch/workspace/vaos-b4-leg-th-2026-12-28/CLOSURE-RECORD.md` |
| 115 | `vaos-b4-leg-th-2026-12-28/RECEIPT.md` | `bf0e75bdbfb4349f16ef6bb51580c0a688ba339338555a35b50ed5fb032078e8` | 12901 | `/home/hatch/workspace/vaos-b4-leg-th-2026-12-28/RECEIPT.md` |
| 116 | `vaos-b4-opening-2026-12-26/RECEIPT.md` | `59a980a97a1fe2c800268acd76c6aa2717fdb4ad27c0b17235204da02993a66b` | 12348 | `/home/hatch/workspace/vaos-b4-opening-2026-12-26/RECEIPT.md` |
| 117 | `vaos-b4-signing-2026-12-24/RECEIPT.md` | `7f4c700c304d7a5c118775a27fb72e566ca70fc07aa01ec4e2592c9d295fb18e` | 4649 | `/home/hatch/workspace/vaos-b4-signing-2026-12-24/RECEIPT.md` |
| 118 | `vaos-b4-verifier-deploy-2026-12-24/RECEIPT.md` | `5c83a444174d3b0df9841b5011a23d0e3dc085c334dbba016156bd473199fc39` | 7336 | `/home/hatch/workspace/vaos-b4-verifier-deploy-2026-12-24/RECEIPT.md` |
| 119 | `vaos-b4-wiring-2026-12-28/CLOSURE-RECORD.md` | `821f0ec21d1ae2042c6bdc38569e162b605850ebbc1761458f29491f10250080` | 5840 | `/home/hatch/workspace/vaos-b4-wiring-2026-12-28/CLOSURE-RECORD.md` |
| 120 | `vaos-b4-wiring-2026-12-28/RECEIPT.md` | `1c82a5290bfac61bfd3f69792ac611acda01730b57f146b9a0f3eac2668fcecd` | 21497 | `/home/hatch/workspace/vaos-b4-wiring-2026-12-28/RECEIPT.md` |
| 121 | `vaos-b5-opening-2026-12-16/RECEIPT.md` | `a35de4c1dd70612444b9bc048e1974940b0406ac7c97f97cbe28dbdd7e6fee66` | 2391 | `/home/hatch/workspace/vaos-b5-opening-2026-12-16/RECEIPT.md` |
| 122 | `vaos-b6-opening-2026-12-16/RECEIPT.md` | `5467733192ab9493ba410a35a1b7bcd09bd70a89d132631d6ebf39172049dc74` | 2590 | `/home/hatch/workspace/vaos-b6-opening-2026-12-16/RECEIPT.md` |
| 123 | `vaos-b7-opening-2026-12-16/RECEIPT.md` | `fced207facc4e2418414ac7ef0201e0a55c4f1a47641c661024f47581cedf681` | 3012 | `/home/hatch/workspace/vaos-b7-opening-2026-12-16/RECEIPT.md` |
| 124 | `vaos-batch-review-2026-12-15/HEADER-RECEIPT.md` | `f2b0f154d056857308ab32b5acfc8ecdb4f31f3d55544bc6f5842673549b09f0` | 3853 | `/home/hatch/workspace/vaos-batch-review-2026-12-15/HEADER-RECEIPT.md` |
| 125 | `vaos-batch-review-2026-12-15/RECEIPT.md` | `b568ff953e1a6a2efe9606d4f2f1586c9622d990d4a8af9d5ed996d1b0c5e27d` | 1515 | `/home/hatch/workspace/vaos-batch-review-2026-12-15/RECEIPT.md` |
| 126 | `vaos-benchmark-suite-spec-2026-12-31/RECEIPT.md` | `755d279d2ec9aaa5b2941426a048c2a28cf51358c055b8f2e5faa23c18566bed` | 4838 | `/home/hatch/workspace/vaos-benchmark-suite-spec-2026-12-31/RECEIPT.md` |
| 127 | `vaos-blocked12-assessment-2026-12-14/RECEIPT.md` | `86fdb3b25cf951d279fd8831e69ada6b5091df0582c0b15074b0faafeddace6d` | 4068 | `/home/hatch/workspace/vaos-blocked12-assessment-2026-12-14/RECEIPT.md` |
| 128 | `vaos-board-anchor-audit-2026-12-15/RECEIPT.md` | `1c7c0de656de1ac2df8735b210b333632a21ecd2321f8c9e707d93033821ee54` | 2346 | `/home/hatch/workspace/vaos-board-anchor-audit-2026-12-15/RECEIPT.md` |
| 129 | `vaos-bphase-autonomy-plan-2026-12-15/RECEIPT.md` | `226f68e28b0cc746c4bdce9b9f2e651e3f319164d04f9e1cb3314bca85425003` | 1250 | `/home/hatch/workspace/vaos-bphase-autonomy-plan-2026-12-15/RECEIPT.md` |
| 130 | `vaos-bundle-builder-2026-12-29/RECEIPT.md` | `cb8922560591721cf42e0bc0c4126f37d8622a95acd183f1caa8f6aa49c020a6` | 5934 | `/home/hatch/workspace/vaos-bundle-builder-2026-12-29/RECEIPT.md` |
| 131 | `vaos-bundle-builder-chain-2026-12-30/RECEIPT.md` | `9ad81b70c66d1dabdd4b1cc5cd7275093c6070f79f752b28fc97863f3e23630c` | 7998 | `/home/hatch/workspace/vaos-bundle-builder-chain-2026-12-30/RECEIPT.md` |
| 132 | `vaos-bundle-linter-2026-12-30/RECEIPT.md` | `50389600e469793c906e323162951f9b77e75490cc2af7cf792ba92b088bf617` | 10531 | `/home/hatch/workspace/vaos-bundle-linter-2026-12-30/RECEIPT.md` |
| 133 | `vaos-c3u0-slice-2026-12-14/RECEIPT.md` | `5aad411bad27689cc7d0352d4f630dea893919a841a9fd59488776280517a628` | 1599 | `/home/hatch/workspace/vaos-c3u0-slice-2026-12-14/RECEIPT.md` |
| 134 | `vaos-cache-integrity-2026-12-23/RECEIPT.md` | `42b8d05ab5013afde9661009e0afb35aef6618ee8bd163f936964856cd6a1cff` | 7879 | `/home/hatch/workspace/vaos-cache-integrity-2026-12-23/RECEIPT.md` |
| 135 | `vaos-canary-tools-fix-2026-12-20/RECEIPT.md` | `7677b6b7b0a240b21ae019ee81c56ec6cf88956e76abcdc5d6b6a83512742afd` | 4408 | `/home/hatch/workspace/vaos-canary-tools-fix-2026-12-20/RECEIPT.md` |
| 136 | `vaos-check-budget-slice-2026-12-14/RECEIPT.md` | `89cf07d189e46148ec44ce2ba8f6b81090f1fdcf75ea830323a1386140d0feea` | 3174 | `/home/hatch/workspace/vaos-check-budget-slice-2026-12-14/RECEIPT.md` |
| 137 | `vaos-coder-cap-build-2026-12-17/RECEIPT.md` | `f793fbd599546a4d6157db60176991de1e7239bc3250676b17cf6edf131143ab` | 3215 | `/home/hatch/workspace/vaos-coder-cap-build-2026-12-17/RECEIPT.md` |
| 138 | `vaos-coder-cap-signing-2026-12-17/RECEIPT.md` | `20e53d2560d53c1af169e5ea30b5981e9b2e5fdfaaee4b770f3a94b6dc06283b` | 3047 | `/home/hatch/workspace/vaos-coder-cap-signing-2026-12-17/RECEIPT.md` |
| 139 | `vaos-cron-audit-2026-12-16/RECEIPT.md` | `a82a1597a410a6b3748ced75ca09878bbfd0270b3333edcaf6960787d495155f` | 6540 | `/home/hatch/workspace/vaos-cron-audit-2026-12-16/RECEIPT.md` |
| 140 | `vaos-cron-liveness-2026-12-15/RECEIPT.md` | `faa26978728d57e0234d9edfab3b691d3cd91c1bab5989dfcd9d667f5e8d07da` | 2975 | `/home/hatch/workspace/vaos-cron-liveness-2026-12-15/RECEIPT.md` |
| 141 | `vaos-cron-liveness-fix-2026-12-17/RECEIPT.md` | `77faf0e5b87ca12bf48a0998b41b2d3199231160e2e90cdaa7b7ff5be91c06bf` | 1991 | `/home/hatch/workspace/vaos-cron-liveness-fix-2026-12-17/RECEIPT.md` |
| 142 | `vaos-cycle-ordering-fix-2026-12-23/RECEIPT.md` | `a8e3ea67fcd1b8979d1f28037afbb0192a714906d96c14300ac3b9a3f08d17a6` | 10718 | `/home/hatch/workspace/vaos-cycle-ordering-fix-2026-12-23/RECEIPT.md` |
| 143 | `vaos-cycle-prep-repair-2026-12-23/RECEIPT.md` | `a6864a190b735cf13163de5a102c3eb805e82aa190be9e16b3fb77b5abd6fbc6` | 10609 | `/home/hatch/workspace/vaos-cycle-prep-repair-2026-12-23/RECEIPT.md` |
| 144 | `vaos-daemon-forensics-2026-12-15/RECEIPT.md` | `26835d0d64552967183f800f63ca715f7186b6983ed10c96ab0784c519c3cbcc` | 2974 | `/home/hatch/workspace/vaos-daemon-forensics-2026-12-15/RECEIPT.md` |
| 145 | `vaos-daemon-restart-verify-2026-12-15/RECEIPT.md` | `c92716d08d617565d51fac382150a975e757f09bef8a1c96d93748f3b2660324` | 1522 | `/home/hatch/workspace/vaos-daemon-restart-verify-2026-12-15/RECEIPT.md` |
| 146 | `vaos-death-pairing-2026-12-15/RECEIPT.md` | `8df368a6802d4f4ba06e18f31ffd8ec7b4c79d0d84a7e04c30965a6d7547067f` | 4473 | `/home/hatch/workspace/vaos-death-pairing-2026-12-15/RECEIPT.md` |
| 147 | `vaos-dec25-closure-runbook-2026-12-15/RECEIPT.md` | `c8defb165913e0e0bfca941c908df19c148c737b9d1a29036fc9c3561a8750bc` | 1487 | `/home/hatch/workspace/vaos-dec25-closure-runbook-2026-12-15/RECEIPT.md` |
| 148 | `vaos-dec31-vote-pass-2026-12-30/RECEIPT.md` | `ea4055c6bc53e1c2214324b3456b6799353a4acfe2169540a45f0cca0377a8d7` | 6632 | `/home/hatch/workspace/vaos-dec31-vote-pass-2026-12-30/RECEIPT.md` |
| 149 | `vaos-digest-unpaired-2026-12-15/RECEIPT.md` | `ddc636bd7d846672251a0490fba2330cc24c431129999486e1bf71a4d640816a` | 5085 | `/home/hatch/workspace/vaos-digest-unpaired-2026-12-15/RECEIPT.md` |
| 150 | `vaos-docs-canary-2026-12-15/RECEIPT.md` | `bd06ca506dac1c88b5f652bbb579336715db14f0d11c7a70900293c0dd8c1f1b` | 3284 | `/home/hatch/workspace/vaos-docs-canary-2026-12-15/RECEIPT.md` |
| 151 | `vaos-durability-slice-2026-12-14/RECEIPT.md` | `5000d4aec92421338935ba83eb9ff35b14bbe3d46bad8d6868af669e3aa956c8` | 1456 | `/home/hatch/workspace/vaos-durability-slice-2026-12-14/RECEIPT.md` |
| 152 | `vaos-envelope-cli-2026-12-15/RECEIPT.md` | `da22c38cb84486eb6475e7a15e80f97fe22915b100f615ae285050ae6091c2bc` | 3772 | `/home/hatch/workspace/vaos-envelope-cli-2026-12-15/RECEIPT.md` |
| 153 | `vaos-evidence-packet-fill-2026-12-15/RECEIPT.md` | `5d1efb4b57b79147c241791e438a55c087788a1e4ac93ea095e7871cd6b123b7` | 3340 | `/home/hatch/workspace/vaos-evidence-packet-fill-2026-12-15/RECEIPT.md` |
| 154 | `vaos-feed-test-pathfix-2026-12-24/RECEIPT.md` | `7cbd3e34b702183e8f942b78e1143a9f34412d7e057b588567c30e7a4aad7c6e` | 6113 | `/home/hatch/workspace/vaos-feed-test-pathfix-2026-12-24/RECEIPT.md` |
| 155 | `vaos-first-push-2026-12-30/RECEIPT.md` | `e22aa09bebe27aeb581b581bed634bfeb8626634ad606af97f716bb62277c74b` | 7061 | `/home/hatch/workspace/vaos-first-push-2026-12-30/RECEIPT.md` |
| 156 | `vaos-fullsuite-v2210-2026-12-15/RECEIPT.md` | `cb38a0c607325a914ba4d07bc4dd09b66dac22907e940cedbea2088fc9ab10d7` | 2296 | `/home/hatch/workspace/vaos-fullsuite-v2210-2026-12-15/RECEIPT.md` |
| 157 | `vaos-gate-image-cache/RECEIPT.md` | `9e6bf3f3436935903e8a5ced1900f60daef782a75984ca44c82891e335e84019` | 2190 | `/home/hatch/workspace/vaos-gate-image-cache/RECEIPT.md` |
| 158 | `vaos-gate-image-recovery-2026-12-17/RECEIPT.md` | `a67cef510507939366c2dde63e7565c4fc718b0a62b047e0f63c9a98932b0b4f` | 6434 | `/home/hatch/workspace/vaos-gate-image-recovery-2026-12-17/RECEIPT.md` |
| 159 | `vaos-graduation-slice-2026-12-14/RECEIPT.md` | `751eaceef672c0d6592ac1453ee44d72c6f5a822d614ed2711b49fe1237ca091` | 3374 | `/home/hatch/workspace/vaos-graduation-slice-2026-12-14/RECEIPT.md` |
| 160 | `vaos-graduation2-slice-2026-12-14/RECEIPT.md` | `8778e61e669be85eff51e99194c89fcdde7b941a77263d7e661b5b8def971c45` | 2025 | `/home/hatch/workspace/vaos-graduation2-slice-2026-12-14/RECEIPT.md` |
| 161 | `vaos-hygiene-audit-2026-12-15/RECEIPT.md` | `3daf103a3353d2a275d9185fbf5a1e1a9ad1099e06f668f40493dcc17f9431f7` | 4705 | `/home/hatch/workspace/vaos-hygiene-audit-2026-12-15/RECEIPT.md` |
| 162 | `vaos-isolation-slice-2026-12-14/RECEIPT.md` | `e2547c1797c03fbfb40a84283ab43c21936722135222c2789afbdc876569d47d` | 3703 | `/home/hatch/workspace/vaos-isolation-slice-2026-12-14/RECEIPT.md` |
| 163 | `vaos-jay-amendment-signing-2026-12-15/RECEIPT.md` | `d92d1c8944f8a1f1071d995a235b83ec9603a3320ebd292d89dcd8a0bef8dafd` | 2899 | `/home/hatch/workspace/vaos-jay-amendment-signing-2026-12-15/RECEIPT.md` |
| 164 | `vaos-jay-autonomy-signing-2026-12-15/RECEIPT.md` | `50d4c0b9f2fee4e92fb7345d2fe83e2c6a15af2bb7aaefcea070465f2d3c9bf1` | 2671 | `/home/hatch/workspace/vaos-jay-autonomy-signing-2026-12-15/RECEIPT.md` |
| 165 | `vaos-jay-envelope-amendment-2026-12-15/RECEIPT.md` | `fe11526ee73531438fca6ac3487447a37d75455f04920f13e6196d18849a1c5a` | 2312 | `/home/hatch/workspace/vaos-jay-envelope-amendment-2026-12-15/RECEIPT.md` |
| 166 | `vaos-jay-envelope-amendment-all-2026-12-15/RECEIPT.md` | `e0ab40a8e51e3936b2e9d478382cac51f42ee27a27369c4e40031f129b0228bb` | 3116 | `/home/hatch/workspace/vaos-jay-envelope-amendment-all-2026-12-15/RECEIPT.md` |
| 167 | `vaos-jay-envelope-amendment-b-2026-12-15/RECEIPT.md` | `56b2ad8a26eff71c47a4631f78e2085dea81c26f7367ca011b9ef2cea3dcbbb9` | 3299 | `/home/hatch/workspace/vaos-jay-envelope-amendment-b-2026-12-15/RECEIPT.md` |
| 168 | `vaos-jay-gate-conditional-2026-12-15/RECEIPT.md` | `00a162d6b23640cd0dcb691c3b63b7263e4d2f37c52cf241fd017f1bf08c2ec3` | 1961 | `/home/hatch/workspace/vaos-jay-gate-conditional-2026-12-15/RECEIPT.md` |
| 169 | `vaos-jay-ruling1-ezs3-2026-12-15/RECEIPT.md` | `ba445374d777a37ab2872e107ea7aa22e0956e10af52950b09ac3ec7c329df7b` | 755 | `/home/hatch/workspace/vaos-jay-ruling1-ezs3-2026-12-15/RECEIPT.md` |
| 170 | `vaos-jay-ruling10-gate-2026-12-15/RECEIPT.md` | `cd2b58a25cb85a5fe49ddf6727cb0622c847516f9e6162badbf27ef5f8ce05c9` | 2974 | `/home/hatch/workspace/vaos-jay-ruling10-gate-2026-12-15/RECEIPT.md` |
| 171 | `vaos-jay-ruling2-5got-2026-12-15/RECEIPT.md` | `604aa023c4b3820ff053ca4fb252d3bfaa22cb2eb42a7e0a18eb1001a72bc2c2` | 3677 | `/home/hatch/workspace/vaos-jay-ruling2-5got-2026-12-15/RECEIPT.md` |
| 172 | `vaos-jay-ruling3-ijs2-2026-12-15/RECEIPT.md` | `5e405e4233ea76a364cdb83f64122c2dcb4855a961bdf96cdd8873a1fc80c55e` | 1482 | `/home/hatch/workspace/vaos-jay-ruling3-ijs2-2026-12-15/RECEIPT.md` |
| 173 | `vaos-jay-ruling4-6y91-2026-12-15/RECEIPT.md` | `8d894a456af2d06470dc841c20f401aea04dec5b09ad0144da7e4cbf408f5c14` | 2168 | `/home/hatch/workspace/vaos-jay-ruling4-6y91-2026-12-15/RECEIPT.md` |
| 174 | `vaos-jay-ruling5-uqdz-2026-12-15/RECEIPT.md` | `6b41a15fbfb1c481054d9479e9c552924ffbf0963cc0aeec64c1f6080a2ef660` | 2944 | `/home/hatch/workspace/vaos-jay-ruling5-uqdz-2026-12-15/RECEIPT.md` |
| 175 | `vaos-jay-ruling56-2026-12-15/RECEIPT.md` | `a57c0210cb743162060f4091cdf728637004675a313cb9e4c3ee6e6ed6e525b1` | 2183 | `/home/hatch/workspace/vaos-jay-ruling56-2026-12-15/RECEIPT.md` |
| 176 | `vaos-jay-ruling7-envelope-2026-12-15/RECEIPT.md` | `03db7d2f9c07011592cfb8a3035f9e100b6647f4f06605a0e6ddc88bf953348a` | 3291 | `/home/hatch/workspace/vaos-jay-ruling7-envelope-2026-12-15/RECEIPT.md` |
| 177 | `vaos-jay-ruling8-promotion-2026-12-15/RECEIPT.md` | `fb0a1b76e4d771bca525bee859fa37ee1e60bbc31079973f9481bf3e3fa7f7ec` | 3216 | `/home/hatch/workspace/vaos-jay-ruling8-promotion-2026-12-15/RECEIPT.md` |
| 178 | `vaos-jay-ruling9-a3-2026-12-15/RECEIPT.md` | `3faf9564ab5da37edeedd33cd0f7f680dbd6b6c0b3107ed45327ed86747a8603` | 2000 | `/home/hatch/workspace/vaos-jay-ruling9-a3-2026-12-15/RECEIPT.md` |
| 179 | `vaos-jay-signing-act-2026-12-15/RECEIPT.md` | `dd4c2c36ce728b987cbde19ff3375fae3c5288024e6d521cf244d8e01f93f777` | 3830 | `/home/hatch/workspace/vaos-jay-signing-act-2026-12-15/RECEIPT.md` |
| 180 | `vaos-jay-waiver-closures-2026-12-15/RECEIPT.md` | `e39960ec036a4f03760b99d2782ef76b1a4671ed2c9c2178f625c88752395c28` | 941 | `/home/hatch/workspace/vaos-jay-waiver-closures-2026-12-15/RECEIPT.md` |
| 181 | `vaos-jaygate-slice-2026-12-14/RECEIPT.md` | `13f97e25f57eaaafc325ec84c3c41e105a00fa2c361af5ec73cc1938540585e9` | 2952 | `/home/hatch/workspace/vaos-jaygate-slice-2026-12-14/RECEIPT.md` |
| 182 | `vaos-keyring-lock-deadline-2026-12-15/RECEIPT.md` | `58e5d6ed15710820e5a39cd384b4c6a8d3d0236dc709445634b3d4dcdb67ae26` | 3328 | `/home/hatch/workspace/vaos-keyring-lock-deadline-2026-12-15/RECEIPT.md` |
| 183 | `vaos-m1m4-exit2-2026-12-14/RECEIPT.md` | `f35dee7e0fe015519d23ac3c5e5a35417c131c83363ca3a1a209799550c295e1` | 4100 | `/home/hatch/workspace/vaos-m1m4-exit2-2026-12-14/RECEIPT.md` |
| 184 | `vaos-metering-legal-slice-2026-12-14/RECEIPT.md` | `9986584e48d7fd75321c8e5dd686fcf1c7a374a41a1d8e35567a31745d3bc66f` | 3638 | `/home/hatch/workspace/vaos-metering-legal-slice-2026-12-14/RECEIPT.md` |
| 185 | `vaos-morning-digest-2026-12-15/ANCHOR-RECEIPT.md` | `34d806e7da8fd83a3e4029a8b7b13c882b30c19f9b369361f0c0caca04da8e73` | 2160 | `/home/hatch/workspace/vaos-morning-digest-2026-12-15/ANCHOR-RECEIPT.md` |
| 186 | `vaos-morning-digest-2026-12-15/HISTORY-RECEIPT.md` | `e6cbdbc14b82770400950545e7670fd656220c40e0cb5aee63fdc4d526f719e3` | 1607 | `/home/hatch/workspace/vaos-morning-digest-2026-12-15/HISTORY-RECEIPT.md` |
| 187 | `vaos-morning-digest-2026-12-15/LIVENESS-RECEIPT.md` | `ea878f765e71adf7eaf26638947f8df5235a484b1db161f786cbe3bb6a14351b` | 1296 | `/home/hatch/workspace/vaos-morning-digest-2026-12-15/LIVENESS-RECEIPT.md` |
| 188 | `vaos-morning-digest-2026-12-15/RECEIPT.md` | `f93abe8cd79da6e92dc7e765ab95d0d5feb4f1eff01c0ce530e999da29d2ad97` | 2388 | `/home/hatch/workspace/vaos-morning-digest-2026-12-15/RECEIPT.md` |
| 189 | `vaos-morning-digest-2026-12-15/WATCHDOG-RECEIPT.md` | `f1e5a1b651dbb7f3d7e90e8e469def60c9ec63580efce936bf2672e681842ed0` | 3277 | `/home/hatch/workspace/vaos-morning-digest-2026-12-15/WATCHDOG-RECEIPT.md` |
| 190 | `vaos-mrzq-slice-2026-12-14/RECEIPT.md` | `522475157def1fadcf3f80c4cc21128a7734d07bc2aa55073f6f49a822a1cc5e` | 3652 | `/home/hatch/workspace/vaos-mrzq-slice-2026-12-14/RECEIPT.md` |
| 191 | `vaos-noca-absorb-2026-12-21/RECEIPT.md` | `449a690ae34077125f1d7951980fa22b0ca4eb4f67f6fc62122d77cb6e8472f5` | 4328 | `/home/hatch/workspace/vaos-noca-absorb-2026-12-21/RECEIPT.md` |
| 192 | `vaos-observe-cron-2026-12-15/RECEIPT.md` | `c67d881cfabda29de0244c4d3d967903cca3d998bb2be334450df027b766f597` | 1663 | `/home/hatch/workspace/vaos-observe-cron-2026-12-15/RECEIPT.md` |
| 193 | `vaos-observe-elapsed-2026-12-15/RECEIPT.md` | `bbd7d957620aacaf28a1b953ca304272cdd34189a69cc2546f8289edc1e950fc` | 2227 | `/home/hatch/workspace/vaos-observe-elapsed-2026-12-15/RECEIPT.md` |
| 194 | `vaos-openfactory-specs-2026-12-31/RECEIPT.md` | `e6803acd2d73dc6c5c4a1d7d3261528482837583098c96221e0225d77e638871` | 3677 | `/home/hatch/workspace/vaos-openfactory-specs-2026-12-31/RECEIPT.md` |
| 195 | `vaos-orphan-audit-2026-12-30/RECEIPT.md` | `8e0cfc677dc07d87de5d86314a1298cfb814422f388c746b35a40ff90c68d9d0` | 11266 | `/home/hatch/workspace/vaos-orphan-audit-2026-12-30/RECEIPT.md` |
| 196 | `vaos-output-test-2026-12-31/PLAN.md` | `45149c7403753925fe93b4051c6d6d3667c820c4a9a05e98ea99f7bbfe6f417c` | 6889 | `/home/hatch/workspace/vaos-output-test-2026-12-31/PLAN.md` |
| 197 | `vaos-output-test-2026-12-31/RECEIPT.md` | `3854cfffb29986e1fba40293dd80bce327fe310a22c222d76021b9c71c7afc3d` | 11306 | `/home/hatch/workspace/vaos-output-test-2026-12-31/RECEIPT.md` |
| 198 | `vaos-packet-continuity-slice-2026-12-14/RECEIPT.md` | `64b770e510e2f69cd1d7cd09ec9da458d7a29153e24b73069695d7abc8c6196b` | 3369 | `/home/hatch/workspace/vaos-packet-continuity-slice-2026-12-14/RECEIPT.md` |
| 199 | `vaos-packet-freshness-canary-2026-12-15/RECEIPT.md` | `0bd38a8158594713c34d2899d69337e83acea407f8ef1de09375e0bbdfd7330d` | 2885 | `/home/hatch/workspace/vaos-packet-freshness-canary-2026-12-15/RECEIPT.md` |
| 200 | `vaos-packet-refresh-v2216-2026-12-20/RECEIPT.md` | `b11afd002debcc1af13ecae4a0db5aab4207ccba2e2e3da74b949b39bdd46bae` | 5170 | `/home/hatch/workspace/vaos-packet-refresh-v2216-2026-12-20/RECEIPT.md` |
| 201 | `vaos-packet-suite-proof-2026-12-15/RECEIPT.md` | `5ec959a73de819a9cf999e1db34419a9d60466e1563924611e4a53137a7f678c` | 4402 | `/home/hatch/workspace/vaos-packet-suite-proof-2026-12-15/RECEIPT.md` |
| 202 | `vaos-packet-v2213-2026-12-16/RECEIPT.md` | `0d05c78200a33d8b68380ca04885f15ca598a1f4212254e215264688f59f0b17` | 3088 | `/home/hatch/workspace/vaos-packet-v2213-2026-12-16/RECEIPT.md` |
| 203 | `vaos-packet-verifier-2026-12-15/CANARY-RECEIPT.md` | `208ee8317f111a34a638a5f10f2b23172acb3e17826e1915de04807e3bc86847` | 1955 | `/home/hatch/workspace/vaos-packet-verifier-2026-12-15/CANARY-RECEIPT.md` |
| 204 | `vaos-packet-verifier-2026-12-15/RECEIPT.md` | `762c94f2bd71bb5050ba927cf35bd1ab8892291901da068287b93078b60f2bb9` | 2020 | `/home/hatch/workspace/vaos-packet-verifier-2026-12-15/RECEIPT.md` |
| 205 | `vaos-podman-restore-suite-2026-12-16/RECEIPT.md` | `a84a5bad630b62f4c89dcb9fecca7b5abad930d496d51f8245f9a5398e032316` | 2103 | `/home/hatch/workspace/vaos-podman-restore-suite-2026-12-16/RECEIPT.md` |
| 206 | `vaos-podman-restore2-2026-12-16/RECEIPT.md` | `8d3743baa7456cdde9fe1efb225728d351346ca06875492a02449c937e87af64` | 1704 | `/home/hatch/workspace/vaos-podman-restore2-2026-12-16/RECEIPT.md` |
| 207 | `vaos-podman-restore3-2026-12-16/RECEIPT.md` | `a0b1848c7fccb5dba0b8d397c0b0379bb257348225d5f017a5452b54706f644a` | 1461 | `/home/hatch/workspace/vaos-podman-restore3-2026-12-16/RECEIPT.md` |
| 208 | `vaos-podman-restore4-2026-12-17/RECEIPT.md` | `598fd7603db5872e3fc3f30df20c081ee704117b9d044d7dd02d2f68c29a242c` | 1439 | `/home/hatch/workspace/vaos-podman-restore4-2026-12-17/RECEIPT.md` |
| 209 | `vaos-poll19-2026-12-15/RECEIPT.md` | `6737bdaa79e0260c918e5bd3ad191ae6f53042e930ae759193287ba63ed575bf` | 2802 | `/home/hatch/workspace/vaos-poll19-2026-12-15/RECEIPT.md` |
| 210 | `vaos-poll20-2026-12-15/RECEIPT.md` | `d946801320360a25970db33faaa7a09d84ae31841a7aa64724596166b0a9236d` | 5034 | `/home/hatch/workspace/vaos-poll20-2026-12-15/RECEIPT.md` |
| 211 | `vaos-pollprep-slice-2026-12-14/RECEIPT.md` | `cb4ed2e9d113a1ae0491160e6c48507fd2754956600dd72b4e0da5aa48d592da` | 2834 | `/home/hatch/workspace/vaos-pollprep-slice-2026-12-14/RECEIPT.md` |
| 212 | `vaos-prep-image-fix-2026-12-18/RECEIPT.md` | `e27df0ef7c96fabf1ec8551592a815d3cdf04f08aa566f56fc67d7a40519831f` | 4954 | `/home/hatch/workspace/vaos-prep-image-fix-2026-12-18/RECEIPT.md` |
| 213 | `vaos-prep-restore-2026-12-14/RECEIPT.md` | `825041c64a9b6ff8aeb98e745e9c4523ca229a09a9948a5d95fc378ba00de3d0` | 3236 | `/home/hatch/workspace/vaos-prep-restore-2026-12-14/RECEIPT.md` |
| 214 | `vaos-radar-adoption-2026-12-18/RECEIPT.md` | `b4d87243a4704ca1403a76ed014e3a2513f7facd8ce8fbe43dedd2453f961406` | 4476 | `/home/hatch/workspace/vaos-radar-adoption-2026-12-18/RECEIPT.md` |
| 215 | `vaos-ramulus-absorb-2026-12-26/RECEIPT.md` | `e2faa77068cb17785909d4bef3ac972fa5452a6014c2e6c300b0f9a2a0105730` | 6872 | `/home/hatch/workspace/vaos-ramulus-absorb-2026-12-26/RECEIPT.md` |
| 216 | `vaos-rattle-absorb-2026-12-23/RECEIPT.md` | `3f1f40432adda5ad8b902ed1011413bda7a0c229d600f797eb3b4f93f3938063` | 2494 | `/home/hatch/workspace/vaos-rattle-absorb-2026-12-23/RECEIPT.md` |
| 217 | `vaos-release-catchup-2026-12-15/RECEIPT.md` | `1e5b810afb1f556457b7c766c3d1a0a32da911bef151f9bad9d4581ce7c1e09c` | 3812 | `/home/hatch/workspace/vaos-release-catchup-2026-12-15/RECEIPT.md` |
| 218 | `vaos-release-rebuild-2026-12-14/RECEIPT.md` | `f94cbbe5f194ecaf787df181187e57ac82b53d723655037c3a77f5fd566fe0e4` | 3649 | `/home/hatch/workspace/vaos-release-rebuild-2026-12-14/RECEIPT.md` |
| 219 | `vaos-restore-normalize-2026-12-18/RECEIPT.md` | `5842feed0b7c2ce085479b81796a1b9990b6b2440a186122dec7255f42d24a8c` | 4515 | `/home/hatch/workspace/vaos-restore-normalize-2026-12-18/RECEIPT.md` |
| 220 | `vaos-roadmap-count-update-2026-12-31/RECEIPT.md` | `8238660287990e73542c4cfcb38c6194700d84c05db0aa0b7761dc672026c8a9` | 3700 | `/home/hatch/workspace/vaos-roadmap-count-update-2026-12-31/RECEIPT.md` |
| 221 | `vaos-roadmap-import-2026-12-30/RECEIPT.md` | `505bd66e02c7525ca80bdd1b62e73b174f2af1781f52eb32c8d80047bca6a987` | 4253 | `/home/hatch/workspace/vaos-roadmap-import-2026-12-30/RECEIPT.md` |
| 222 | `vaos-roadmap-sync-2026-12-31/RECEIPT.md` | `2d2ec2c95570434fda05a50ad46f19082f55c5fcf3d7ed2d4e542b4ce1e4fb43` | 6174 | `/home/hatch/workspace/vaos-roadmap-sync-2026-12-31/RECEIPT.md` |
| 223 | `vaos-ruling-session-pack-2026-12-15/JAY-RULINGS-2026-12-15.md` | `7d32d12a89bba18d3c581905e0d54b41224ccaa7047497233584dfd8d8daf162` | 33161 | `/home/hatch/workspace/vaos-ruling-session-pack-2026-12-15/JAY-RULINGS-2026-12-15.md` |
| 224 | `vaos-ruling-session-pack-2026-12-15/RECEIPT.md` | `59d804620a3bf133176147a24a3426e9bbb7d05d064e49a9bcfdad4d9afd9219` | 5081 | `/home/hatch/workspace/vaos-ruling-session-pack-2026-12-15/RECEIPT.md` |
| 225 | `vaos-sandbox-staging-cure-2026-12-31/RECEIPT.md` | `088862db6c0e33210f4b5451c10e2ad1c5092a03ed2866020df25d42fdcdeb84` | 5947 | `/home/hatch/workspace/vaos-sandbox-staging-cure-2026-12-31/RECEIPT.md` |
| 226 | `vaos-seat-calibration-2026-12-26/RECEIPT.md` | `378e963b10bc58ee65732ee9f6e2d1d81a88d001c250e25418477949658d981f` | 3939 | `/home/hatch/workspace/vaos-seat-calibration-2026-12-26/RECEIPT.md` |
| 227 | `vaos-seat-failover-2026-12-30/RECEIPT.md` | `8e1abce86dbe94129d8f81c64fafd69b5966b3eb66547185c39e38b0d4941836` | 5197 | `/home/hatch/workspace/vaos-seat-failover-2026-12-30/RECEIPT.md` |
| 228 | `vaos-seat-review-form/BUNDLE-CHAIN-STANDARD-ADDENDUM-2026-12-30.md` | `505cb1d49dedf37cb213a7a9343946e6964b8e2a9969298c19c6c109c2b16a85` | 5300 | `/home/hatch/workspace/vaos-seat-review-form/BUNDLE-CHAIN-STANDARD-ADDENDUM-2026-12-30.md` |
| 229 | `vaos-seat-review-form/BUNDLE-EXCERPT-RULE-ADDENDUM-2026-12-29.md` | `035fb2dfd278c5d81b27c02740cba06c5c9c9f704ec79e19edffa3300d4bf4a6` | 5600 | `/home/hatch/workspace/vaos-seat-review-form/BUNDLE-EXCERPT-RULE-ADDENDUM-2026-12-29.md` |
| 230 | `vaos-seat-review-form/BUNDLE-LINTER-ADDENDUM-2026-12-30.md` | `b424dcf2a54c1d24320f3c621300c2c1ba816ec05b66616d02d3e0d578edd83f` | 2629 | `/home/hatch/workspace/vaos-seat-review-form/BUNDLE-LINTER-ADDENDUM-2026-12-30.md` |
| 231 | `vaos-seat-review-form/CHANGE-RECEIPT.md` | `4bafc6d14a609705bfa11f1d0c805d8f1d4ecaf54e43251fa329c67fa283890e` | 11919 | `/home/hatch/workspace/vaos-seat-review-form/CHANGE-RECEIPT.md` |
| 232 | `vaos-seat-review-form/PROPOSED-AMENDMENT-MATERIALITY-2026-12-27.md` | `b01e677ad939265e6e46003e35b18d75f841715e42308c13ec65dd4af27d97de` | 13987 | `/home/hatch/workspace/vaos-seat-review-form/PROPOSED-AMENDMENT-MATERIALITY-2026-12-27.md` |
| 233 | `vaos-seat-review-form/REVIEW-FORM.md` | `c1b14445741bc28fdc77dbb8f115300e3cafdd21328717640c03d1b05269093f` | 7852 | `/home/hatch/workspace/vaos-seat-review-form/REVIEW-FORM.md` |
| 234 | `vaos-seat-review-form/ROSTER-AMENDMENT-2026-12-27.md` | `f5a80ef68cd43337d67f0e47f6550bf04c4a4a6ac412e4915347b36e40fc22ce` | 2522 | `/home/hatch/workspace/vaos-seat-review-form/ROSTER-AMENDMENT-2026-12-27.md` |
| 235 | `vaos-seat-review-form/ROSTER-AMENDMENT-2026-12-30.md` | `8273218d097782bfab146f0e12d2af46ea853a8e7802a4ebf615fdaba6f0e02b` | 3542 | `/home/hatch/workspace/vaos-seat-review-form/ROSTER-AMENDMENT-2026-12-30.md` |
| 236 | `vaos-seat-review-form/ROSTER-AMENDMENT-DRAFT-2026-12-30.md` | `dc7f9a436824fa55db63a2f6ce366ac9e4c14104e05bbcf31ff504a125156a40` | 4686 | `/home/hatch/workspace/vaos-seat-review-form/ROSTER-AMENDMENT-DRAFT-2026-12-30.md` |
| 237 | `vaos-seat-review-form/SHORT-FORM-CLOSURE-INSTRUMENT-APPROVAL-2026-12-31.md` | `afb0305028045ce54d1af19f9e80c03d45e6482d29fbfde6d92ae161e54f57ae` | 1557 | `/home/hatch/workspace/vaos-seat-review-form/SHORT-FORM-CLOSURE-INSTRUMENT-APPROVAL-2026-12-31.md` |
| 238 | `vaos-seat-review-form/build_delta_bundle.py` | `11324e68453590345159fd353c333bf342fc071a09b1d61b49212a16ebad6ddb` | 30844 | `/home/hatch/workspace/vaos-seat-review-form/build_delta_bundle.py` |
| 239 | `vaos-seat-review-form/lint_bundle.py` | `1889d22e047343daf6c1118859538990c60459ecb4f2c4537daf3975dc5d973f` | 46185 | `/home/hatch/workspace/vaos-seat-review-form/lint_bundle.py` |
| 240 | `vaos-seat-review-form/seat-call.sh` | `611915d940b978ef919e71af9ab7e43edbf50e673dfbe1cf7f1b74638eaf133b` | 6307 | `/home/hatch/workspace/vaos-seat-review-form/seat-call.sh` |
| 241 | `vaos-session-preflight-2026-12-15/ANCHOR-RECEIPT.md` | `2cb72c9f3bba6d29e9f2b67d46b38c80f25aec9763a9c48b963a0e815c26ae58` | 4457 | `/home/hatch/workspace/vaos-session-preflight-2026-12-15/ANCHOR-RECEIPT.md` |
| 242 | `vaos-session-preflight-2026-12-15/ATTESTATION-RECEIPT.md` | `a271fb184aa8aa5f0d84e6c484f4814718b0d9f84482722b7c986fa1950bc11e` | 3138 | `/home/hatch/workspace/vaos-session-preflight-2026-12-15/ATTESTATION-RECEIPT.md` |
| 243 | `vaos-session-preflight-2026-12-15/FILLED-BINDING-RECEIPT.md` | `1932fae277962aea0e4ef4087604f558a2b961fce6ab204db3c294c169b28463` | 3097 | `/home/hatch/workspace/vaos-session-preflight-2026-12-15/FILLED-BINDING-RECEIPT.md` |
| 244 | `vaos-session-preflight-2026-12-15/MANIFEST-ANCHOR-RECEIPT.md` | `ff08f19d5fd532496a962bdf41315192b8cb1df17d7183335b8ea999fe29f44f` | 4189 | `/home/hatch/workspace/vaos-session-preflight-2026-12-15/MANIFEST-ANCHOR-RECEIPT.md` |
| 245 | `vaos-session-preflight-2026-12-15/RECEIPT.md` | `9cb39f7364b1e6cea62a438b7a4ac22d7e093f1008e1bb6eec69078fb759b221` | 1856 | `/home/hatch/workspace/vaos-session-preflight-2026-12-15/RECEIPT.md` |
| 246 | `vaos-session-preflight-2026-12-15/SIGNED-ANCHOR-RECEIPT.md` | `cbbddf7b6082385a7085b977626652c56584c2c3c690c97d56cce750cbc37bf2` | 2829 | `/home/hatch/workspace/vaos-session-preflight-2026-12-15/SIGNED-ANCHOR-RECEIPT.md` |
| 247 | `vaos-session-preflight-2026-12-15/TRANSCRIPT-RECEIPT.md` | `a5c09753990cf3d8dcfa5f029d20fbee7da2e114fc777e586b21620a234eded1` | 4979 | `/home/hatch/workspace/vaos-session-preflight-2026-12-15/TRANSCRIPT-RECEIPT.md` |
| 248 | `vaos-session-runner-2026-12-15/RECEIPT.md` | `9132ba05dab90c9d0c9a48679caf71ba82cc7f613ba337ff127da33b556b19ea` | 6070 | `/home/hatch/workspace/vaos-session-runner-2026-12-15/RECEIPT.md` |
| 249 | `vaos-shasum-divergence-2026-12-14/RECEIPT.md` | `90aa13fe95b5448ec9817a452350f0eb540c1d88e3cf86a1ced2b7552fefd31a` | 3675 | `/home/hatch/workspace/vaos-shasum-divergence-2026-12-14/RECEIPT.md` |
| 250 | `vaos-silence-death-reports-2026-12-17/RECEIPT.md` | `ee13253ea041713cf28dd2fce669b9df9183a416045f277d2b52bf506feb7835` | 2316 | `/home/hatch/workspace/vaos-silence-death-reports-2026-12-17/RECEIPT.md` |
| 251 | `vaos-socket-probe-2026-12-15/RECEIPT.md` | `61242953060998fcd14c01896aa38d3761b6160b802218ef90bf79b713877655` | 4323 | `/home/hatch/workspace/vaos-socket-probe-2026-12-15/RECEIPT.md` |
| 252 | `vaos-sv12-fsfc-slice-2026-12-14/RECEIPT.md` | `5d5cfbf21d3b8d9ada6205f545caf663d02c07e11531f8ede5509999404e9729` | 1870 | `/home/hatch/workspace/vaos-sv12-fsfc-slice-2026-12-14/RECEIPT.md` |
| 253 | `vaos-t3-tripwire-2026-12-25/RECEIPT.md` | `2285a6ad69e5fd356b82b4fbcd933698f08591a9c415c7924d683b983f7053e5` | 14306 | `/home/hatch/workspace/vaos-t3-tripwire-2026-12-25/RECEIPT.md` |
| 254 | `vaos-tester-packet-refresh-2026-12-15/RECEIPT.md` | `4971f7c6874eb65b85f1c9ba3e54f3231f23baace2065d09b7f5c750690c56d0` | 2153 | `/home/hatch/workspace/vaos-tester-packet-refresh-2026-12-15/RECEIPT.md` |
| 255 | `vaos-th-delta20-2026-12-30/RECEIPT.md` | `292a8ce89e0e56fdf8c0c0337616e2c03f774c566976986fcba87fc5b81fb0fb` | 5374 | `/home/hatch/workspace/vaos-th-delta20-2026-12-30/RECEIPT.md` |
| 256 | `vaos-transition-gate-refresh-22-2026-12-15/RECEIPT.md` | `73d1455aec8d73b9856150c298cdf172807cdba19affdc137db2ddda1787b783` | 1058 | `/home/hatch/workspace/vaos-transition-gate-refresh-22-2026-12-15/RECEIPT.md` |
| 257 | `vaos-transition-refresh-2026-12-15/RECEIPT.md` | `268d0f3ee31047407f44af93ce9defe82c28de94ba2cdc09a29fa102927012d0` | 2466 | `/home/hatch/workspace/vaos-transition-refresh-2026-12-15/RECEIPT.md` |
| 258 | `vaos-unpaired-alarm-2026-12-15/RECEIPT.md` | `ef7d8476078466768f7f5bf6819debdb0878a191788cc6bfd9c06af2f5433f05` | 4953 | `/home/hatch/workspace/vaos-unpaired-alarm-2026-12-15/RECEIPT.md` |
| 259 | `vaos-venv-wrapper-2026-12-15/RECEIPT.md` | `373ab260796512e6f64e74b8f104c5c7d9ea7dace816a0d427ae14d040464429` | 2733 | `/home/hatch/workspace/vaos-venv-wrapper-2026-12-15/RECEIPT.md` |
| 260 | `vaos-voice-bridge-next-plan/SEED-RECEIPT.md` | `a684b37c71dec0ab311392800b7fd777c8c63f2a8ff0ce17c1119ee14a55cafa` | 2222 | `/home/hatch/workspace/vaos-voice-bridge-next-plan/SEED-RECEIPT.md` |
| 261 | `vaos-vote-cures-2026-12-30/RECEIPT.md` | `0e5545a7ec5d89a08531b2ade4648992dd873db62dc9dc5f6fb604b0c68e87f3` | 12137 | `/home/hatch/workspace/vaos-vote-cures-2026-12-30/RECEIPT.md` |
| 262 | `vaos-vote-cures2-2026-12-30/RECEIPT.md` | `39eea47054ffd52a7dc7b3eab79f16eaf84b74d6c1d196a3b41bb80f0ac300f7` | 8417 | `/home/hatch/workspace/vaos-vote-cures2-2026-12-30/RECEIPT.md` |
| 263 | `vaos-watchdog-chain-2026-12-15/RECEIPT.md` | `544efbd1cc5dfed709a5c0b7d0e80491aeb9b938316ee80d67445a60ab78b7db` | 4514 | `/home/hatch/workspace/vaos-watchdog-chain-2026-12-15/RECEIPT.md` |
| 264 | `vaos-watchdog-harden-2026-12-15/RECEIPT.md` | `a4283b1839c37895a4d7cae8fe661f27e42be852674b3e14ff5d2cfdb24bf8b7` | 4359 | `/home/hatch/workspace/vaos-watchdog-harden-2026-12-15/RECEIPT.md` |
| 265 | `vaos-watchdog-history-packets-2026-12-15/RECEIPT.md` | `44c5ac7b39480160cbe3f588f85d97f22533335e6d15be0f569584bc86206d97` | 4531 | `/home/hatch/workspace/vaos-watchdog-history-packets-2026-12-15/RECEIPT.md` |
| 266 | `vaos-watchdog-probe-2026-12-15/RECEIPT.md` | `e56726da9aa1a3a49bfb2fbf11495b441313ef21f0b2a0289725800aee3e28e7` | 3626 | `/home/hatch/workspace/vaos-watchdog-probe-2026-12-15/RECEIPT.md` |
| 267 | `vaos-weekly-suite-canary-2026-12-15/RECEIPT.md` | `7c8e600fa0f522148643f0e37d75e7cf1b06f59bc4f9703d6e993f471532b018` | 4135 | `/home/hatch/workspace/vaos-weekly-suite-canary-2026-12-15/RECEIPT.md` |
| 268 | `vaos-widen-any-moment-2026-12-14/RECEIPT.md` | `ca17d00cfb0d06b4043f0db634ea7c5b051c9b73530497d41a207b3846fdaaf2` | 2287 | `/home/hatch/workspace/vaos-widen-any-moment-2026-12-14/RECEIPT.md` |
| 269 | `vaos-wiring-d5-round5-2026-12-30/RECEIPT.md` | `ae93c815bd697cc994b4ee3f9539bb72e9f60c3fb8df5a70ab0e20e4f11bf41d` | 10265 | `/home/hatch/workspace/vaos-wiring-d5-round5-2026-12-30/RECEIPT.md` |
| 270 | `vaos-wiring-d5-round6-2026-12-30/RECEIPT.md` | `51b6b5b8a7a36943f55deba009d85d2f73b55c4f6c3e35a789d03f507b05ac26` | 8471 | `/home/hatch/workspace/vaos-wiring-d5-round6-2026-12-30/RECEIPT.md` |
| 271 | `vaos-wiring-d5-round7-2026-12-30/RECEIPT.md` | `b7ca1d612ac78864028b58df8a12ef75837fac8d1d4ae81aa0d7dcb7a7c0a6fc` | 9791 | `/home/hatch/workspace/vaos-wiring-d5-round7-2026-12-30/RECEIPT.md` |
| 272 | `vaos-wiring-d5-round8-2026-12-30/RECEIPT.md` | `557f7d6317a7d29a72c53a2209224d771bb705cd91df7c48292b6686766e3dcc` | 16843 | `/home/hatch/workspace/vaos-wiring-d5-round8-2026-12-30/RECEIPT.md` |
| 273 | `vaos-wiring-delta35-2026-12-30/RECEIPT.md` | `f8c9afc344505f4794665b9d92299940302da4daab9bb3dce29df0ac3dc2be3e` | 9980 | `/home/hatch/workspace/vaos-wiring-delta35-2026-12-30/RECEIPT.md` |
| 274 | `vaos-wiring-delta36-2026-12-30/RECEIPT.md` | `6d2ee74c01f184467625f6588d469609d39aa4a25d3aaff53570e144ae2fdbeb` | 11193 | `/home/hatch/workspace/vaos-wiring-delta36-2026-12-30/RECEIPT.md` |
| 275 | `vaos-wiring-delta37-2026-12-30/RECEIPT.md` | `1639f961e8adae524b85adcb4e57be5738b23c11660b153a5634c693abaa0158` | 9630 | `/home/hatch/workspace/vaos-wiring-delta37-2026-12-30/RECEIPT.md` |
| 276 | `vaos-wiring-delta38-2026-12-30/RECEIPT.md` | `5d186aea7892aadc440b77cde7c70b3e83def30f07b3df8c59547a974e41f011` | 10853 | `/home/hatch/workspace/vaos-wiring-delta38-2026-12-30/RECEIPT.md` |
| 277 | `vaos-wiring-delta39-2026-12-30/RECEIPT.md` | `6fe8b72da74071af54e321f2ac09561ee9d51cfd1ed16c69c6f8617253cac57b` | 10731 | `/home/hatch/workspace/vaos-wiring-delta39-2026-12-30/RECEIPT.md` |
| 278 | `vaos-wiring-delta40-2026-12-30/RECEIPT.md` | `88b10d83fa9e6c33a421a36ce413191868ccbf1c6dbc9ab745ab5e0416b09f26` | 10330 | `/home/hatch/workspace/vaos-wiring-delta40-2026-12-30/RECEIPT.md` |
| 279 | `vaos-wiring-delta41-2026-12-30/RECEIPT.md` | `961b721da00304d6eaf1829bb79a4aad26c1a4fa7f1cb97f48c0ee3ce658d19f` | 12166 | `/home/hatch/workspace/vaos-wiring-delta41-2026-12-30/RECEIPT.md` |
| 280 | `vaos-wiring-delta42-2026-12-30/RECEIPT.md` | `7a65aefcf8c4ee6578e53c82a823bd6ab601f194ad2c631f11619bf6dc326272` | 9044 | `/home/hatch/workspace/vaos-wiring-delta42-2026-12-30/RECEIPT.md` |
| 281 | `vaos-wiring-finish-2026-12-30/RECEIPT.md` | `5b299ac47ca62909f62a8d247ca5a22f0cd25a5ac935fdcd8ea988d817b0faf1` | 8755 | `/home/hatch/workspace/vaos-wiring-finish-2026-12-30/RECEIPT.md` |
| 282 | `vaos-wiring-shortform-closure-2026-12-31/RECEIPT.md` | `a24b74f7c32603de4f23645069a629f4ba2b03b4f78799c14b610cd5159bda88` | 34686 | `/home/hatch/workspace/vaos-wiring-shortform-closure-2026-12-31/RECEIPT.md` |
| 283 | `vaos-xirx-slice-2026-12-14/RECEIPT.md` | `b78aaf3aec7e64820a91d729555f10796a38c7fdb97b659d3b72de1c19c8f69b` | 1903 | `/home/hatch/workspace/vaos-xirx-slice-2026-12-14/RECEIPT.md` |
