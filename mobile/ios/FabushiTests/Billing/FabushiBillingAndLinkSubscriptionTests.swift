import Foundation
import os
import SwiftUI
import XCTest
@testable import Fabushi

@MainActor
final class FabushiBillingAndLinkSubscriptionTests: XCTestCase, @unchecked Sendable {
    private func makeTempDir(_ suffix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fabushi_v271_billing_\(suffix)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeIsolatedKeychain() -> FabushiKeychainStore {
        FabushiKeychainStore(
            service: "com.ombhrum.fabushi.tests.v271.billing.\(UUID().uuidString)",
            account: "v271-billing"
        )
    }

    private func signInTestUser(coordinator: FabushiCoordinator) async throws {
        let _: FabushiRPCEnvelopeResult<FabushiAuthSessionResponse> = try await coordinator.dispatchAuthTransition(
            method: FabushiRPCNamespace.auth.method("login"),
            params: FabushiLegacyLoginRequest(username: "billing_ios_user", password: "StrongPassword!1"),
            extractIdentity: { (res: FabushiAuthSessionResponse) in res.identityTuple }
        )
    }

    // MARK: - 1. Dual Usage Rings Math, Pace Ticks, Tones, Limit Parser & VoiceOver Formatting

    func testGoAllowanceWindowsRingMathPaceTicksTonesAndVoiceOverFormatting() throws {
        // Tone thresholds: >= 30% neutral, 10..29% warning, < 10% critical
        XCTAssertEqual(FabushiUsageTone.from(remainingPercent: 30.0), .neutral)
        XCTAssertEqual(FabushiUsageTone.from(remainingPercent: 29.9), .warning)
        XCTAssertEqual(FabushiUsageTone.from(remainingPercent: 10.0), .warning)
        XCTAssertEqual(FabushiUsageTone.from(remainingPercent: 9.9), .critical)
        XCTAssertEqual(FabushiUsageTone.from(remainingPercent: 0.0), .critical)
        XCTAssertEqual(FabushiUsageTone.from(remainingPercent: nil), .neutral)

        let nowSec: Int64 = 1_765_000_000
        // 5-hour rolling window resets in 2h 30m (150m of 300m = 0.50 pace ratio), 25% used -> 75% remaining (neutral)
        let rolling = FabushiGoAllowanceWindowDto(
            status: "ok",
            percent: 25.0,
            usedPpm: 250_000,
            limitPpm: 1_000_000,
            resetsAt: "2026-12-07T09:00:00Z",
            resetsAtMs: (nowSec + 150 * 60) * 1_000
        )
        // Weekly window resets in 3d 12h (5040m of 10080m = 0.50 pace ratio), 82% used -> 18% remaining (warning)
        let weekly = FabushiGoAllowanceWindowDto(
            status: "ok",
            percent: 82.0,
            usedPpm: 820_000,
            limitPpm: 1_000_000,
            resetsAt: "2026-12-10T12:00:00Z",
            resetsAtMs: (nowSec + 5_040 * 60) * 1_000
        )
        // Monthly window: 95% used -> 5% remaining (critical)
        let monthly = FabushiGoAllowanceWindowDto(
            status: "ok",
            percent: 95.0,
            usedPpm: 950_000,
            limitPpm: 1_000_000,
            resetsAt: "2027-01-01T00:00:00Z",
            resetsAtMs: (nowSec + 10 * 86_400) * 1_000
        )
        let windows = FabushiGoAllowanceWindowsDto(rolling: rolling, weekly: weekly, monthly: monthly)

        XCTAssertEqual(rolling.remainingPercent, 75.0)
        XCTAssertEqual(rolling.remainingRatio, 0.75, accuracy: 0.0001)
        XCTAssertEqual(rolling.tone, .neutral)

        XCTAssertEqual(weekly.remainingPercent, 18.0)
        XCTAssertEqual(weekly.tone, .warning)

        XCTAssertEqual(monthly.remainingPercent, 5.0)
        XCTAssertEqual(monthly.tone, .critical)

        // Worst concentric ring tone (weekly warning vs rolling neutral) -> warning
        XCTAssertEqual(windows.worstRingTone, .warning)

        // Radial pace tick fractions
        let rollingPace = try XCTUnwrap(
            rolling.paceRemainingRatio(
                durationMinutes: FabushiGoAllowanceWindowsDto.rollingDurationMinutes,
                nowEpochSeconds: nowSec
            )
        )
        XCTAssertEqual(rollingPace, 0.5, accuracy: 0.001)

        let weeklyPace = try XCTUnwrap(
            weekly.paceRemainingRatio(
                durationMinutes: FabushiGoAllowanceWindowsDto.weeklyDurationMinutes,
                nowEpochSeconds: nowSec
            )
        )
        XCTAssertEqual(weeklyPace, 0.5, accuracy: 0.001)

        // Bilingual countdown formatting
        XCTAssertEqual(rolling.formattedResetCountdown(nowEpochSeconds: nowSec, locale: .en), "2h 30m")
        XCTAssertEqual(rolling.formattedResetCountdown(nowEpochSeconds: nowSec, locale: .zhHans), "2 小时 30 分")
        XCTAssertEqual(weekly.formattedResetCountdown(nowEpochSeconds: nowSec, locale: .en), "3d 12h")
        XCTAssertEqual(weekly.formattedResetCountdown(nowEpochSeconds: nowSec, locale: .zhHans), "3 天 12 小时")

        // VoiceOver accessibility summary formatting in English and Simplified Chinese
        let a11yEn = windows.accessibilitySummary(locale: .en, nowEpochSeconds: nowSec)
        XCTAssertTrue(a11yEn.contains("Weekly 18% remaining (Low)"))
        XCTAssertTrue(a11yEn.contains("5-hour rolling 75% remaining (Healthy)"))
        XCTAssertTrue(a11yEn.contains("Monthly 5% remaining"))

        let a11yZh = windows.accessibilitySummary(locale: .zhHans, nowEpochSeconds: nowSec)
        XCTAssertTrue(a11yZh.contains("每周剩余 18%（偏低）"))
        XCTAssertTrue(a11yZh.contains("5小时滚动剩余 75%（充裕）"))
        XCTAssertTrue(a11yZh.contains("每月剩余 5%"))

        // Composer HTTP 402/429 quota limit parser
        let goNotice = try XCTUnwrap(
            FabushiSessionLimitNotice.parse(
                from: #"HTTP 402: {"error":"provider.go-limit","limitName":"rolling_5h","retry_after":180}"#
            )
        )
        XCTAssertEqual(goNotice.kind, .goLimit)
        XCTAssertEqual(goNotice.limitName, "rolling_5h")
        XCTAssertEqual(goNotice.retryAfterSeconds, 180)

        let freeNotice = try XCTUnwrap(
            FabushiSessionLimitNotice.parse(
                from: #"HTTP 429: {"error":"provider.free-limit","retry_after_seconds":60}"#
            )
        )
        XCTAssertEqual(freeNotice.kind, .freeLimit)
        XCTAssertEqual(freeNotice.retryAfterSeconds, 60)

        // Plan alias decoding (`go-plus` -> `.goPlus`, `go-team` -> `.goTeam`) & StoreKit SKUs
        let decodedPlus = try JSONDecoder().decode(FabushiBillingPlanId.self, from: Data(#""go-plus""#.utf8))
        XCTAssertEqual(decodedPlus, .goPlus)
        XCTAssertEqual(decodedPlus.storeKitProductId, "fabushi.go_plus")
        let decodedTeam = try JSONDecoder().decode(FabushiBillingPlanId.self, from: Data(#""go-team""#.utf8))
        XCTAssertEqual(decodedTeam, .goTeam)
        XCTAssertEqual(decodedTeam.storeKitProductId, "fabushi.go_team")
    }

    // MARK: - 2. Real Loopback Billing, StoreKit 2 `verifyIap`, Redeem, Budgets, API Keys & Account Purge

    func testRealLoopbackBillingSummaryVerifyIapRedeemApiKeysAndLogoutPurge() async throws {
        struct ServerState: Sendable {
            var planTier: String = "go"
            var creditBalanceMicros: Int64 = 10_000_000
            var extraUsageEnabled: Bool = false
            var lastVerifiedJws: String? = nil
            var revokedKeyIds: [String] = []
        }
        let stateLock = OSAllocatedUnfairLock(initialState: ServerState())

        let server = try M2bLoopbackHTTPTestServer { req in
            switch (req.method, req.path) {
            case ("POST", "/api/v1/auth/login"):
                return .json(200, #"{"user_id":901,"username":"billing_ios_user","session_id":"s-901","token":"tok-901","first_name":"Bill"}"#)
            case ("POST", "/api/v1/auth/logout"):
                return .json(200, #"{"ok":true}"#)
            case ("GET", "/api/v1/billing/plans"):
                return .json(200, #"{"plans":[{"plan_id":"go","name":"Fabushi Go","monthly_usd_micros":10000000,"monthly_cny_fen":6800,"min_seats":1,"per_seat":false,"extra_usage_default":false,"features":["5h + Weekly + Monthly"],"included_models":["gpt-5"]}],"models":[]}"#)
            case ("GET", "/api/v1/billing/summary"):
                let st = stateLock.withLock { $0 }
                return .json(200, """
                {
                  "workspace_id":"ws_901",
                  "workspace_name":"iOS Personal",
                  "plan_tier":"\(st.planTier)",
                  "currency":"USD",
                  "credit_balance_micros":\(st.creditBalanceMicros),
                  "extra_usage_enabled":\(st.extraUsageEnabled ? "true" : "false"),
                  "auto_recharge":{"enabled":true,"trigger_usd_micros":5000000,"topup_usd_micros":20000000},
                  "go_usage":{
                    "rolling":{"status":"ok","percent":20.0,"used_ppm":200000,"limit_ppm":1000000,"resetsAt":"2026-12-07T09:00:00Z","resets_at_ms":1796634000000},
                    "weekly":{"status":"ok","percent":75.0,"used_ppm":750000,"limit_ppm":1000000,"resetsAt":"2026-12-14T00:00:00Z","resets_at_ms":1797206400000},
                    "monthly":{"status":"ok","percent":50.0,"used_ppm":500000,"limit_ppm":1000000,"resetsAt":"2027-01-01T00:00:00Z","resets_at_ms":1798761600000}
                  },
                  "invoices":[],
                  "catalog":[]
                }
                """)
            case ("GET", "/api/v1/billing/usage/limits"):
                let st = stateLock.withLock { $0 }
                return .json(200, """
                {
                  "workspace":{"id":"ws_901","name":"iOS Personal","usageURL":"https://connect.ombhrum.com/usage"},
                  "go":{
                    "rolling":{"status":"ok","percent":20.0,"used_ppm":200000,"limit_ppm":1000000,"resetsAt":"2026-12-07T09:00:00Z","resets_at_ms":1796634000000},
                    "weekly":{"status":"ok","percent":75.0,"used_ppm":750000,"limit_ppm":1000000,"resetsAt":"2026-12-14T00:00:00Z","resets_at_ms":1797206400000},
                    "monthly":{"status":"ok","percent":50.0,"used_ppm":500000,"limit_ppm":1000000,"resetsAt":"2027-01-01T00:00:00Z","resets_at_ms":1798761600000}
                  },
                  "budgets":[],
                  "credit_balance_micros":\(st.creditBalanceMicros),
                  "extra_usage_enabled":\(st.extraUsageEnabled ? "true" : "false")
                }
                """)
            case ("POST", "/api/v1/billing/iap/verify"):
                if let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
                   let jws = obj["signed_transaction_info"] as? String
                {
                    stateLock.withLock {
                        $0.lastVerifiedJws = jws
                        $0.planTier = "go_plus"
                    }
                }
                return .json(200, #"{"ok":true,"deduplicated":false,"provider":"apple_iap","transaction_id":"2000000555666","product_id":"fabushi.go_plus"}"#)
            case ("GET", "/api/alipay/check-membership"):
                return .json(200, #"{"success":true,"is_premium":true,"plan":"go_plus","days_left":30,"expires_at_ms":1798761600000,"username":"billing_ios_user"}"#)
            case ("POST", "/api/v1/billing/redeem"):
                let newBal = stateLock.withLock { st -> Int64 in
                    st.creditBalanceMicros += 25_000_000
                    return st.creditBalanceMicros
                }
                return .json(200, """
                {"ok":true,"code":"FABUSHI-V271","granted_plan":"go","granted_days":30,"granted_credit_micros":25000000,"new_credit_balance_micros":\(newBal)}
                """)
            case ("POST", "/api/v1/billing/extra-usage"):
                stateLock.withLock { $0.extraUsageEnabled = true }
                return .json(200, #"{"ok":true,"workspace_id":"ws_901","extra_usage_enabled":true}"#)
            case ("PUT", "/api/v1/billing/auto-recharge"):
                return .json(200, #"{"ok":true,"workspace_id":"ws_901","auto_recharge":{"enabled":true,"trigger_usd_micros":5000000,"topup_usd_micros":25000000}}"#)
            case ("GET", "/api/v1/billing/budgets"):
                return .json(200, #"{"workspace_id":"ws_901","budgets":[]}"#)
            case ("POST", "/api/v1/billing/budgets"):
                return .json(201, #"{"policy_id":"pol_ios_1","workspace_id":"ws_901","name":"Team Cap","audience_type":"workspace","audience_targets":[],"scope":"combined","per":"set","coverage":"all","models":[],"vendors":[],"monthly_limit_micros":50000000,"enabled":true,"created_at_ms":1765000000000,"updated_at_ms":1765000000000}"#)
            case ("DELETE", "/api/v1/billing/budgets/pol_ios_1"):
                return .json(200, #"{"ok":true,"policy_id":"pol_ios_1"}"#)
            case ("GET", "/api/v1/billing/api-keys"):
                return .json(200, #"{"workspace_id":"ws_901","api_keys":[]}"#)
            case ("POST", "/api/v1/billing/api-keys"):
                return .json(201, #"{"key_id":"key_ios_1","workspace_id":"ws_901","owner_user_id":901,"account_kind":"personal","name":"iOS CI Key","key_prefix":"fb_sk_abcd","permission_level":"restricted","scopes":["models:read","usage:read"],"created_at_ms":1765000000000,"secret_once":"fb_sk_abcd_one_time_secret_xyz"}"#)
            case ("DELETE", "/api/v1/billing/api-keys/key_ios_1"):
                stateLock.withLock { $0.revokedKeyIds.append("key_ios_1") }
                return .json(200, #"{"ok":true,"key_id":"key_ios_1","revoked_at_ms":1765000005000}"#)
            case ("GET", "/api/v1/billing/byok-providers"):
                return .json(200, #"{"workspace_id":"ws_901","providers":[]}"#)
            case ("POST", "/api/v1/billing/byok-providers"):
                return .json(201, #"{"slug":"acme","workspace_id":"ws_901","provider_kind":"openai_compatible","display_name":"Acme","base_url":"https://llm.acme.example/v1","send_identity":false,"enabled":true,"models":[],"created_at_ms":1765000000000,"updated_at_ms":1765000000000}"#)
            case ("DELETE", "/api/v1/billing/byok-providers/acme"):
                return .json(200, #"{"ok":true,"slug":"acme"}"#)
            default:
                return .json(404, #"{"error":"not_found"}"#)
            }
        }
        defer { server.stop() }

        let dir = try makeTempDir("billing_loopback")
        let kc = makeIsolatedKeychain()
        defer {
            try? kc.deletePassphrase()
            try? kc.deleteAccountKey(accountId: "901")
            try? FileManager.default.removeItem(at: dir)
        }

        let coordinator = FabushiCoordinator(host: FabushiRustHostActor(), keychain: kc)
        try await coordinator.start(
            appDataDirectory: dir,
            serverURL: server.baseURLString,
            testMode: true,
            startNetworkMonitor: false
        )

        do {
            try await signInTestUser(coordinator: coordinator)
            let router = ShellNavigationRouter(toastController: FabushiToastController(autoDismissEnabled: false))
            let vm = FabushiBillingViewModel(coordinator: coordinator, router: router)
            defer { vm.detachLifecycleHooks() }

            // 1. Refresh summary, usage limits & plans
            await vm.refreshAll()
            XCTAssertEqual(vm.summary.planTier, .go)
            XCTAssertEqual(vm.summary.creditBalanceMicros, 10_000_000)
            XCTAssertEqual(vm.plans.count, 1)
            let windows = try XCTUnwrap(vm.activeGoWindows)
            XCTAssertEqual(windows.rolling.remainingPercent, 80.0)
            XCTAssertEqual(windows.weekly.remainingPercent, 25.0)
            XCTAssertEqual(windows.weekly.tone, .warning)

            // 2. StoreKit 2 JWS server receipt binding (`billing.verifyIap`)
            let sampleJws = "eyJhbGciOiJFUzI1NiJ9.eyJ0cmFuc2FjdGlvbklkIjoiMjAwMDAwMDU1NTY2NiJ9.sig_ios"
            let rawIap = await vm.verifyIap(
                signedTransactionInfo: sampleJws,
                productId: "fabushi.go_plus",
                transactionId: "2000000555666",
                locale: .en
            )
            let iap = try XCTUnwrap(rawIap)
            XCTAssertTrue(iap.ok)
            XCTAssertEqual(iap.productId, "fabushi.go_plus")
            XCTAssertEqual(vm.summary.planTier, .goPlus)
            XCTAssertEqual(stateLock.withLock { $0.lastVerifiedJws }, sampleJws)

            // 3. Economy ViewModel StoreKit 2 server binding also hits `billing.verifyIap`
            let econVM = FabushiEconomyViewModel(coordinator: coordinator, router: router)
            defer { econVM.detachLifecycleHooks() }
            let rawEconIap = await econVM.verifyStoreKitJwsWithServer(
                signedTransactionInfo: sampleJws,
                productId: "fabushi.go_plus",
                transactionId: "2000000555666",
                locale: .en
            )
            let econIap = try XCTUnwrap(rawEconIap)
            XCTAssertTrue(econIap.ok)
            XCTAssertEqual(econVM.lastVerifiedIapReceipt?.transactionId, "2000000555666")
            XCTAssertTrue(econVM.membership.isPremium)

            // 4. Redeem promo code
            let rawRedeem = await vm.redeemCode("FABUSHI-V271", locale: .en)
            let redeem = try XCTUnwrap(rawRedeem)
            XCTAssertTrue(redeem.ok)
            XCTAssertEqual(redeem.grantedDays, 30)
            XCTAssertEqual(vm.summary.creditBalanceMicros, 35_000_000)

            // 5. Extra usage & auto-recharge
            let extraOk = await vm.setExtraUsage(enabled: true, locale: .en)
            XCTAssertTrue(extraOk)
            XCTAssertTrue(vm.summary.extraUsageEnabled)

            let arOk = await vm.setAutoRecharge(
                enabled: true,
                triggerUsdMicros: 5_000_000,
                topupUsdMicros: 25_000_000,
                locale: .en
            )
            XCTAssertTrue(arOk)

            // 6. Scoped API key create (`secret_once` reveal + secure clipboard) & revoke
            let rawKey = await vm.createApiKey(
                name: "iOS CI Key",
                permissionLevel: .restricted,
                scopes: ["models:read", "usage:read"],
                expiresInDays: 90,
                locale: .en
            )
            let createdKey = try XCTUnwrap(rawKey)
            XCTAssertEqual(createdKey.keyId, "key_ios_1")
            XCTAssertEqual(vm.revealedApiKeySecretOnce, "fb_sk_abcd_one_time_secret_xyz")
            vm.copyRevealedApiKeyToSecureClipboard(locale: .en)
            vm.dismissRevealedApiKey()
            XCTAssertNil(vm.revealedApiKeySecretOnce)

            let revoked = await vm.revokeApiKey(keyId: "key_ios_1", locale: .en)
            XCTAssertTrue(revoked)
            XCTAssertEqual(stateLock.withLock { $0.revokedKeyIds }, ["key_ios_1"])
            XCTAssertTrue(vm.apiKeys.isEmpty)

            // 7. Budgets & BYOK Providers
            let rawBudget = await vm.createBudget(name: "Team Cap", monthlyLimitMicros: 50_000_000, locale: .en)
            XCTAssertEqual(rawBudget?.policyId, "pol_ios_1")
            let delBudget = await vm.deleteBudget(policyId: "pol_ios_1", locale: .en)
            XCTAssertTrue(delBudget)

            let rawByok = await vm.upsertByokProvider(
                slug: "acme",
                providerKind: "openai_compatible",
                displayName: "Acme",
                baseUrl: "https://llm.acme.example/v1",
                apiKeySecret: "sk-acme-secret",
                locale: .en
            )
            XCTAssertEqual(rawByok?.slug, "acme")
            let delByok = await vm.deleteByokProvider(slug: "acme", locale: .en)
            XCTAssertTrue(delByok)

            // 8. Logout wipes all billing & secret state cleanly
            _ = try await coordinator.logout()
            XCTAssertEqual(vm.summary.planTier, .free)
            XCTAssertEqual(vm.summary.creditBalanceMicros, 0)
            XCTAssertNil(vm.lastIapVerification)
            XCTAssertNil(econVM.lastVerifiedIapReceipt)

            await coordinator.shutdown()
        } catch {
            await coordinator.shutdown()
            throw error
        }
    }

    // MARK: - 3. Real Loopback Link-Subscription OAuth/PKCE + Paste-Redirect Fallback, Device Flow & Credentials

    func testRealLoopbackLinkSubscriptionOAuthPasteRedirectDeviceFlowAndApiKey() async throws {
        struct IntegrationServerState: Sendable {
            var completedRedirectUrl: String? = nil
            var connectedApiKey: String? = nil
            var credentialLabel: String = "Claude Pro (Personal)"
            var activeCredentialId: String = "cred_oauth_1"
        }
        let stateLock = OSAllocatedUnfairLock(initialState: IntegrationServerState())

        let server = try M2bLoopbackHTTPTestServer { req in
            switch (req.method, req.path) {
            case ("POST", "/api/v1/auth/login"):
                return .json(200, #"{"user_id":902,"username":"billing_ios_user","session_id":"s-902","token":"tok-902","first_name":"Link"}"#)
            case ("POST", "/api/v1/auth/logout"):
                return .json(200, #"{"ok":true}"#)
            case ("GET", "/api/v1/integrations"):
                return .json(200, """
                {
                  "integrations":[
                    {
                      "id":"anthropic",
                      "name":"Claude Pro / Max",
                      "description":"Link your Claude subscription or API key",
                      "popular":true,
                      "methods":[
                        {"id":"oauth","kind":"oauth","label":"OAuth PKCE","mode":"auto","paste":true,"fields":[]},
                        {"id":"key","kind":"key","label":"API Key","paste":false,"fields":[]}
                      ],
                      "connections":[],
                      "connected_count":0
                    },
                    {
                      "id":"github-copilot",
                      "name":"GitHub Copilot",
                      "popular":true,
                      "methods":[
                        {"id":"device","kind":"oauth","label":"Device Code","mode":"code","paste":false,"fields":[]}
                      ],
                      "connections":[],
                      "connected_count":0
                    }
                  ],
                  "total":2
                }
                """)
            case ("POST", "/api/v1/integrations/anthropic/connect/oauth"):
                return .json(200, """
                {
                  "attempt_id":"att_ios_pkce_1",
                  "attemptID":"att_ios_pkce_1",
                  "integration_id":"anthropic",
                  "method_id":"oauth",
                  "mode":"auto",
                  "authorize_url":"https://console.anthropic.com/oauth/authorize?state=st_ios_1",
                  "url":"https://console.anthropic.com/oauth/authorize?state=st_ios_1",
                  "instructions":"Sign in and paste the redirect URL if Safari cannot reach localhost.",
                  "paste_supported":true,
                  "paste":true,
                  "state":"st_ios_1",
                  "redirect_uri":"http://127.0.0.1:1455/callback",
                  "time":{"created":1765000000000,"expires":1765000600000}
                }
                """)
            case ("POST", "/api/v1/integrations/anthropic/connect/oauth/att_ios_pkce_1/complete"):
                if let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
                   let ru = obj["redirect_url"] as? String
                {
                    stateLock.withLock { $0.completedRedirectUrl = ru }
                }
                return .json(200, """
                {
                  "attempt_id":"att_ios_pkce_1",
                  "integration_id":"anthropic",
                  "method_id":"oauth",
                  "status":"complete",
                  "message":"Linked via Paste-Redirect Fallback",
                  "credential_id":"cred_oauth_1"
                }
                """)
            case ("POST", "/api/v1/integrations/github-copilot/connect/oauth"):
                return .json(200, """
                {
                  "attempt_id":"att_ios_dev_1",
                  "integration_id":"github-copilot",
                  "method_id":"device",
                  "mode":"code",
                  "authorize_url":"https://github.com/login/device",
                  "verification_uri":"https://github.com/login/device",
                  "user_code":"WXYZ-5678",
                  "instructions":"Enter code WXYZ-5678 at github.com/login/device",
                  "paste_supported":false,
                  "state":"st_dev_1",
                  "time":{"created":1765000000000,"expires":1765000600000}
                }
                """)
            case ("GET", "/api/v1/integrations/github-copilot/connect/oauth/att_ios_dev_1"):
                return .json(200, """
                {
                  "attempt_id":"att_ios_dev_1",
                  "integration_id":"github-copilot",
                  "method_id":"device",
                  "status":"complete",
                  "credential_id":"cred_dev_1"
                }
                """)
            case ("POST", "/api/v1/integrations/anthropic/connect/key"):
                if let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
                   let key = obj["key"] as? String
                {
                    stateLock.withLock { $0.connectedApiKey = key }
                }
                return .json(201, """
                {
                  "id":"cred_key_2",
                  "credential_id":"cred_key_2",
                  "integration_id":"anthropic",
                  "label":"Work Claude Key",
                  "value_kind":"key",
                  "method_id":"key",
                  "active":true,
                  "metadata":{},
                  "has_refresh_token":false,
                  "has_dpop_key":false,
                  "created_at_ms":1765000000000,
                  "updated_at_ms":1765000000000
                }
                """)
            case ("GET", "/api/v1/credentials"):
                let st = stateLock.withLock { $0 }
                return .json(200, """
                {
                  "credentials":[
                    {
                      "id":"cred_oauth_1",
                      "credential_id":"cred_oauth_1",
                      "integration_id":"anthropic",
                      "label":"\(st.credentialLabel)",
                      "value_kind":"oauth",
                      "method_id":"oauth",
                      "active":\(st.activeCredentialId == "cred_oauth_1" ? "true" : "false"),
                      "metadata":{},
                      "email":"dev@example.com",
                      "expires_at_ms":1893456000000,
                      "has_refresh_token":true,
                      "has_dpop_key":false,
                      "created_at_ms":1765000000000,
                      "updated_at_ms":1765000000000
                    }
                  ],
                  "total":1
                }
                """)
            case ("GET", "/api/v1/credentials/cred_oauth_1"):
                let st = stateLock.withLock { $0 }
                return .json(200, """
                {
                  "id":"cred_oauth_1",
                  "credential_id":"cred_oauth_1",
                  "integration_id":"anthropic",
                  "label":"\(st.credentialLabel)",
                  "value_kind":"oauth",
                  "method_id":"oauth",
                  "active":true,
                  "metadata":{},
                  "expires_at_ms":1893456000000,
                  "has_refresh_token":true,
                  "has_dpop_key":false,
                  "created_at_ms":1765000000000,
                  "updated_at_ms":1765000000000
                }
                """)
            case ("PATCH", "/api/v1/credentials/cred_oauth_1"):
                if let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
                   let lbl = obj["label"] as? String
                {
                    stateLock.withLock { $0.credentialLabel = lbl }
                }
                let lbl = stateLock.withLock { $0.credentialLabel }
                return .json(200, """
                {"id":"cred_oauth_1","credential_id":"cred_oauth_1","integration_id":"anthropic","label":"\(lbl)","value_kind":"oauth","method_id":"oauth","active":true,"metadata":{},"has_refresh_token":true,"has_dpop_key":false,"created_at_ms":1765000000000,"updated_at_ms":1765000000000}
                """)
            case ("POST", "/api/v1/credentials/cred_oauth_1/activate"):
                stateLock.withLock { $0.activeCredentialId = "cred_oauth_1" }
                return .json(200, #"{"id":"cred_oauth_1","credential_id":"cred_oauth_1","integration_id":"anthropic","label":"Claude Pro (Renamed)","value_kind":"oauth","method_id":"oauth","active":true,"metadata":{},"has_refresh_token":true,"has_dpop_key":false,"created_at_ms":1765000000000,"updated_at_ms":1765000000000}"#)
            case ("DELETE", "/api/v1/credentials/cred_oauth_1"):
                return .json(200, #"{"ok":true,"deleted_credential_id":"cred_oauth_1"}"#)
            default:
                return .json(404, #"{"error":"not_found"}"#)
            }
        }
        defer { server.stop() }

        let dir = try makeTempDir("link_subscription")
        let kc = makeIsolatedKeychain()
        defer {
            try? kc.deletePassphrase()
            try? kc.deleteAccountKey(accountId: "902")
            try? FileManager.default.removeItem(at: dir)
        }

        let coordinator = FabushiCoordinator(host: FabushiRustHostActor(), keychain: kc)
        try await coordinator.start(
            appDataDirectory: dir,
            serverURL: server.baseURLString,
            testMode: true,
            startNetworkMonitor: false
        )

        do {
            try await signInTestUser(coordinator: coordinator)
            let router = ShellNavigationRouter(toastController: FabushiToastController(autoDismissEnabled: false))
            let vm = FabushiBillingViewModel(coordinator: coordinator, router: router)
            defer { vm.detachLifecycleHooks() }

            // 1. Load providers & credentials
            await vm.refreshIntegrationsAndCredentials()
            XCTAssertEqual(vm.integrations.count, 2)
            XCTAssertEqual(vm.credentials.count, 1)

            // 2. OAuth/PKCE start + Paste-Redirect Fallback completion
            let rawStart = await vm.startOAuth(integrationId: "anthropic", methodId: "oauth", locale: .en)
            let started = try XCTUnwrap(rawStart)
            XCTAssertEqual(started.attemptId, "att_ios_pkce_1")
            XCTAssertTrue(started.pasteSupported)
            XCTAssertNotNil(vm.activeOAuthAttempt)

            let pastedUrl = "http://127.0.0.1:1455/callback?code=ios_auth_42&state=st_ios_1"
            let rawCompleted = await vm.completeOAuthWithPaste(
                integrationId: "anthropic",
                attemptId: started.attemptId,
                redirectUrlOrCode: pastedUrl,
                locale: .en
            )
            let completed = try XCTUnwrap(rawCompleted)
            XCTAssertEqual(completed.status, .complete)
            XCTAssertEqual(completed.credentialId, "cred_oauth_1")
            XCTAssertNil(vm.activeOAuthAttempt)
            XCTAssertEqual(stateLock.withLock { $0.completedRedirectUrl }, pastedUrl)

            // 3. RFC 8628 Device Flow start + poll
            let rawDev = await vm.startDeviceFlow(integrationId: "github-copilot", locale: .en)
            let dev = try XCTUnwrap(rawDev)
            XCTAssertEqual(dev.userCode, "WXYZ-5678")
            XCTAssertTrue(dev.isDeviceFlow)

            let rawPoll = await vm.pollOAuthAttempt(
                integrationId: "github-copilot",
                attemptId: dev.attemptId,
                locale: .en
            )
            XCTAssertEqual(rawPoll?.status, .complete)

            // 4. Direct API Key connection
            let rawKeyCred = await vm.connectApiKey(
                integrationId: "anthropic",
                apiKey: "sk-ant-ios-secret",
                label: "Work Claude Key",
                locale: .en
            )
            XCTAssertEqual(rawKeyCred?.credentialId, "cred_key_2")
            XCTAssertEqual(stateLock.withLock { $0.connectedApiKey }, "sk-ant-ios-secret")

            // 5. Multi-account rename, activate, health test & revoke
            let renamed = await vm.renameCredential(
                credentialId: "cred_oauth_1",
                label: "Claude Pro (Renamed)",
                locale: .en
            )
            XCTAssertEqual(renamed?.label, "Claude Pro (Renamed)")

            let activated = await vm.activateCredential(credentialId: "cred_oauth_1", locale: .en)
            XCTAssertEqual(activated?.active, true)

            let tested = await vm.testCredential(credentialId: "cred_oauth_1", locale: .en)
            XCTAssertEqual(tested?.ok, true)
            XCTAssertEqual(tested?.needsReauth, false)

            let revoked = await vm.revokeCredential(credentialId: "cred_oauth_1", locale: .en)
            XCTAssertTrue(revoked)

            // 6. Verify all Wave 2 public SwiftUI view constructors compile & instantiate cleanly
            _ = FabushiBillingCenterView(initialSection: "usage", coordinator: coordinator, router: router)
            _ = FabushiConnectProviderSheet(coordinator: coordinator, router: router)
            _ = FabushiUsageRingsWidget(coordinator: coordinator, router: router)
            _ = FabushiUsageRingsView(windows: vm.activeGoWindows, variant: .compact)

            await coordinator.shutdown()
        } catch {
            await coordinator.shutdown()
            throw error
        }
    }
}
