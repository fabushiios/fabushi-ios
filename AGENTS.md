# Fabushi iOS — Agent Instructions

Repository: fabushiios/fabushi-ios (not historical redirects fabushi-ios/fabushi-ios or bhrumom/fabushi-ios).

## Mandatory active authority

The **only live desktop product/architecture upstream** is `bhrumom/gpui-fabushi` branch `main` (GitHub repository ID `1449467779`, renamed from `bhrumom/gpui-telegram`), **fixed-baseline pinned** per user directive (`2026-12-07T01:46:00Z`, `authorityPinMode: "fixed-baseline"`) at annotated tag Fabushi `v2.7.1` (`a2c96cada113fa06ae2b6391166b66d18b72785a`; exact pinned commit `f4dbe5462d3236ce1b3a736b5915e49bda4c3265`, root tree `b3c4d39606b4294f813e1af5339aced359d7d4c4`, `12343` blobs: `3769` `crates/**` across 30 directories + `7713` `inherited/**`, `0` gitlinks). The canonical iOS migration Spec is `docs/specs/gpui-fabushi-main-ios-parity.md` and the machine lock is `manifests/desktop-main-authority.json`.

- Note on upstream naming & lineage: `bhrumom/gpui-telegram` is the previous slug of `bhrumom/gpui-fabushi` (same repo ID `1449467779`, HTTP redirect). `bhrunom/gpui-telegram` is a verified HTTP 404 1-character typo for `bhrumom/gpui-fabushi`. `bhrum/gpui-telegram` (archived `v1.3.0` mirror), `bhrumom/fabushi-desktop` (`78d076cb8cc7d1ec157974cb9e91df9f599f0a71`, legacy Electron predecessor absorbed into `bhrumom/gpui-fabushi/inherited/`), and PR #11/#12/#20 are historical/lineage references only.

1. Read this AGENTS.md and the canonical iOS Spec before product-affecting work.
2. Resolve Desktop main (`bhrumom/gpui-fabushi@main`) and iOS branch exact HEADs; read Desktop root AGENTS.md, current project specs/contracts, then current shipping owners and CI oracles.
3. Treat PR #11, PR #12, PR #20, archived `bhrum/gpui-telegram`, legacy `bhrumom/gpui-telegram` v1.6.15 lock, Grok and unmerged Desktop PRs as historical/research only. Their old SHA, ledger count and green jobs do not prove current main parity.
4. Distinguish Desktop requirement-only planned work, ledger-locked compatibility types (MTProto/TON), and upstream/external stubs from real shipping implementation; both remain in final scope, but neither may be fabricated as implemented/verified.
5. Rebaseline all selected source and full tracked inventory against Desktop main; propagate owner/contract impacts, don't silently keep old verified rows.
6. Existing-owner-first: unified Fabushi shell/conversation/transcript/composer/profile/settings/Agent Studio/Workflows/Billing & Usage/Community/Content Hub/My Creations/Remote/Offline `.fapp` & Online Mini Apps/Marketplace (6 concrete Swift 6 modules, 42 Rust host JSON-RPC namespaces, target `v2.7.1` build `36`) and typed capability differences. Preserve Coordinator/Host/Runner, canonical security/state and lifecycle boundaries. Do not introduce a second app, duplicate workspace, or shared Desktop/iOS runtime repository (iOS-owned pure-Rust domain crates vendored inside `source/desktop_core/` form the canonical standalone iOS runtime with zero external Desktop checkout/repo dependency).
7. Port product responsibility/effect, not filenames; use SwiftUI/UIKit/Apple native mechanisms (Apple HIG) where required; the source for all build/runtime inputs is 100% iOS-owned.
8. Blocker != complete. All required GitHub Actions and native-device/signed/TestFlight/release checks need exact-head proof, non-skipped steps and artifact digests.

## Spec-first development

**Discover -> Spec -> Architecture/Plan -> Implement -> Verify -> Spec Compliance Review -> Integrate/Deliver.** Read `docs/specs/spec-first-ai-development.md`. Repair an absent/stale contract before coding. No deletion, warning downgrade or assertion relaxation to make CI green.

## Build/test policy

All executable builds, tests, linters, generators, validators, benchmarks and acceptance run **only in GitHub Actions or a user-authorized remote runtime**, never local Mac/Windows or assistant container. Read-only investigation, Git/API editing are permitted. Missing runner/account/device/signing = blocked, not passed.

The full completion bar is IOS-MAIN-AC-01..21 in the active Spec. Current source acceptance requires Desktop main SHA at the start **and end** of the gate, matching Git root tree/authority lock, exact iOS SHA, successful real shipping paths, and independent evidence review.
