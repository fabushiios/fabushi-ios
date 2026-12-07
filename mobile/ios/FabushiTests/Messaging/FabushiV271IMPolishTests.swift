import Foundation
import os
import SwiftUI
import XCTest
@testable import Fabushi

@MainActor
final class FabushiV271IMPolishTests: XCTestCase, @unchecked Sendable {

    private struct Harness {
        let directory: URL
        let cacheDirectory: URL
        let keychain: FabushiKeychainStore
        let secKeychain: FabushiSecurityKeychainStore
        let server: M2bLoopbackHTTPTestServer
        let coordinator: FabushiCoordinator
        let cacheStore: FabushiMessagingCacheStore
        let store: FabushiMessagingStore
        let router: ShellNavigationRouter

        @MainActor
        func tearDown() async {
            store.shutdown()
            await coordinator.shutdown()
            server.stop()
            try? keychain.deletePassphrase()
            try? keychain.deleteAccountKey(accountId: "1001")
            try? keychain.deleteAccountKey(accountId: "6501")
            secKeychain.purgeAccountSecrets(accountId: "1001")
            secKeychain.purgeAccountSecrets(accountId: "6501")
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: cacheDirectory)
        }
    }

    private func makeHarness(
        authenticate: Bool = true,
        handler: @escaping @Sendable (M2bLoopbackHTTPTestServer.Request) -> M2bLoopbackHTTPTestServer.Response
    ) async throws -> Harness {
        let uuid = UUID().uuidString
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fabushi_v271_im_host_\(uuid)", isDirectory: true)
        let cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fabushi_v271_im_cache_\(uuid)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let keychain = FabushiKeychainStore(
            service: "com.ombhrum.fabushi.tests.v271.im.\(uuid)",
            account: "v271-im-test"
        )
        let secKeychain = FabushiSecurityKeychainStore(
            passcodeService: "com.ombhrum.fabushi.tests.v271.im.passcode.\(uuid)",
            passcodeAccount: "passcode-test",
            vaultKeyService: "com.ombhrum.fabushi.tests.v271.im.vault.\(uuid)",
            totpService: "com.ombhrum.fabushi.tests.v271.im.totp.\(uuid)"
        )
        let server = try M2bLoopbackHTTPTestServer(handler: handler)
        let coordinator = FabushiCoordinator(host: FabushiRustHostActor(), keychain: keychain)
        let cacheStore = FabushiMessagingCacheStore(baseDirectory: cacheDir)
        let router = ShellNavigationRouter(toastController: FabushiToastController(autoDismissEnabled: false))

        do {
            try await coordinator.start(
                appDataDirectory: dir,
                serverURL: server.baseURLString,
                testMode: true,
                startNetworkMonitor: false
            )
            if authenticate {
                _ = try await coordinator.setAuthSession(
                    FabushiSessionAuthParams(
                        userId: 1001,
                        username: "alice_v271",
                        sessionId: "sess-v271",
                        token: "tok-v271"
                    )
                )
            }
            let store = FabushiMessagingStore(coordinator: coordinator, cacheStore: cacheStore)
            store.prefetchDelayNanoseconds = 0
            return Harness(
                directory: dir,
                cacheDirectory: cacheDir,
                keychain: keychain,
                secKeychain: secKeychain,
                server: server,
                coordinator: coordinator,
                cacheStore: cacheStore,
                store: store,
                router: router
            )
        } catch {
            await coordinator.shutdown()
            server.stop()
            try? keychain.deletePassphrase()
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: cacheDir)
            throw error
        }
    }

    // MARK: - 1. Auth 2FA v2.6.0 HTTP 200 Challenge Envelope + `auth.verifyTwoFactor`

    func testAuth2FAV260Http200ChallengeAndVerifyTwoFactorEndToEnd() async throws {
        let harness = try await makeHarness(authenticate: false) { req in
            switch (req.method, req.path) {
            case ("GET", "/api/v1/auth/kdf-params"):
                return .json(404, #"{"error":"not_found"}"#)
            case ("POST", "/api/v1/auth/login"):
                return .json(
                    200,
                    #"{"requires_2fa":true,"challenge_token":"chal_v260_ios","hint":"jade dragon","user_id":6501}"#
                )
            case ("POST", "/api/v1/auth/2fa/verify"):
                if !req.bodyString.contains("CloudPass260!") {
                    return .json(401, #"{"error":"invalid_2fa_password"}"#)
                }
                return .json(
                    200,
                    #"{"user_id":6501,"username":"jade_user","session_id":"sess-6501","token":"tok-6501","first_name":"Jade"}"#
                )
            default:
                return .json(404, #"{"error":"not_found"}"#)
            }
        }
        do {
            let theme = FabushiTheme(locale: .en)
            let vm = FabushiAuthViewModel(
                coordinator: harness.coordinator,
                router: harness.router,
                securityKeychain: harness.secKeychain
            )
            vm.serverURLText = harness.server.baseURLString
            vm.usernameText = "jade_user"
            vm.passwordText = "PrimaryPass!260"

            // HTTP 200 { requires_2fa: true, challenge_token, hint } opens 2FA gate without committing session
            await vm.submitLogin(theme: theme)
            XCTAssertEqual(harness.coordinator.authState, .unauthenticated)
            XCTAssertEqual(vm.activeTwoFactorChallenge?.challengeToken, "chal_v260_ios")
            XCTAssertEqual(vm.activeTwoFactorChallenge?.hint, "jade dragon")
            XCTAssertNil(vm.errorMessage)

            // Complete 2FA via auth.verifyTwoFactor -> authenticates session cleanly
            vm.twoFactorPasswordText = "CloudPass260!"
            await vm.submitTwoFactorVerification(theme: theme)
            XCTAssertNil(vm.activeTwoFactorChallenge)
            XCTAssertEqual(
                harness.coordinator.authState,
                .authenticated(userId: 6501, username: "jade_user", accountId: "6501")
            )
            XCTAssertEqual(
                harness.server.requests(method: "POST", pathPrefix: "/api/v1/auth/2fa/verify").count,
                1
            )
            await harness.tearDown()
        } catch {
            await harness.tearDown()
            throw error
        }
    }

    // MARK: - 2. Document & Audio Captions (Codable Round-Trip, Backward Compat & Loopback Send)

    func testDocumentAndAudioCaptionCodableRoundTripBackwardCompatAndSendDurable() async throws {
        // 1. Codable round-trip for Document & Audio with caption
        let doc = FabushiMessageContent.document(
            fileId: "fid_doc_v271",
            fileName: "spec.pdf",
            mimeType: "application/pdf",
            sizeBytes: 8192,
            caption: "Review the v2.7.1 parity spec"
        )
        let docEncoded = try JSONEncoder().encode(doc)
        let docDecoded = try JSONDecoder().decode(FabushiMessageContent.self, from: docEncoded)
        XCTAssertEqual(docDecoded, doc)
        XCTAssertEqual(docDecoded.previewSummary, "Review the v2.7.1 parity spec")

        let audio = FabushiMessageContent.audio(
            fileId: "fid_aud_v271",
            duration: 120,
            title: "Design Sync",
            performer: "Fabushi",
            caption: "Decision at 1:15"
        )
        let audioEncoded = try JSONEncoder().encode(audio)
        let audioDecoded = try JSONDecoder().decode(FabushiMessageContent.self, from: audioEncoded)
        XCTAssertEqual(audioDecoded, audio)
        XCTAssertEqual(audioDecoded.previewSummary, "Decision at 1:15")

        // 2. Legacy payloads without caption deserialize cleanly as nil
        let legacyDocJSON = #"{"type":"Document","data":{"file_id":"fid_old","file_name":"old.pdf","mime_type":"application/pdf","size_bytes":512}}"#
        let legacyDoc = try JSONDecoder().decode(FabushiMessageContent.self, from: Data(legacyDocJSON.utf8))
        if case .document(let fid, let name, _, _, let caption) = legacyDoc {
            XCTAssertEqual(fid, "fid_old")
            XCTAssertEqual(name, "old.pdf")
            XCTAssertNil(caption)
        } else {
            XCTFail("Expected .document variant")
        }

        let legacyAudioJSON = #"{"type":"Audio","data":{"file_id":"fid_a_old","duration_seconds":30,"title":"Track"}}"#
        let legacyAudio = try JSONDecoder().decode(FabushiMessageContent.self, from: Data(legacyAudioJSON.utf8))
        if case .audio(let fid, let dur, let title, _, let caption) = legacyAudio {
            XCTAssertEqual(fid, "fid_a_old")
            XCTAssertEqual(dur, 30)
            XCTAssertEqual(title, "Track")
            XCTAssertNil(caption)
        } else {
            XCTFail("Expected .audio variant")
        }

        // 3. Loopback uploadAndSendAttachment forwards Document caption over real Rust host
        let capturedSendBodies = OSAllocatedUnfairLock<[String]>(initialState: [])
        let uploadCompleteJSON = #"{"file_id":"srv_doc_9","sha256":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855","size_bytes":16,"mime_type":"application/pdf","filename":"notes.pdf"}"#
        let harness = try await makeHarness { req in
            if req.method == "POST" && req.path == "/api/v1/media/upload" {
                return .json(200, uploadCompleteJSON)
            }
            if req.method == "POST" && req.path == "/api/v1/media/upload/init" {
                return .json(200, #"{"upload_id":"up_doc_9","chunk_size":1048576}"#)
            }
            if req.method == "PUT" && req.path.hasPrefix("/api/v1/media/upload/") && req.path.contains("/part/") {
                return .json(200, #"{"ok":true}"#)
            }
            if req.method == "POST" && req.path.hasPrefix("/api/v1/media/upload/") && req.path.hasSuffix("/complete") {
                return .json(200, uploadCompleteJSON)
            }
            if req.method == "POST" && req.path == "/api/v1/messages/send" {
                capturedSendBodies.withLock { $0.append(req.bodyString) }
                return .json(
                    200,
                    #"{"message_id":5001,"id":5001,"pts":10,"pts_count":1,"duplicate":false,"date_ms":1730000000000,"date":"2026-12-06T12:00:00Z","sender_id":1001,"chat_id":808,"text":"Attached PDF caption","status":"sent"}"#
                )
            }
            return .json(404, #"{"error":"not_found"}"#)
        }

        do {
            let resp = await harness.store.uploadAndSendAttachment(
                chatId: 808,
                fileName: "notes.pdf",
                mimeType: "application/pdf",
                data: Data("pdf-bytes-v271!!".utf8),
                caption: "Attached PDF caption",
                contentBuilder: { uploaded in
                    .document(
                        fileId: uploaded.fileId,
                        fileName: "notes.pdf",
                        mimeType: "application/pdf",
                        sizeBytes: uploaded.sizeBytes,
                        caption: "Attached PDF caption"
                    )
                }
            )
            XCTAssertEqual(resp?.messageId, 5001)
            let bodies = capturedSendBodies.withLock { $0 }
            XCTAssertEqual(bodies.count, 1)
            let firstBody = try XCTUnwrap(bodies.first)
            XCTAssertTrue(firstBody.contains("Attached PDF caption"))
            XCTAssertTrue(firstBody.contains("\"caption\""))
            await harness.tearDown()
        } catch {
            await harness.tearDown()
            throw error
        }
    }

    // MARK: - 3. Unified Click/Hold Voice Capture State Machine, Short/Silent Guard & Opt-In Server STT

    func testUnifiedVoiceCaptureClickVsHoldAndShortSilentGuardAndExplicitSTT() async throws {
        let machine = FabushiUnifiedVoiceCaptureStateMachine()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Quick tap (< 0.35s, small drag) transitions to hands-free .clickLocked
        XCTAssertTrue(machine.pressDown(at: t0))
        machine.updateMeter(elapsed: 0.12, level: 0.4)
        let tapAction = machine.pressUp(at: t0.addingTimeInterval(0.15), recordedDuration: 0.15, translation: CGSize(width: 2, height: -3))
        XCTAssertEqual(tapAction, .lockClickToRecord)
        XCTAssertTrue(machine.isHandsFreeLocked)

        // Locked recording with valid duration + peak finishes cleanly
        machine.updateMeter(elapsed: 1.4, level: 0.65)
        XCTAssertEqual(machine.finishLockedRecording(recordedDuration: 1.4), .sendRecording)
        XCTAssertEqual(machine.mode, .idle)

        // Press-and-hold with near-zero RMS peak is discarded by short/silent guard
        XCTAssertTrue(machine.pressDown(at: t0))
        machine.updateMeter(elapsed: 0.8, level: 0.002)
        let silentAction = machine.pressUp(at: t0.addingTimeInterval(0.8), recordedDuration: 0.8, translation: .zero)
        XCTAssertEqual(silentAction, .discardShortOrSilent)
        XCTAssertEqual(machine.lastDiscardReason, "short_or_silent")

        // Press-and-hold slide-left cancels recording
        XCTAssertTrue(machine.pressDown(at: t0))
        XCTAssertEqual(machine.dragChanged(translation: CGSize(width: -80, height: 0), at: t0.addingTimeInterval(0.4)), .cancelled)
        XCTAssertEqual(machine.mode, .idle)

        // Press-and-hold slide-up locks recording into .holdLocked
        XCTAssertTrue(machine.pressDown(at: t0))
        XCTAssertEqual(machine.dragChanged(translation: CGSize(width: 0, height: -64), at: t0.addingTimeInterval(0.4)), .remainLocked)
        if case .holdLocked = machine.mode {
            // Expected
        } else {
            XCTFail("Expected .holdLocked after upward slide")
        }

        // Pre-send review packs exact 63-byte 5-bit waveform
        machine.enterReview(durationSeconds: 3, samples: [0.1, 0.5, 0.8, 0.4, 0.2])
        if case .reviewReady(let duration, let waveform5Bit, _) = machine.mode {
            XCTAssertEqual(duration, 3)
            XCTAssertEqual(waveform5Bit.count, WaveformCodec5Bit.packedByteCount)
        } else {
            XCTFail("Expected .reviewReady")
        }

        // Explicit opt-in server transcription via imV2.transcribe over loopback
        let harness = try await makeHarness { req in
            switch (req.method, req.path) {
            case ("POST", "/api/v1/messages/transcribe"):
                return .json(200, #"{"file_id":"voice_optin_1","text":"Explicit server transcript"}"#)
            default:
                return .json(404, #"{"error":"not_found"}"#)
            }
        }

        do {
            let transcript = try await harness.store.client.transcribeVoiceServer(
                fileId: "voice_optin_1",
                chatId: 901,
                language: "en"
            )
            XCTAssertEqual(transcript, "Explicit server transcript")
            await harness.tearDown()
        } catch {
            await harness.tearDown()
            throw error
        }
    }

    // MARK: - 4. Streaming Bot Draft Ingestion, `LineReveal` Markdown Snapper & `imV2.*` Client Helpers

    func testStreamingBotDraftStoreIngestionLineRevealAndImV2ClientHelpers() async throws {
        // 1. LineReveal progressive drip, Markdown safety, 80ms end drain & Reduce Motion
        var reveal = FabushiStreamingLineReveal(refreshHz: 60.0, endDrainMs: 80.0, reducedMotion: false)
        reveal.update(streamKey: "901:42:1", text: "Hello **bold** and [docs](https://connect.ombhrum.com)", observedBatchDtMs: 40.0)
        let partial = reveal.tick(dtMs: 16.0)
        XCTAssertFalse(partial.hasSuffix("**"), "Markdown snapper must not expose dangling '**'")
        XCTAssertEqual(
            FabushiStreamingLineReveal.snapMarkdownSafePrefix("See [guide](https://connect.ombhrum.com)", characterLimit: 18),
            "See "
        )
        reveal.finish()
        XCTAssertEqual(reveal.tick(dtMs: 80.0), "Hello **bold** and [docs](https://connect.ombhrum.com)")
        XCTAssertTrue(reveal.seenStreamKeys.contains("901:42:1"))

        var reducedReveal = FabushiStreamingLineReveal(reducedMotion: true)
        reducedReveal.update(streamKey: "901:42:2", text: "Immediate reduced-motion flush")
        XCTAssertEqual(reducedReveal.visibleText, "Immediate reduced-motion flush")
        XCTAssertFalse(reducedReveal.needsAnimationFrame)

        // 2. Store ingestion: streaming_draft populates streamingBotDraftByChat WITHOUT clobbering user composer draft
        let harness = try await makeHarness { req in
            switch (req.method, req.path) {
            case ("POST", "/api/v1/messages/translate"):
                return .json(200, #"{"translated_text":"你好，法布施","to_lang":"zh-Hans"}"#)
            case ("POST", "/api/v1/media/webpage-preview"):
                return .json(200, #"{"url":"https://connect.ombhrum.com","title":"Fabushi"}"#)
            case ("GET", "/api/v1/iv/fetch"):
                return .json(200, #"{"url":"https://connect.ombhrum.com/post","title":"IV Post"}"#)
            default:
                return .json(404, #"{"error":"not_found"}"#)
            }
        }

        do {
            let botChat = FabushiMessagingChat(chatId: 901, title: "Fabushi Bot", kind: "bot", chatType: 3, isBot: true)
            harness.store.upsertChat(botChat)
            await harness.store.updateComposerDraft(chatId: 901, text: "User unsent draft", persistRemote: false)

            let gen = harness.coordinator.accountScopeGeneration
            let streamEv = FabushiDomainEvent.parse(
                seq: 10,
                generation: gen,
                timestampMs: 1_730_000_010_000,
                type: "botActivityChanged",
                rawPayloadJSON: #"{"chat_id":901,"bot_user_id":42,"state":"streaming_draft","detail":"Draft chunk one..."}"#
            )
            XCTAssertTrue(harness.store.ingestDomainEvent(streamEv))
            XCTAssertEqual(harness.store.streamingBotDraftByChat[901]?.text, "Draft chunk one...")

            // Companion DraftUpdated from sendMessageDraft updates draftId without wiping user's composer draft!
            let companionDraftEv = FabushiDomainEvent.parse(
                seq: 11,
                generation: gen,
                timestampMs: 1_730_000_011_000,
                type: "draftUpdated",
                rawPayloadJSON: #"{"chat_id":901,"topic_id":null,"draft":{"chat_id":901,"text":"Draft chunk one and two","reply_to_msg_id":7,"date_ms":1730000011000}}"#
            )
            XCTAssertTrue(harness.store.ingestDomainEvent(companionDraftEv))
            XCTAssertEqual(harness.store.streamingBotDraftByChat[901]?.draftId, 7)
            XCTAssertEqual(harness.store.streamingBotDraftByChat[901]?.text, "Draft chunk one and two")
            XCTAssertEqual(harness.store.unsentDraftTextByChat[901], "User unsent draft")

            // Committed bot message clears streamingBotDraftByChat cleanly
            let finalMsgEv = FabushiDomainEvent.parse(
                seq: 12,
                generation: gen,
                timestampMs: 1_730_000_012_000,
                type: "newMessage",
                rawPayloadJSON: #"{"id":9001,"chat_id":901,"sender_id":42,"date":"2026-12-06T12:00:00Z","content":{"type":"Text","data":{"text":"Final committed bot answer","entities":[]}}}"#
            )
            XCTAssertTrue(harness.store.ingestDomainEvent(finalMsgEv))
            XCTAssertNil(harness.store.streamingBotDraftByChat[901])
            XCTAssertEqual(harness.store.messagesByChat[901]?.last?.text, "Final committed bot answer")

            // 3. Typed imV2.* host client helpers
            let translated = try await harness.store.client.translateMessage(text: "Hello", toLang: "zh-Hans")
            XCTAssertEqual(translated["translated_text"]?.stringValue, "你好，法布施")
            let preview = try await harness.store.client.fetchLinkPreview(url: "https://connect.ombhrum.com")
            XCTAssertEqual(preview["title"]?.stringValue, "Fabushi")
            let iv = try await harness.store.client.fetchInstantViewV2(url: "https://connect.ombhrum.com/post")
            XCTAssertEqual(iv["title"]?.stringValue, "IV Post")
            await harness.tearDown()
        } catch {
            await harness.tearDown()
            throw error
        }
    }

    // MARK: - 5. Zero-Telegram User-Facing Brand Guard

    func testZeroTelegramBrandGuardAcrossMessagingStringsAndViews() {
        let forbiddenBrands = ["telegram", "t.me", "mtproto", "电报"]
        for key in FabushiMessagingStrings.Key.allCases {
            for locale in [FabushiLocale.en, FabushiLocale.zhHans] {
                let value = FabushiMessagingStrings.localized(key, locale: locale)
                for brand in forbiddenBrands {
                    XCTAssertFalse(
                        value.localizedCaseInsensitiveContains(brand),
                        "Forbidden brand '\(brand)' leaked in messaging string \(key.rawValue) (\(locale)): \(value)"
                    )
                }
            }
        }

        // Smoke-instantiate FabushiStreamingBotDraftBubbleView
        let bubble = FabushiStreamingBotDraftBubbleView(
            draft: FabushiStreamingBotDraft(chatId: 901, botUserId: 42, draftId: 1, text: "Streaming preview")
        )
        XCTAssertEqual(bubble.draft.text, "Streaming preview")
    }
}
