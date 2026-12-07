# Fabushi iOS

Standalone native Apple HIG iOS/iPadOS product aligned with the canonical Fabushi Desktop **main** architecture (`bhrumom/gpui-fabushi`, `Fabushi v2.7.1`), owned and built entirely in **`fabushiios/fabushi-ios`**. Legacy lineage descends from `bhrumom/gpui-telegram` (previous repository slug of `bhrumom/gpui-fabushi`, repo ID `1449467779`), `bhrumom/fabushi-desktop` (`78d076cb8cc7d1ec157974cb9e91df9f599f0a71`, absorbed into `bhrumom/gpui-fabushi/inherited/`), historical `bhrumom/fabushi`, archived mirror `bhrum/gpui-telegram` (`v1.3.0`), and PR #11/#12/#20, none of which are live completion authorities. Note: `bhrunom/gpui-telegram` is a verified HTTP 404 typo.

- Target repository: `fabushiios/fabushi-ios` (historical redirects: `fabushi-ios/fabushi-ios`, `bhrumom/fabushi-ios`)
- Live upstream: `bhrumom/gpui-fabushi@main` (`Fabushi v2.7.1`, commit `f4dbe5462d3236ce1b3a736b5915e49bda4c3265`)
- Default server endpoint: `https://connect.ombhrum.com` (user-configurable self-hosted server; zero Telegram servers)
- Canonical migration Spec: `docs/specs/gpui-fabushi-main-ios-parity.md`
- Machine authority lock: `manifests/desktop-main-authority.json`
- Current Milestone B target release: `v2.7.1` (build `36`) — building on Milestone A (`v2.0.0`, build `35`) with all 6 Swift 6 native Apple HIG modules (`Auth`, `Security`, `Messaging`, `AgentStudio` + Workflows, `Platform` + Billing/UsageRings/Offline `.fapp` Store, `CommunityHub` + Content Hub + My Creations), 42 Rust C-ABI JSON-RPC namespaces, v2.6.0–v2.6.2 IM parity, and Official Remote MCP `/mcp` Connectors Gateway; Milestone C tracks full vendored crate convergence and `IOS-MAIN-AC-01..21` closure.

Only GitHub Actions or a user-approved remote runtime runs executable build/test/validation. No shared Fabushi runtime repository or external Desktop source checkout is required at iOS build/runtime — all vendored pure-Rust core crates (`source/desktop_core/`), C-ABI host bridge (`source/host/`), and SwiftUI/UIKit sources (`mobile/ios/`) are 100% iOS-owned.
