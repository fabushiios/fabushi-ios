# Fabushi Desktop main (`bhrumom/gpui-fabushi`) -> Fabushi iOS Native Product Parity Specification

Status: active
Spec ID: IOS-GPUI-FABUSHI-MAIN-001
Revision: 2
Updated: 2026-12-07
Target Repository: fabushiios/fabushi-ios (historical redirects: fabushi-ios/fabushi-ios, bhrumom/fabushi-ios)
Milestone A Delivered Release: Fabushi iOS v2.0.0 (`MARKETING_VERSION: 2.0.0`, `CURRENT_PROJECT_VERSION: 35`)
Milestone B Active Release Target: Fabushi iOS v2.7.1 (`MARKETING_VERSION: 2.7.1`, `CURRENT_PROJECT_VERSION: 36`)
Canonical Policy: this file, `AGENTS.md`, `manifests/desktop-main-authority.json`
Superseded Specs: `docs/specs/gpui-telegram-main-ios-parity.md`, `docs/specs/fabushi-desktop-main-ios-parity.md`, `docs/specs/fabushi-desktop-pr20-ios-architecture-parity.md`
Historical Lineage: `bhrumom/gpui-telegram` (previous slug of `bhrumom/gpui-fabushi`, repo ID `1449467779`), `bhrumom/fabushi-desktop@78d076cb8cc7d1ec157974cb9e91df9f599f0a71` (absorbed into `bhrumom/gpui-fabushi/inherited/`)

---

## 1. Context, Goal & Live Authority (`IOS-MAIN-AUTH-01..08`)

### 1.1 Context & Problem
The live Desktop product upstream (`bhrumom/gpui-telegram`, repo ID `1449467779`) was renamed to **`bhrumom/gpui-fabushi`** and advanced from `v1.6.15` (`19` crates) through **`Fabushi v2.7.1`** (`30` `crates/*` directories, `34` workspace members), adding production HTTPS/WSS transport at **`https://connect.ombhrum.com`**, the unified `fabushi_harness` kernel, installable offline `.fapp` Mini-Apps (`sdk/mobile/ios/FabushiAppHost` + `mobile_ffi.rs`), zero-token durable workflows & cron (`FabushiWorkflowService`), Paid Subscriptions/Usage/Quotas & Link-Subscription OAuth/DPoP (`fabushi_subscription`), embedded ATProto/Bluesky Community & Apple Content Hub (`catalog`/`creations`), IM v2.6.0–v2.6.2 parity, and Official Remote MCP `/mcp` Connector Gateway (`v2.7.1`). Meanwhile, `fabushiios/fabushi-ios` accumulated four unmerged frontier branches (`feat/m2-apple-hig-shell-auth` + parallel siblings `feat/m3`, `feat/m4`, `feat/m5`) still locked to `v1.6.15` and plaintext `http://34.46.77.133:8080`. Per `docs/specs/spec-first-ai-development.md`, this Specification cuts over canonical iOS authority to **`bhrumom/gpui-fabushi` branch `main`** before integration and feature-parity implementation proceed.

### 1.2 Goal
Build, verify, and release a standalone, 100% iOS-owned, Apple HIG-native iOS/iPadOS edition (`Fabushi`, `com.ombhrum.fabushi`) achieving full applicable product parity with **`bhrumom/gpui-fabushi@main` (`Fabushi v2.7.1`)** across staged milestones:
- **Milestone A (`v2.0.0`, build `35` — merged)**: Unified M2+M3+M4+M5 onto one integrated Swift 6 Apple HIG application registering 5 concrete modules (`Auth`, `Security`, `Messaging`, `AgentStudio`, `Platform`) + Browser route, cut over default transport to HTTPS (`https://connect.ombhrum.com`), fixed Swift 6 / Calls decode / `bot-browser` CI issues, rebaselined authority to `bhrumom/gpui-fabushi@f4dbe546`, and shipped verified CI + Release (`ios-release.yml`) + dual-target signing (`ios-store-delivery.yml`).
- **Milestone B (`v2.7.1`, build `36` — active delivery)**: Delivers all 5 `v2.7.1` product parity pillars across 6 concrete Swift 6 modules (`Auth`, `Security`, `Messaging`, `AgentStudio` + Workflows, `Platform` + Billing/UsageRings/Offline `.fapp`, `CommunityHub` + Content Hub + My Creations) and 42 Rust host JSON-RPC namespaces: (1) App Store Guideline 3.3.2-compliant offline `.fapp` Mini-App core + `FabushiAppHost` (`fabushi-app://`) + all 7 v2.6.1 `WKWebView` fixes, (2) Subscriptions, Dual `UsageRings`, StoreKit 2 server receipt verification (`POST /api/v1/billing/iap/verify`), & Link-Subscription OAuth/PKCE + Paste-Redirect Fallback, (3) Zero-Token Durable Workflows, 5-field Cron, `HumanCheckpoint` resume, & Official Remote MCP `/mcp` Connectors Gateway + `mcp.listAudit`, (4) Embedded ATProto/Bluesky Community, Content Hub (`books`/`music`/`games`/`appstore`/`marketplace`), & My Creations, and (5) IM v2.6.0–v2.6.2 polish (HTTP 200 Auth 2FA, `Document`/`Audio` captions, unified click/hold voice capture + explicit opt-in STT, streaming bot drafts, and zero-Telegram brand hygiene).
- **Milestone C (Final Release Closure)**: Complete vendored migration of the 11 pending `v2.7.1` mobile crates & retirement of legacy `gpui_telegram_coding`/`magpie_gateway`, burn down all 22 legacy Stratum A `-skip-testing` flags (`0` skipped tests), purge legacy Stratum A/B dead code, regenerate `fileLedgerMode: "current-main-complete"`, complete `NOTICE.md`/provenance clearance, and close all applicable `IOS-MAIN-AC-01..21` gates.

### 1.3 Live Authority Pin & Naming Reconciliation
- **Primary Live Desktop Authority**: `bhrumom/gpui-fabushi` (GitHub repository ID `1449467779`), branch **`main`**, **fixed-baseline pinned** (`"authorityPinMode": "fixed-baseline"`, `"pinnedByUserDirective": "2026-12-07T01:46:00Z"`) at **`Fabushi v2.7.1`** (`f4dbe5462d3236ce1b3a736b5915e49bda4c3265`).
- **Locked Baseline Snapshot (`2026-12-07`)**:
  - Tag / Version: **`Fabushi v2.7.1`** (annotated tag `refs/tags/v2.7.1` object SHA `a2c96cada113fa06ae2b6391166b66d18b72785a` tagged `2026-12-07T01:42:35Z`; latest published GitHub Release `Fabushi v2.7.0`, tag object `07dd0d0228e3d22ca78278ae92397a06f086220a`)
  - Commit SHA: `f4dbe5462d3236ce1b3a736b5915e49bda4c3265`
  - Root Tree SHA: `b3c4d39606b4294f813e1af5339aced359d7d4c4`
  - Non-truncated Tracked Inventory: **`12,343` blobs** (`3,769` under `crates/**` across 30 directories + `7,713` under `inherited/**` + `861` root/docs/scripts/sdk/tests/vendor), **`0` gitlinks**.
  - Tree Digests: `fullTreeSha256 = bcad7852b80938f867f041e0860b8f719f3c2b585d06ef7a177f21af2e86c2cc`, `selectedTreeSha256 = f525bcde69fac0833ce513cccf3670870db8fe219d7a841f38f993424a61558a`.
- **Verified Naming & Historical Lineage Notes**:
  - `bhrumom/gpui-telegram` -> previous repository slug of `bhrumom/gpui-fabushi` (same repo ID `1449467779`; superseded spec at `docs/specs/gpui-telegram-main-ios-parity.md`).
  - `bhrunom/gpui-telegram` -> **HTTP 404** (`users/bhrunom` does not exist; verified 1-character typo). Never accepted as an authority slug.
  - `bhrum/gpui-telegram` (repo ID `1456601492`, `archived: true`, `v1.3.0` `b436dcdca2c05584dd522301a3201441fb3b4e0e`) -> historical/research mirror only.
  - `bhrumom/fabushi-desktop` (repo ID `1375312893`, `78d076cb8cc7d1ec157974cb9e91df9f599f0a71`, tree `849eddbff71592e72b3b2389ddd1372fb0320055`) -> legacy Electron predecessor absorbed into `bhrumom/gpui-fabushi/inherited/`; superseded spec at `docs/specs/fabushi-desktop-main-ios-parity.md`.
- **Machine Authority Lock**: `manifests/desktop-main-authority.json` (schema v3, `authorityPinMode: "fixed-baseline"`). Never parse Markdown for an authoritative SHA.

### 1.4 Authority Protocol (`IOS-MAIN-AUTH-01..08`)
- **`IOS-MAIN-AUTH-01`**: Verify `bhrumom/gpui-fabushi` exact commit and root tree at the start of every CI/acceptance cycle together with exact iOS `IOS_EXPECTED_HEAD`. In `"fixed-baseline"` mode, strictly verify via GitHub API (`GET /repos/bhrumom/gpui-fabushi/commits/<locked_commit>`) and exact checkout that `<locked_commit>` exists with matching `sha` and `commit.tree.sha == rootTreeSha`.
- **`IOS-MAIN-AUTH-02`**: Read Desktop root `AGENTS.md`, `Cargo.toml`, `PROJECT.md`, active PRDs/contracts, shipping owners, and CI oracles; strictly distinguish real shipping behavior from ledger-locked compatibility types (`mtproto/*`, on-chain `wallet/*`) and planned/external blockers.
- **`IOS-MAIN-AUTH-03`**: Exhaustively enumerate the full tracked Git tree (`truncated == false`, `0` gitlinks) and account for 100% of `crates/*` directories without overlap or omission.
- **`IOS-MAIN-AUTH-04`**: Diff against prior authority snapshots before changing any responsibility status.
- **`IOS-MAIN-AUTH-05`**: Maintain `manifests/desktop-main-authority.json` and inventory/ledger artifacts from the exact Desktop tree without hardcoding historical counts as permanent expectations.
- **`IOS-MAIN-AUTH-06`**: Fence changed/impacted rows against silent carry-forward of historical `verified` statuses.
- **`IOS-MAIN-AUTH-07`**: Carry forward unchanged rows only with explicit upstream owner/contract revalidation.
- **`IOS-MAIN-AUTH-08`**: Re-verify upstream authority integrity at the **end** of every required CI/acceptance job (`--authority-only`) and before final acceptance.
- **CI-Only Execution Mandate (`AGENTS.md`)**: All executable builds, tests, linters, generators, validators, benchmarks, and acceptance run **only in GitHub Actions or a user-authorized remote runtime**, never local Mac/Windows or assistant container. Missing runner/account/device/signing = `blocked`, never `passed`.

---

## 2. Non-Goals & Architectural Constraints

### 2.1 Non-Goals
- No second standalone app, parallel Telegram-only app, or Human-only workspace; zero Telegram servers (`Zero-Telegram R4`, 100% self-hosted HTTPS/WSS `https://connect.ombhrum.com` or user-configured server).
- No shared external Desktop/iOS runtime repository or out-of-repo path/git Cargo dependency required at iOS build or runtime.
- No desktop GUI/GPU/EGL/daemon/CLI/WASM/retired crates (`gpui`, `khronos-egl`, `openssl-sys`, `fabushi_app`, `fabushi_cli_shim`, `fabushi_miniapp_wasm`, `fabushi_remote_daemon`, `gpui_telegram_cli`, `gpui_telegram_desktop`, `gpui_telegram_server`, `gpui_telegram_test_harness`, `orca_ide`) in the mobile Rust workspace.
- No prohibited iOS binary self-updater, JIT execution (App Store Guideline 3.3.2), local Chromium/node/shell subprocess sidecars, or kernel `utun` privileged daemon on iOS.
- No fabricated test results, `"status": "acknowledged"` FFI stubs, fake sample chats, or local-only `TEST_READY.md` claims.

### 2.2 Non-Negotiable Architectural Constraints
1. **Single Canonical Standalone App (`com.ombhrum.fabushi`)**: Unified Swift 6 + SwiftUI/UIKit + C-ABI Rust architecture with embedded `FabushiBroadcastUpload` (`com.ombhrum.fabushi.broadcast`) ReplayKit extension.
2. **100% iOS-Owned Source & Build Inputs**: `source/desktop_core/**`, `source/host/**`, `mobile/ios/**`, manifests, and CI workflows are self-contained inside `fabushiios/fabushi-ios`.
3. **Coordinator / Host / Runner Boundaries**:
   - `FabushiCoordinator` (`@MainActor @Observable`) owns lifecycle, `accountScopeGeneration: UInt64` fencing, approval/lease routing, and store orchestration.
   - `FabushiRustHostActor` (`actor`, `Sendable`) owns the opaque C-ABI handle, serializes lifecycle transitions, and exposes typed async RPC + `AsyncStream<FabushiDomainEvent>`.
   - Native Apple Runners own hardware/OS-bound services (`Keychain`, `LocalAuthentication`, `ASAuthorization` Passkeys, `ASWebAuthenticationSession`, `URLSession`, `AVFoundation`/`AVAudioEngine`/VAD, `LiveKitWebRTC`, `CallKit`, `ReplayKit`, `WKWebView`, `StoreKit 2`, `OfflineSpeechTranscriber`, `AppIntents`).
4. **Apple HIG Design System & Adaptive Shell**:
   - 4 themes (`Night`, `Tinted`, `Day`, `Classic`) with WCAG contrast guard, `#available(iOS 26, *)` Liquid Glass with iOS 17–18 ultra-thin fallback, Dynamic Type, VoiceOver, Reduce Motion, and `zh-Hans`/`en` localization.
   - Adaptive Shell: iPad 3-column `NavigationSplitView` + `.inspector`; iPhone 5-tab `TabView` (`chats`, `contacts`, `studio`, `remote`, `settings`) + `NavigationStack` + modal/sheet routing for Browser, Mini Apps, Calls, Community, Workflows, and Content Hub.

---

## 3. Inventory, 30-Crate Accounting & iOS Sandbox Adaptations (`IOS-MAIN-INV-01..07`)

- **`IOS-MAIN-INV-01`**: Account for 100% of tracked blobs (`12,343`) and gitlinks (`0`) from non-truncated `bhrumom/gpui-fabushi@f4dbe546` (`v2.7.1`) root tree `b3c4d39606b4294f813e1af5339aced359d7d4c4`.
- **`IOS-MAIN-INV-02`**: Account for all `3,769` blobs across all **30 directories** under `crates/**` without overlap or omission:
  - **10 Currently Vendored Mobile Crates (`vendoredCoreCrates`)**:
    `gpui_telegram_core`, `gpui_telegram_proto`, `gpui_telegram_community`, `gpui_telegram_client`, `gpui_telegram_media`, `gpui_telegram_webrtc`, `gpui_telegram_agent`, `bot-browser`, `fabushi_remote_engine`, `fabushi_miniapp`.
  - **11 Pending Upstream Mobile Crates (`pendingUpstreamMobileCrates`, tracked honestly for Milestone B; `--complete` fails closed until empty)**:
    `opencode_core`, `browser-policy`, `fabushi_ui_specs`, `fabushi_harness`, `fabushi_subscription`, `atproto_core`, `atproto_pds`, `atproto_relay`, `bsky_appview`, `bsky_feedgen`, `bsky_ozone`.
  - **9 Explicitly Excluded Desktop/Server/CLI/WASM/Retired Crates (`excludedDesktopCrates`, banned from iOS)**:
    `fabushi_app`, `fabushi_cli_shim`, `fabushi_miniapp_wasm`, `fabushi_remote_daemon`, `gpui_telegram_cli`, `gpui_telegram_desktop`, `gpui_telegram_server`, `gpui_telegram_test_harness`, `orca_ide`.
  - **Milestone A Retained Legacy Workspace Crates (`retainedLegacyMobileCrates` / `retainedLegacySharedDirs`, retired in Milestone B)**:
    `gpui_telegram_coding`, `magpie_gateway`, and shared dir `gpui_telegram_common` (remaining in `source/desktop_core/` until `fabushi_harness` and `v2.7.1` `gpui_telegram_agent` replace them).
- **`IOS-MAIN-INV-03`**: Account for `inherited/**` (`7,713` blobs) and all `8,574` non-`crates/**` entries in full-tree closure before `--complete`.
- **`IOS-MAIN-INV-04`**: Enforce the 5 mandatory iOS sandbox adaptations:
  1. **App Container Paths & Production HTTPS Transport**: SQLite/WAL/CAS/Tantivy inside App Container; default server URL **`https://connect.ombhrum.com`** (ATS `NSAllowsArbitraryLoads: false`, `NSAllowsLocalNetworking: true` for loopback testing).
  2. **`0xdead10cc` Prevention**: Flush writes, execute `PRAGMA wal_checkpoint(TRUNCATE)`, and release POSIX locks on background transition inside a `UIApplication.beginBackgroundTask` guard.
  3. **Apple Native Security**: iOS Keychain + `LocalAuthentication` + `ASAuthorization` Passkeys + `ASWebAuthenticationSession` (plus Paste-Redirect fallback for OAuth providers).
  4. **Sandbox-Safe Controller & Browser/Mini-App Modes**: Native `WKWebView` + `FabushiAppHost` (`fabushi-app://`, zero JIT) for online & offline `.fapp` Mini Apps; remote-host controller mode for Computer Workbench & Coding Agents; ReplayKit `FabushiBroadcastUpload` for opt-in screen broadcast.
  5. **Entitlements & Privacy**: `aps-environment`, App Group `group.com.ombhrum.fabushi.call`, URL schemes, background modes (`audio`, `voip`, `remote-notification`), and Apple privacy descriptions.
- **`IOS-MAIN-INV-05`**: No directory-level "covered" stamp may close unknown individual files in `--complete` mode.
- **`IOS-MAIN-INV-06`**: Ledger-locked compatibility models (`mtproto/*`, on-chain `wallet/*`), upstream stubs, and external blockers stay honestly tracked (`blocked` / `upstream-planned`), never fabricated.
- **`IOS-MAIN-INV-07`**: Never hardcode historical file counts (`7,943`, `8,014`, `11,406`, `12,343`) as permanent expectations.

---

## 4. Product Scope, v2.0–v2.7.1 Parity Domains & Honest Blockers

### 4.1 Core Integrated Domains (Milestone A — `v2.0.0`, build `35`)
All 5 native Swift 6 modules (`FabushiAuthModule`, `FabushiSecurityModule`, `FabushiMessagingModule`, `FabushiAgentStudioModule`, `FabushiPlatformModule`) + `ShellRoute.browser` wired through `FabushiCanonicalSceneHost` & `FabushiAdaptiveShellView`, backed by the 33-namespace fail-closed C-ABI Rust host (`source/host/`) and `https://connect.ombhrum.com`:
- Auth & Multi-Account (Split-Key V2, Email/Phone OTP, Alipay OAuth, Passkeys, QR Pairing, 2FA, Active Sessions, Passcode/Face ID lock, Zero-Knowledge Vault + TOTP).
- Messaging & Media (Chat List, Folders, Archive/Pin/Mute, Forum Topics, Multi-Select Compose, Contacts, PTS/WS Sync & Offline WAL Outbox, 11+ Message Cards, IME-Safe Composer, 50+ Slash Commands, Muse Context Inspector, Tantivy/FTS5 Search, E2EE Safety Numbers, Chunked Media CAS/HTTP 206, 5-Bit Voice, Lightbox/Editor, Stickers/Stories/Instant View).
- Agent Studio, Multi-Agent, Magpie Gateway, Coding Agents & Official Remote MCP Console.
- Platform Suite (UU-Remote Computer Workbench & PTY, External Mini Apps + WebMCP + PiP + Global Dharma, Built-in Interactive Browser & Automation App Store, Calls via LiveKitWebRTC/CallKit/ReplayKit + Talk Mode VAD, 26-Section Settings, Proxy, Economy/Stars/StoreKit 2, App Intents/APNs registration).

### 4.2 v2.0–v2.7.1 Parity Expansion (Milestone B — `v2.7.1`, build `36`)
1. **Offline `.fapp` Mini-Apps & v2.6.1 `WKWebView` Fixes**: Adopt upstream `sdk/mobile/ios/FabushiAppHost` (`FabushiAppCoreBridge`, `FabushiAppSchemeHandler`, `FabushiDeclarativeUiView`, `FabushiWebViewHost`) + `fabushi_harness::apps::mobile_ffi`, plus `/launch` deferral, `Telegram.WebView.receiveEvent`, and WebMCP shim hardening.
2. **Subscriptions, Usage Rings & Link-Subscription OAuth/DPoP**: `/api/v1/billing/*` (incl. `POST /api/v1/billing/iap/verify` StoreKit 2 receipt verification), 3-window `GoAllowanceWindows` (5h/weekly/monthly), `/api/v1/integrations/*` & `/api/v1/credentials/*` with Paste-Redirect OAuth fallback.
3. **Zero-Token Durable Workflows & Cron (v2.7.0)**: `/api/v1/fabushi/workflows*`, `FabushiWorkflowService`, 5-field cron, `ShellScript`/`BrowserScript`, and `HumanCheckpoint` pause/resume approvals.
4. **Official Remote MCP `/mcp` Connector Gateway (v2.7.1) & Audit**: `GET /api/v1/mcp/audit`, OAuth 2.1 `connectors:read`/`connectors:use`, `list_connectors`/`call_connector_tool`, SSE list-changed updates.
5. **ATProto / Bluesky Community & Content Hub**: `/api/v1/community/*`, `/xrpc/*`, `/api/v1/catalog/*` (Books, Music, Games, AppStore), and `/api/v1/creations/*` (My Creations).
6. **IM v2.6.0–v2.6.2 Deltas**: 2FA challenge flow, COSE Passkey verification, expanded 24 `MessageEntityType` & 23 `MessageContent` variants (incl. `Document`/`Audio` captions), `ReplyMarkup`, click/hold voice + auto-STT, and streaming bot drafts.

### 4.3 Honest Upstream/External Blockers (`Blocker != Complete`)
- `BLK-01` Server APNs HTTP/2 Push Delivery (server-side APNs delivery provisioning).
- `BLK-02` Production Two-Device Live WebRTC/SFU Verification (requires physical dual-device & live coturn/SFU test).
- `BLK-03` Ledger-Locked Non-Shipping Compatibility Types (`mtproto/*`, on-chain `TON_ONCHAIN_SIGNING`, `TELEGRAM_PASSPORT`).
- `BLK-04` StoreKit 2 Production App Store Connect Sandbox/Server Receipt Binding (`POST /api/v1/billing/iap/verify` end-to-end verification).
- `BLK-05` Upstream Planned Backlog (`OCRM-001`, `FBCP-001`).
- `BLK-06` Physical iOS Device Install/Upgrade/Rollback & Dual-Target Signing (`com.ombhrum.fabushi` + `com.ombhrum.fabushi.broadcast` provisioning via Mode A dual profiles or Mode B App Store Connect API Key automatic signing).

---

## 5. Ledger Policy (`IOS-MAIN-LEDGER-01..08`) & Fail-Closed CI Gates (`IOS-MAIN-GATE-01..10`)

### 5.1 Ledger Policy (`IOS-MAIN-LEDGER-01..08`)
- **`IOS-MAIN-LEDGER-01`**: Two-phase file ledger (`"legacy-predecessor-archived"` during Milestones A–B, `"current-main-complete"` required for `--complete` in Milestone C).
- **`IOS-MAIN-LEDGER-02`**: Progression `unreviewed -> understood -> mapped -> implemented -> verified` (or `not-applicable` via `not-applicable-with-replacement`).
- **`IOS-MAIN-LEDGER-03`**: Changed/impacted rows revert to last independently supported status.
- **`IOS-MAIN-LEDGER-04`**: `verified` requires current upstream oracle, exact iOS HEAD, passing CI tests, artifact digest, and independent reviewer.
- **`IOS-MAIN-LEDGER-05`**: Impact propagation covers direct files plus sibling/consumer owners and protocols.
- **`IOS-MAIN-LEDGER-06`**: Fail-closed anti-stub enforcement across `source/host/src/**` and Swift anti-mock enforcement across `mobile/ios/Fabushi/**` & `frontend/**`.
- **`IOS-MAIN-LEDGER-07`**: Fail-closed `TEST_READY.md` integrity (no local paths, no all-zero SHAs, valid GitHub Actions run provenance).
- **`IOS-MAIN-LEDGER-08`**: Legacy `bhrumom/fabushi-desktop` and `bhrumom/gpui-telegram` `v1.6.15` ledgers remain historical provenance only.

### 5.2 Fail-Closed CI Gates (`IOS-MAIN-GATE-01..10`)
- **`IOS-MAIN-GATE-01`**: Exclusively GitHub Actions (`ubuntu-latest` + `macos-15` + `sccache`).
- **`IOS-MAIN-GATE-02`**: Exact `IOS_EXPECTED_HEAD` checkout and start/end `--authority-only` verification.
- **`IOS-MAIN-GATE-03`**: Zero skipped required steps; skipped/cancelled/blocked != passed.
- **`IOS-MAIN-GATE-04`**: Full non-truncated Git tree verification against `bhrumom/gpui-fabushi@f4dbe546` (`12,343` blobs, `0` gitlinks, `30`-dir `crates/*` closure, SHA-256 digests).
- **`IOS-MAIN-GATE-05`**: 100% iOS-owned dependency fence (`source/desktop_core` & `source/host`).
- **`IOS-MAIN-GATE-06`**: Offline Rust unit/integration test suite (`rust-desktop-core-ubuntu` + `rust-host-ffi-ubuntu`).
- **`IOS-MAIN-GATE-07`**: Cross-compilation & dependency audit for `aarch64-apple-ios-sim` and `aarch64-apple-ios` + 29-symbol Mach-O C-ABI & Apple `ld` link proof.
- **`IOS-MAIN-GATE-08`**: iOS Simulator Swift 6 XCTest suite (`passed >= 1050`, `0` failed, `0` skipped; burn down all 22 legacy Stratum A `-skip-testing` flags in Milestone C) + unsigned arm64 device Release `.xcarchive` verification.
- **`IOS-MAIN-GATE-09`**: Zero test deletion, warning downgrade, or assertion relaxation.
- **`IOS-MAIN-GATE-10`**: Complete release evidence: `ios-release.yml` (tag `v*` + `workflow_dispatch`, publishing verified arm64 Release `.xcarchive.zip`, best-effort signed `.ipa`, honest `SIGNING_STATUS.txt`, and `SHA256SUMS.txt` on GitHub Releases) and `ios-store-delivery.yml` (Mode A dual-profile / Mode B ASC API Key automatic signing for `com.ombhrum.fabushi` + `com.ombhrum.fabushi.broadcast`, `altool` validation/upload, and `wait-app-store-build.py` TestFlight readiness polling).

---

## 6. Release Definition of Done (`IOS-MAIN-AC-01..21`)

- `IOS-MAIN-AC-01`: `bhrumom/gpui-fabushi@main` pinned commit and root tree confirmed before and after acceptance; `manifests/desktop-main-authority.json` consistent.
- `IOS-MAIN-AC-02`: All `12,343` tracked blobs, `0` gitlinks, and all `30` `crates/*` directories accounted with zero truncation.
- `IOS-MAIN-AC-03`: Selected `crates/**` 100% file and responsibility ledger regenerated (`fileLedgerMode == "current-main-complete"`, `pendingUpstreamMobileCrates == []`).
- `IOS-MAIN-AC-04`: Requirement-only/ledger-locked items and upstream stubs distinguished from real shipping behavior and tracked honestly.
- `IOS-MAIN-AC-05`: Entire applicable `bhrumom/gpui-fabushi@main` (`v2.7.1`) product migrated and verified.
- `IOS-MAIN-AC-06`: Canonical single Apple HIG shell; zero Stratum A/B split-brain or duplicate stores.
- `IOS-MAIN-AC-07`: Native Swift 6 Coordinator / Host / Runner typed boundaries with fail-closed C-ABI routing, cancellation, generation fencing, checkpoint, and recovery.
- `IOS-MAIN-AC-08`: 100% iOS-owned source/build inputs; zero external Desktop checkout or forbidden desktop GUI/EGL dependencies.
- `IOS-MAIN-AC-09`: Login, Split-Key V2 vault, Passkeys/2FA/sessions, multi-account, messaging, E2EE, identity, and security continuity tested.
- `IOS-MAIN-AC-10`: Media CAS/HTTP 206, 5-bit voice, offline ASR/STT, calls/Talk Mode, Remote Workbench/PTY, background tasks, and platform capabilities tested.
- `IOS-MAIN-AC-11`: Agent Studio, Workflows/Cron, Subscriptions/Link-Subscription/StoreKit 2, Official Remote MCP `/mcp`, Online & Offline `.fapp` Mini Apps/WebMCP, Built-in Browser, ATProto Community, and Content Hub tested.
- `IOS-MAIN-AC-12`: Real API/service dependencies (`https://connect.ombhrum.com`) verified; blocked external dependencies honestly marked `blocked`.
- `IOS-MAIN-AC-13`: Apple HIG UI, 4-theme contrast, Dynamic Type, VoiceOver, `zh-Hans`/`en` localization, and iPhone/iPad adaptive flows covered.
- `IOS-MAIN-AC-14`: Rust unit/integration/contract tests, Swift 6 unit/UI tests (`0` `-skip-testing`), and 4-tier E2E suite verified on GitHub Actions.
- `IOS-MAIN-AC-15`: App lifecycle cold launch, foreground/background (`0xdead10cc`-safe WAL checkpoint), termination, relaunch, and data recovery proven.
- `IOS-MAIN-AC-16`: Signed device archive/export (including `FabushiBroadcastUpload` extension) and clean physical-device install/launch passed.
- `IOS-MAIN-AC-17`: Installed-app upgrade and data migration/rollback evidence passed.
- `IOS-MAIN-AC-18`: TestFlight distribution/install and App Store identity/signing/entitlement/privacy readiness passed.
- `IOS-MAIN-AC-19`: License, provenance, and legal notices (`NOTICE.md`, `docs/provenance/`) resolved for release.
- `IOS-MAIN-AC-20`: Independent reviewer verified exact source SHA, real CI job/step logs, artifacts/digests, and compliance ledger.
- `IOS-MAIN-AC-21`: Final PR merge into `fabushiios/fabushi-ios` `main`, exact HEAD revalidation, and GitHub Release published.

All 21 acceptance criteria start `pending` in `docs/parity/desktop-main-release-evidence.json` and remain non-accepted until evidenced on final exact HEAD in GitHub Actions.
