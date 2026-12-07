# Migration source — live Desktop main (`bhrumom/gpui-fabushi`)

Status: active / incomplete (policy and source snapshot are not final acceptance)
Canonical Spec: `docs/specs/gpui-fabushi-main-ios-parity.md`
Machine authority: `manifests/desktop-main-authority.json`

- Desktop repository: `bhrumom/gpui-fabushi` (GitHub repo ID `1449467779`, renamed from `bhrumom/gpui-telegram`)
- Desktop live branch: `main` (`authorityPinMode: "fixed-baseline"` per user directive `2026-12-07T01:46:00Z`)
- Desktop fixed baseline snapshot at `2026-12-07`: `Fabushi v2.7.1` (`f4dbe5462d3236ce1b3a736b5915e49bda4c3265`, annotated tag `v2.7.1` object SHA `a2c96cada113fa06ae2b6391166b66d18b72785a` tagged `2026-12-07T01:42:35Z`; latest published GitHub Release `v2.7.0`)
- Desktop snapshot root tree: `b3c4d39606b4294f813e1af5339aced359d7d4c4`
- Desktop tracked inventory at this snapshot: `12,343` blobs (`3,769` `crates/**` across 30 directories = `10` vendored + `11` pending Milestone B mobile crates + `9` excluded desktop/server/CLI/WASM/retired crates; `7,713` `inherited/**`; `861` root/docs/scripts/sdk/tests/vendor), `0` gitlinks
- Target repository: `fabushiios/fabushi-ios` (historical redirects: `fabushi-ios/fabushi-ios`, `bhrumom/fabushi-ios`)
- Target Milestone B release: `Fabushi iOS v2.7.1` (`MARKETING_VERSION: 2.7.1`, `CURRENT_PROJECT_VERSION: 36`, advancing from Milestone A `2.0.0` build `35`); Milestone C targets full vendored crate migration and `IOS-MAIN-AC-01..21` closure

Never parse this Markdown for an authoritative SHA. Each migration/validation/acceptance cycle reads the JSON machine lock (`manifests/desktop-main-authority.json`) and strictly verifies the exact pinned upstream commit SHA, root tree SHA, non-truncated tracked inventory, and SHA-256 tree digests (in `fixed-baseline` mode, advancing upstream `main` commits are logged informatively without invalidating the user-locked `v2.7.1` baseline).

Naming and historical lineage notes:
- `bhrumom/gpui-telegram` is the previous slug of `bhrumom/gpui-fabushi` (same repo ID `1449467779`); its prior `v1.6.15` (`2ca3fffd32c9cb5b9aa8b7c4d5092b6b901914d2`) parity spec is superseded at `docs/specs/gpui-telegram-main-ios-parity.md`.
- `bhrunom/gpui-telegram` returns HTTP 404 (`users/bhrunom` does not exist) and is a verified 1-character typo for `bhrumom/gpui-fabushi`.
- `bhrum/gpui-telegram` (archived `v1.3.0`, `b436dcdca2c05584dd522301a3201441fb3b4e0e`) is an archived intermediate mirror referenced by historical unmerged PR #11/#12 and is historical/research only.
- `bhrumom/fabushi-desktop` (`78d076cb8cc7d1ec157974cb9e91df9f599f0a71`, tree `849eddbff71592e72b3b2389ddd1372fb0320055`) is the legacy Electron predecessor whose domain crates were absorbed verbatim into `bhrumom/gpui-fabushi/inherited/`; its superseded parity spec remains at `docs/specs/fabushi-desktop-main-ios-parity.md`.
- Previous PR #20 SHA `798cf51d96cb1cb98cf657af212bb47274ccb701` and its 7,943-row inventory are historical only; old MIGRATION_SOURCE notes are archived at `docs/history/ios-migration-source-pr20-2026-10-08.md`. Grok and unmerged Desktop PRs are not alternative authorities. iOS maintains its standalone Coordinator/Host/Runner, iOS-owned vendored pure-Rust core (`source/desktop_core/`), and native Apple platform replacements; no shared runtime repository is introduced.

Full source and product migration is incomplete until all `IOS-MAIN-AC-01..21` gates are independently evidenced on final exact HEAD. No stale success artifact, local-only claim, or policy-only commit can replace that verification.
