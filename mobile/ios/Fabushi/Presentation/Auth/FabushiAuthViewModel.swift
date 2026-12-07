import Foundation
import Observation
import os
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Swift 6 Strictly-Typed Sendable Cooperative Task Bag

public final class FabushiCancellableTaskBag: Sendable {
    private let lock = OSAllocatedUnfairLock<[String: Task<Void, Never>]>(initialState: [:])

    public init() {}

    public func replace(key: String, with task: Task<Void, Never>) {
        let previous = lock.withLock { map -> Task<Void, Never>? in
            let old = map[key]
            map[key] = task
            return old
        }
        previous?.cancel()
    }

    public func cancel(key: String) {
        let task = lock.withLock { $0.removeValue(forKey: key) }
        task?.cancel()
    }

    public func cancelAll() {
        let tasks = lock.withLock { map -> [Task<Void, Never>] in
            let values = Array(map.values)
            map.removeAll()
            return values
        }
        for task in tasks {
            task.cancel()
        }
    }
}

// MARK: - Auth Wizard Modes & Channels

public enum FabushiAuthPresentationMode: Sendable {
    case primaryGate
    case addAccount
}

public enum FabushiAuthTabMode: String, CaseIterable, Sendable, Identifiable {
    case signIn
    case register

    public var id: String { rawValue }
}

public enum FabushiOTPChannel: String, CaseIterable, Sendable, Identifiable {
    case phone
    case email

    public var id: String { rawValue }
}

// MARK: - Unified Authentication ViewModel (F01–F05)

@MainActor
@Observable
public final class FabushiAuthViewModel {
    public let mode: FabushiAuthPresentationMode
    public let useFastKdfForTests: Bool
    public let pollIntervalNanoseconds: UInt64

    @ObservationIgnored private let coordinator: FabushiCoordinator
    @ObservationIgnored private let router: ShellNavigationRouter
    @ObservationIgnored private let launchConfiguration: FabushiLaunchConfiguration
    @ObservationIgnored private let securityKeychain: FabushiSecurityKeychainStore
    @ObservationIgnored private let passkeyController: FabushiWebAuthnPasskeyController
    @ObservationIgnored private let alipayWebController: FabushiAlipayWebAuthController
    @ObservationIgnored private let onAuthenticatedCallback: (() -> Void)?
    @ObservationIgnored private let taskBag = FabushiCancellableTaskBag()
    @ObservationIgnored private var hasViewDisappeared: Bool = false
    @ObservationIgnored public private(set) var serverSwitchGeneration: UInt64 = 0
    @ObservationIgnored private var activeSubmissionToken: UInt64 = 0
    @ObservationIgnored private var generatedEmergencyKitAccountId: String? = nil
    @ObservationIgnored private var generatedEmergencyKitGeneration: UInt64? = nil

    // Core F01 Form State
    public var serverURLText: String
    public var serverURLError: String?
    public var authTab: FabushiAuthTabMode = .signIn
    public var usernameText: String = ""
    public var passwordText: String = ""
    public var firstNameText: String = ""

    // F02 OTP State
    public var otpChannel: FabushiOTPChannel = .phone
    public var selectedDialCode: FabushiCountryDialCode = FabushiCountryDialCode.commonCodes[0]
    public var phoneText: String = ""
    public var emailText: String = ""
    public var otpCodeText: String = ""
    public var phoneCodeHash: String?
    public var otpCodeSent: Bool = false
    public var otpResendRemainingSeconds: Int = 0
    public var otpStatusMessage: String?

    // F03 Alipay QR & OAuth State
    public var alipayAttemptId: String?
    public var alipayLoginURL: String?
    public var alipayExpectedState: String?
    public var alipayExpiresAtMs: Int64?
    public var alipayStatusText: String?
    public var isAlipayActive: Bool = false
    #if canImport(UIKit)
    public var alipayQRImage: UIImage?
    #endif

    // F04 Cross-Device QR Pairing State
    public var qrPairToken: String?
    public var qrPairURL: String?
    public var qrPairExpiresAtMs: Int64?
    public var qrPairStatusText: String?
    public var isQrPairActive: Bool = false
    #if canImport(UIKit)
    public var qrPairImage: UIImage?
    #endif

    // F05 Cloud 2FA Gate State
    public var activeTwoFactorChallenge: FabushiTwoFactorChallenge?
    public var twoFactorPasswordText: String = ""

    // Global Feedback & One-Time Emergency Kit (D4)
    public var isSubmitting: Bool = false
    public var errorMessage: String?
    public var generatedEmergencyKit: String? {
        didSet {
            if generatedEmergencyKit == nil {
                generatedEmergencyKitAccountId = nil
                generatedEmergencyKitGeneration = nil
            }
        }
    }
    public var hasAcknowledgedEmergencyKitSaved: Bool = false
    public var didCopyEmergencyKit: Bool = false
    public var lastCompletedVaultBootstrap: Bool = false

    public var isAwaitingEmergencyKitBackup: Bool {
        guard let kit = generatedEmergencyKit else { return false }
        return !kit.isEmpty
    }

    public init(
        coordinator: FabushiCoordinator,
        router: ShellNavigationRouter,
        launchConfiguration: FabushiLaunchConfiguration = .current,
        mode: FabushiAuthPresentationMode = .primaryGate,
        securityKeychain: FabushiSecurityKeychainStore = .shared,
        useFastKdfForTests: Bool = false,
        pollIntervalNanoseconds: UInt64 = 2_000_000_000,
        onAuthenticated: (() -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.router = router
        self.launchConfiguration = launchConfiguration
        self.mode = mode
        self.securityKeychain = securityKeychain
        self.passkeyController = FabushiWebAuthnPasskeyController()
        self.alipayWebController = FabushiAlipayWebAuthController()
        self.useFastKdfForTests = useFastKdfForTests
        self.pollIntervalNanoseconds = max(50_000_000, pollIntervalNanoseconds)
        self.onAuthenticatedCallback = onAuthenticated
        self.serverURLText = launchConfiguration.serverURL ?? coordinator.settingsStore.activeServerURL
    }

    deinit {
        taskBag.cancelAll()
    }

    public func cancelActiveTasks() {
        taskBag.cancelAll()
        alipayWebController.cancel()
    }

    public func handleViewAppear() {
        hasViewDisappeared = false
    }

    /// Teardown safety net invoked from `FabushiAuthWizardView.onDisappear`.
    /// Always cancels active tasks, rescues any unacknowledged one-time Emergency Kit into the
    /// persistent Shell banner ONLY when the owning account & session generation are still active
    /// (never resurrecting a departed account's kit after logout or account switch), wipes the
    /// ViewModel copy, and releases any onboarding hold so `ShellNavigationRouter` never leaks a gate.
    public func handleViewDisappear() {
        hasViewDisappeared = true
        cancelActiveTasks()
        if let kit = generatedEmergencyKit, !kit.isEmpty {
            if let ownerId = verifiedEmergencyKitOwnerAccountId() {
                router.presentPendingEmergencyKit(kit, forAccountId: ownerId)
            }
            clearGeneratedEmergencyKit()
        }
        router.endAuthOnboardingHold(isAddAccount: mode == .addAccount)
    }

    private func clearGeneratedEmergencyKit() {
        generatedEmergencyKit = nil
        generatedEmergencyKitAccountId = nil
        generatedEmergencyKitGeneration = nil
        hasAcknowledgedEmergencyKitSaved = false
        didCopyEmergencyKit = false
    }

    private func verifiedEmergencyKitOwnerAccountId() -> String? {
        guard coordinator.authState != .unauthenticated,
              let rawOwnerId = generatedEmergencyKitAccountId
        else {
            return nil
        }
        let ownerId = rawOwnerId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ownerId.isEmpty, coordinator.activeAccountId == ownerId else {
            return nil
        }
        if let expectedGeneration = generatedEmergencyKitGeneration,
           coordinator.accountScopeGeneration != expectedGeneration {
            return nil
        }
        return ownerId
    }

    private func beginSubmission() -> UInt64 {
        activeSubmissionToken &+= 1
        let token = activeSubmissionToken
        isSubmitting = true
        return token
    }

    private func endSubmission(_ token: UInt64) {
        if activeSubmissionToken == token {
            isSubmitting = false
        }
    }

    public func clearErrors() {
        serverURLError = nil
        errorMessage = nil
    }

    // MARK: - Server URL Validation & Synchronization

    public func applyServerURLIfNeeded(theme: FabushiTheme) async -> Bool {
        serverURLError = nil
        guard let normalized = FabushiAuthValidation.validateServerURL(serverURLText) else {
            serverURLError = theme.localized("hig.auth.invalidServerURL")
            return false
        }
        serverURLText = normalized

        guard normalized != coordinator.settingsStore.activeServerURL else {
            return true
        }

        // v1.6.10 M2-D2 (D10-04 / t5_51): Cancel active Alipay/QR/OTP countdown tasks,
        // scrub previous-server OTP/2FA state, and advance serverSwitchGeneration so any
        // concurrent pre-switch poll/submit discards its stale response.
        serverSwitchGeneration &+= 1
        let switchGen = serverSwitchGeneration
        activeSubmissionToken &+= 1
        isSubmitting = false
        cancelAlipayLogin()
        cancelQrPair()
        taskBag.cancel(key: "otpCountdown")
        clearGeneratedEmergencyKit()
        router.endAuthOnboardingHold(isAddAccount: mode == .addAccount)
        phoneCodeHash = nil
        otpCodeSent = false
        otpCodeText = ""
        otpResendRemainingSeconds = 0
        otpStatusMessage = nil
        activeTwoFactorChallenge = nil
        twoFactorPasswordText = ""

        do {
            _ = try await coordinator.setServerURL(normalized)
            guard serverSwitchGeneration == switchGen else {
                return false
            }
            return true
        } catch {
            if serverSwitchGeneration == switchGen {
                serverURLError = error.localizedDescription
            }
            return false
        }
    }

    // MARK: - F01: Password Login (Split-Key V2 + Legacy V1 Silent Upgrade)

    public func submitLogin(theme: FabushiTheme) async {
        clearErrors()
        guard await applyServerURLIfNeeded(theme: theme) else { return }
        let capturedSwitchGen = serverSwitchGeneration

        let trimmedUsername = usernameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUsername.isEmpty, !passwordText.isEmpty else {
            errorMessage = theme.localized("hig.auth.missingCredentials")
            return
        }

        let submissionToken = beginSubmission()
        defer { endSubmission(submissionToken) }

        do {
            let kdfParamsResponse = try await fetchKdfParamsOrFallback(username: trimmedUsername)
            guard serverSwitchGeneration == capturedSwitchGen else { return }

            if let kdf = kdfParamsResponse, kdf.authVersion >= 2 {
                let derived: FabushiDeriveSplitKeyResponse = try await coordinator.dispatchFenced(
                    method: FabushiRPCNamespace.vault.method("deriveSplitKey"),
                    params: FabushiDeriveSplitKeyRequest(
                        password: passwordText,
                        saltB64: kdf.authSaltB64,
                        kdfParams: kdf.kdfParams,
                        fastKdf: nil
                    )
                )
                guard serverSwitchGeneration == capturedSwitchGen else { return }

                let envelope: FabushiRPCEnvelopeResult<FabushiAuthSessionResponse> = try await coordinator.dispatchAuthTransition(
                    method: FabushiRPCNamespace.auth.method("loginSplitKey"),
                    params: FabushiSplitKeyLoginRequest(
                        username: trimmedUsername,
                        deviceName: "Fabushi iOS",
                        authVerifierB64: derived.authVerifierB64
                    ),
                    extractIdentity: { (res: FabushiAuthSessionResponse) in res.identityTuple }
                )
                guard serverSwitchGeneration == capturedSwitchGen else { return }
                if activateTwoFactorChallengeIfPresent(envelope.result) {
                    return
                }

                let postLoginMutationEpoch = coordinator.sessionMutationEpoch
                var bootstrapSessionValid = true
                if let identity = envelope.result.identityTuple {
                    bootstrapSessionValid = await bootstrapVaultAfterSplitKeyLogin(
                        userId: identity.userId,
                        password: passwordText,
                        vaultKekB64: derived.vaultKekB64,
                        saltB64: derived.authSaltB64,
                        kdfParams: derived.kdfParams,
                        expectedGeneration: envelope.generation,
                        expectedMutationEpoch: postLoginMutationEpoch
                    )
                }
                guard bootstrapSessionValid,
                      serverSwitchGeneration == capturedSwitchGen,
                      coordinator.accountScopeGeneration == envelope.generation,
                      coordinator.sessionMutationEpoch == postLoginMutationEpoch,
                      coordinator.authState != .unauthenticated
                else {
                    return
                }
                completeAuthentication(expectedGeneration: envelope.generation)
            } else {
                let envelope: FabushiRPCEnvelopeResult<FabushiAuthSessionResponse> = try await coordinator.dispatchAuthTransition(
                    method: FabushiRPCNamespace.auth.method("login"),
                    params: FabushiLegacyLoginRequest(
                        username: trimmedUsername,
                        password: passwordText,
                        deviceName: "Fabushi iOS"
                    ),
                    extractIdentity: { (res: FabushiAuthSessionResponse) in res.identityTuple }
                )
                guard serverSwitchGeneration == capturedSwitchGen else { return }
                if activateTwoFactorChallengeIfPresent(envelope.result) {
                    return
                }

                let postLoginMutationEpoch = coordinator.sessionMutationEpoch
                var bootstrapSessionValid = true
                if let identity = envelope.result.identityTuple {
                    bootstrapSessionValid = await silentlyUpgradeLegacyV1ToSplitKeyV2(
                        userId: identity.userId,
                        oldPassword: passwordText,
                        expectedGeneration: envelope.generation,
                        expectedMutationEpoch: postLoginMutationEpoch
                    )
                }
                guard bootstrapSessionValid,
                      serverSwitchGeneration == capturedSwitchGen,
                      coordinator.accountScopeGeneration == envelope.generation,
                      coordinator.sessionMutationEpoch == postLoginMutationEpoch,
                      coordinator.authState != .unauthenticated
                else {
                    return
                }
                completeAuthentication(expectedGeneration: envelope.generation)
            }
        } catch {
            if serverSwitchGeneration == capturedSwitchGen {
                handleAuthError(error, isQrPair: false)
            }
        }
    }

    // MARK: - F01: Split-Key V2 Registration (Zero Plaintext Password on Wire)

    public func submitRegistration(theme: FabushiTheme) async {
        clearErrors()
        guard await applyServerURLIfNeeded(theme: theme) else { return }
        let capturedSwitchGen = serverSwitchGeneration

        let trimmedUsername = usernameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUsername.isEmpty, !passwordText.isEmpty else {
            errorMessage = theme.localized("hig.auth.missingCredentials")
            return
        }

        let resolvedFirstName = firstNameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? trimmedUsername
            : firstNameText.trimmingCharacters(in: .whitespacesAndNewlines)

        let submissionToken = beginSubmission()
        defer { endSubmission(submissionToken) }

        do {
            let derived: FabushiDeriveSplitKeyResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.vault.method("deriveSplitKey"),
                params: FabushiDeriveSplitKeyRequest(
                    password: passwordText,
                    saltB64: nil,
                    kdfParams: nil,
                    fastKdf: useFastKdfForTests ? true : nil
                )
            )
            guard serverSwitchGeneration == capturedSwitchGen else { return }

            let trimmedEmail = emailText.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedOtp = otpCodeText.trimmingCharacters(in: .whitespacesAndNewlines)

            if !hasViewDisappeared {
                router.beginAuthOnboardingHold(isAddAccount: mode == .addAccount)
            }

            let envelope: FabushiRPCEnvelopeResult<FabushiAuthSessionResponse>
            if !trimmedEmail.isEmpty && !trimmedOtp.isEmpty && FabushiAuthValidation.isValidEmail(trimmedEmail) {
                envelope = try await coordinator.dispatchAuthTransition(
                    method: FabushiRPCNamespace.auth.method("emailRegisterSplitKey"),
                    params: FabushiSplitKeyEmailRegisterRequest(
                        email: trimmedEmail,
                        code: trimmedOtp,
                        username: trimmedUsername,
                        password: nil,
                        firstName: resolvedFirstName,
                        lastName: nil,
                        deviceName: "Fabushi iOS",
                        authVersion: 2,
                        authSaltB64: derived.authSaltB64,
                        authVerifierB64: derived.authVerifierB64,
                        kdfParams: derived.kdfParams
                    ),
                    extractIdentity: { $0.identityTuple }
                )
            } else {
                envelope = try await coordinator.dispatchAuthTransition(
                    method: FabushiRPCNamespace.auth.method("registerSplitKey"),
                    params: FabushiSplitKeyRegisterRequest(
                        username: trimmedUsername,
                        password: nil,
                        firstName: resolvedFirstName,
                        lastName: nil,
                        deviceName: "Fabushi iOS",
                        autoWelcome: false,
                        authVersion: 2,
                        authSaltB64: derived.authSaltB64,
                        authVerifierB64: derived.authVerifierB64,
                        kdfParams: derived.kdfParams
                    ),
                    extractIdentity: { $0.identityTuple }
                )
            }

            guard serverSwitchGeneration == capturedSwitchGen else { return }
            if activateTwoFactorChallengeIfPresent(envelope.result) {
                return
            }

            let postLoginMutationEpoch = coordinator.sessionMutationEpoch
            var bootstrapSessionValid = true
            if let identity = envelope.result.identityTuple {
                bootstrapSessionValid = await initializeAndUploadSplitKeyVault(
                    userId: identity.userId,
                    password: passwordText,
                    saltB64: derived.authSaltB64,
                    kdfParams: derived.kdfParams,
                    presentInShellBanner: false,
                    expectedGeneration: envelope.generation,
                    expectedMutationEpoch: postLoginMutationEpoch
                )
            }
            guard bootstrapSessionValid,
                  serverSwitchGeneration == capturedSwitchGen,
                  coordinator.accountScopeGeneration == envelope.generation,
                  coordinator.sessionMutationEpoch == postLoginMutationEpoch,
                  coordinator.authState != .unauthenticated
            else {
                clearGeneratedEmergencyKit()
                if serverSwitchGeneration == capturedSwitchGen {
                    router.endAuthOnboardingHold(isAddAccount: mode == .addAccount)
                }
                return
            }
            finishAuthenticationOrRequireEmergencyKitBackup(expectedGeneration: envelope.generation)
        } catch {
            if serverSwitchGeneration == capturedSwitchGen {
                router.endAuthOnboardingHold(isAddAccount: mode == .addAccount)
                handleAuthError(error, isQrPair: false)
            }
        }
    }

    // MARK: - F02: Phone SMS & Email OTP Verification

    public func sendOTP(theme: FabushiTheme) async {
        clearErrors()
        otpStatusMessage = nil
        guard await applyServerURLIfNeeded(theme: theme) else { return }
        let capturedSwitchGen = serverSwitchGeneration

        let submissionToken = beginSubmission()
        defer { endSubmission(submissionToken) }

        do {
            switch otpChannel {
            case .phone:
                guard let normalizedPhone = FabushiAuthValidation.normalizeE164Phone(
                    countryCode: selectedDialCode.dialCode,
                    rawNumber: phoneText
                ) else {
                    errorMessage = theme.localized("hig.auth.invalidPhone")
                    return
                }
                let response: FabushiPhoneSendCodeResponse = try await coordinator.dispatchFenced(
                    method: FabushiRPCNamespace.auth.method("phoneSendCode"),
                    params: FabushiPhoneSendCodeRequest(phone: normalizedPhone)
                )
                guard serverSwitchGeneration == capturedSwitchGen else { return }
                phoneCodeHash = response.phoneCodeHash
                otpCodeSent = true
                otpStatusMessage = theme.localized("hig.auth.otpSent")
                let cooldown = max(1, min(300, Int(response.resendAfterMs / 1_000)))
                startOtpCountdown(seconds: cooldown > 0 ? cooldown : 60)

            case .email:
                let trimmedEmail = emailText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard FabushiAuthValidation.isValidEmail(trimmedEmail) else {
                    errorMessage = theme.localized("hig.auth.invalidEmail")
                    return
                }
                let response: FabushiEmailSendCodeResponse = try await coordinator.dispatchFenced(
                    method: FabushiRPCNamespace.auth.method("emailSendCode"),
                    params: FabushiEmailSendCodeRequest(email: trimmedEmail)
                )
                guard serverSwitchGeneration == capturedSwitchGen else { return }
                otpCodeSent = response.sent
                otpStatusMessage = theme.localized("hig.auth.otpSent")
                let cooldown = max(1, min(300, Int(response.cooldownSeconds)))
                startOtpCountdown(seconds: cooldown)
            }
        } catch {
            if serverSwitchGeneration == capturedSwitchGen {
                handleAuthError(error, isQrPair: false)
            }
        }
    }

    public func verifyOTP(theme: FabushiTheme) async {
        clearErrors()
        guard await applyServerURLIfNeeded(theme: theme) else { return }
        let capturedSwitchGen = serverSwitchGeneration

        let trimmedCode = otpCodeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedCode.count >= 4, trimmedCode.count <= 8 else {
            errorMessage = theme.localized("hig.auth.invalidOTPCode")
            return
        }

        let submissionToken = beginSubmission()
        defer { endSubmission(submissionToken) }

        do {
            switch otpChannel {
            case .phone:
                guard let normalizedPhone = FabushiAuthValidation.normalizeE164Phone(
                    countryCode: selectedDialCode.dialCode,
                    rawNumber: phoneText
                ) else {
                    errorMessage = theme.localized("hig.auth.invalidPhone")
                    return
                }
                let trimmedUsername = usernameText.trimmingCharacters(in: .whitespacesAndNewlines)
                let envelope: FabushiRPCEnvelopeResult<FabushiAuthSessionResponse> = try await coordinator.dispatchAuthTransition(
                    method: FabushiRPCNamespace.auth.method("phoneVerify"),
                    params: FabushiPhoneVerifyRequest(
                        phone: normalizedPhone,
                        phoneCodeHash: phoneCodeHash,
                        code: trimmedCode,
                        username: trimmedUsername.isEmpty ? nil : trimmedUsername,
                        password: nil,
                        firstName: firstNameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? nil
                            : firstNameText.trimmingCharacters(in: .whitespacesAndNewlines),
                        lastName: nil,
                        deviceName: "Fabushi iOS"
                    ),
                    extractIdentity: { (res: FabushiAuthSessionResponse) in res.identityTuple }
                )
                guard serverSwitchGeneration == capturedSwitchGen else { return }
                if activateTwoFactorChallengeIfPresent(envelope.result) {
                    return
                }
                completeAuthentication(expectedGeneration: envelope.generation)

            case .email:
                let trimmedEmail = emailText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard FabushiAuthValidation.isValidEmail(trimmedEmail) else {
                    errorMessage = theme.localized("hig.auth.invalidEmail")
                    return
                }
                let trimmedUsername = usernameText.trimmingCharacters(in: .whitespacesAndNewlines)
                if authTab == .register, !trimmedUsername.isEmpty, !passwordText.isEmpty {
                    let derived: FabushiDeriveSplitKeyResponse = try await coordinator.dispatchFenced(
                        method: FabushiRPCNamespace.vault.method("deriveSplitKey"),
                        params: FabushiDeriveSplitKeyRequest(
                            password: passwordText,
                            saltB64: nil,
                            kdfParams: nil,
                            fastKdf: useFastKdfForTests ? true : nil
                        )
                    )
                    guard serverSwitchGeneration == capturedSwitchGen else { return }
                    let resolvedFirst = firstNameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? trimmedUsername
                        : firstNameText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !hasViewDisappeared {
                        router.beginAuthOnboardingHold(isAddAccount: mode == .addAccount)
                    }
                    let envelope: FabushiRPCEnvelopeResult<FabushiAuthSessionResponse> = try await coordinator.dispatchAuthTransition(
                        method: FabushiRPCNamespace.auth.method("emailRegisterSplitKey"),
                        params: FabushiSplitKeyEmailRegisterRequest(
                            email: trimmedEmail,
                            code: trimmedCode,
                            username: trimmedUsername,
                            password: nil,
                            firstName: resolvedFirst,
                            lastName: nil,
                            deviceName: "Fabushi iOS",
                            authVersion: 2,
                            authSaltB64: derived.authSaltB64,
                            authVerifierB64: derived.authVerifierB64,
                            kdfParams: derived.kdfParams
                        ),
                        extractIdentity: { (res: FabushiAuthSessionResponse) in res.identityTuple }
                    )
                    guard serverSwitchGeneration == capturedSwitchGen else { return }
                    if activateTwoFactorChallengeIfPresent(envelope.result) {
                        return
                    }
                    let postLoginMutationEpoch = coordinator.sessionMutationEpoch
                    var bootstrapSessionValid = true
                    if let identity = envelope.result.identityTuple {
                        bootstrapSessionValid = await initializeAndUploadSplitKeyVault(
                            userId: identity.userId,
                            password: passwordText,
                            saltB64: derived.authSaltB64,
                            kdfParams: derived.kdfParams,
                            presentInShellBanner: false,
                            expectedGeneration: envelope.generation,
                            expectedMutationEpoch: postLoginMutationEpoch
                        )
                    }
                    guard bootstrapSessionValid,
                          serverSwitchGeneration == capturedSwitchGen,
                          coordinator.accountScopeGeneration == envelope.generation,
                          coordinator.sessionMutationEpoch == postLoginMutationEpoch,
                          coordinator.authState != .unauthenticated
                    else {
                        clearGeneratedEmergencyKit()
                        if serverSwitchGeneration == capturedSwitchGen {
                            router.endAuthOnboardingHold(isAddAccount: mode == .addAccount)
                        }
                        return
                    }
                    finishAuthenticationOrRequireEmergencyKitBackup(expectedGeneration: envelope.generation)
                } else {
                    let envelope: FabushiRPCEnvelopeResult<FabushiAuthSessionResponse> = try await coordinator.dispatchAuthTransition(
                        method: FabushiRPCNamespace.auth.method("emailVerify"),
                        params: FabushiEmailVerifyRequest(email: trimmedEmail, code: trimmedCode),
                        extractIdentity: { (res: FabushiAuthSessionResponse) in res.identityTuple }
                    )
                    guard serverSwitchGeneration == capturedSwitchGen else { return }
                    if activateTwoFactorChallengeIfPresent(envelope.result) {
                        return
                    }
                    completeAuthentication(expectedGeneration: envelope.generation)
                }
            }
        } catch {
            if serverSwitchGeneration == capturedSwitchGen {
                router.endAuthOnboardingHold(isAddAccount: mode == .addAccount)
                handleAuthError(error, isQrPair: false)
            }
        }
    }

    // MARK: - F03: Alipay QR Polling & Mobile OAuth Callback

    public func startAlipayLogin(theme: FabushiTheme) async {
        clearErrors()
        cancelAlipayLogin()
        guard await applyServerURLIfNeeded(theme: theme) else { return }
        let capturedSwitchGen = serverSwitchGeneration

        let submissionToken = beginSubmission()
        defer { endSubmission(submissionToken) }

        do {
            let startResp: FabushiAlipayStartResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.auth.method("alipayStart"),
                params: FabushiEmptyParams()
            )
            guard serverSwitchGeneration == capturedSwitchGen else { return }
            alipayAttemptId = startResp.attemptId
            alipayLoginURL = startResp.loginUrl
            alipayExpectedState = FabushiAuthValidation.extractStateQueryParam(from: startResp.loginUrl)
            alipayExpiresAtMs = startResp.expiresAtMs
            #if canImport(UIKit)
            alipayQRImage = FabushiQRCodeRenderer.renderQRCodeImage(from: startResp.loginUrl)
            #endif
            alipayStatusText = theme.localized("hig.auth.alipayWaiting")
            isAlipayActive = true

            startAlipayPollingLoop(attemptId: startResp.attemptId, theme: theme)
        } catch {
            if serverSwitchGeneration == capturedSwitchGen {
                handleAuthError(error, isQrPair: false)
            }
        }
    }

    public func cancelAlipayLogin() {
        taskBag.cancel(key: "alipayPoll")
        alipayWebController.cancel()
        isAlipayActive = false
        alipayAttemptId = nil
        alipayLoginURL = nil
        alipayExpectedState = nil
        alipayExpiresAtMs = nil
        alipayStatusText = nil
        #if canImport(UIKit)
        alipayQRImage = nil
        #endif
    }

    public func launchAlipayMobileOAuth(theme: FabushiTheme) {
        guard let urlString = alipayLoginURL, let url = URL(string: urlString) else {
            return
        }
        let capturedSwitchGen = serverSwitchGeneration
        let capturedAttemptId = alipayAttemptId
        alipayWebController.startOAuthSession(url: url, callbackScheme: "fabushi") { [weak self] result in
            guard let self else { return }
            guard self.serverSwitchGeneration == capturedSwitchGen,
                  self.isAlipayActive,
                  self.alipayAttemptId == capturedAttemptId
            else {
                return
            }
            switch result {
            case .success(let callbackURL):
                Task { @MainActor in
                    guard self.serverSwitchGeneration == capturedSwitchGen,
                          self.isAlipayActive,
                          self.alipayAttemptId == capturedAttemptId
                    else {
                        return
                    }
                    await self.handleAuthCallbackURL(callbackURL, theme: theme)
                }
            case .failure(let error):
                self.errorMessage = error.localizedDescription
            }
        }
    }

    @discardableResult
    public func handleAuthCallbackURL(_ url: URL, theme: FabushiTheme) async -> Bool {
        guard let parsed = FabushiAuthValidation.parseAlipayCallbackURL(url) else {
            return false
        }
        if let expected = alipayExpectedState,
           let incoming = parsed.state,
           expected != incoming {
            errorMessage = theme.localized("hig.auth.alipayStateMismatch")
            return false
        }
        if isAlipayActive, alipayAttemptId != nil {
            await pollAlipayOnce(theme: theme)
            return true
        }
        return false
    }

    @discardableResult
    public func pollAlipayOnce(theme: FabushiTheme) async -> FabushiAlipayPollResponse? {
        guard let attemptId = alipayAttemptId else { return nil }
        let capturedSwitchGen = serverSwitchGeneration
        if let expiresAtMs = alipayExpiresAtMs,
           expiresAtMs > 0,
           Int64(Date().timeIntervalSince1970 * 1_000) > expiresAtMs {
            taskBag.cancel(key: "alipayPoll")
            alipayStatusText = theme.localized("hig.auth.alipayExpired")
            return nil
        }

        do {
            let envelope: FabushiRPCEnvelopeResult<FabushiAlipayPollResponse> = try await coordinator.dispatchAuthTransition(
                method: FabushiRPCNamespace.auth.method("alipayPoll"),
                params: FabushiAlipayPollRequest(attemptId: attemptId),
                extractIdentity: { (res: FabushiAlipayPollResponse) in res.resolvedIdentity() }
            )
            guard serverSwitchGeneration == capturedSwitchGen, alipayAttemptId == attemptId else {
                return nil
            }
            let poll = envelope.result
            if poll.isCompleted {
                taskBag.cancel(key: "alipayPoll")
                alipayWebController.cancel()
                alipayStatusText = theme.localized("hig.auth.alipayConfirmed")
                if coordinator.authState == .unauthenticated {
                    _ = try? await coordinator.syncAuthoritativeSessionState()
                }
                guard serverSwitchGeneration == capturedSwitchGen else { return nil }
                completeAuthentication(expectedGeneration: envelope.generation)
            } else if poll.isExpired {
                taskBag.cancel(key: "alipayPoll")
                alipayStatusText = theme.localized("hig.auth.alipayExpired")
            } else {
                alipayStatusText = theme.localized("hig.auth.alipayWaiting")
            }
            return poll
        } catch {
            if !Task.isCancelled && serverSwitchGeneration == capturedSwitchGen {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    // MARK: - F04: Passkeys (WebAuthn / AuthenticationServices) & Cross-Device QR Pairing

    public func signInWithPasskey(theme: FabushiTheme) async {
        clearErrors()
        guard await applyServerURLIfNeeded(theme: theme) else { return }
        let capturedSwitchGen = serverSwitchGeneration

        let submissionToken = beginSubmission()
        defer { endSubmission(submissionToken) }

        do {
            let trimmedUsername = usernameText.trimmingCharacters(in: .whitespacesAndNewlines)
            let challenge: FabushiPasskeyChallengeDTO = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.auth.method("passkeyChallenge"),
                params: FabushiPasskeyChallengeRequest(
                    username: trimmedUsername.isEmpty ? nil : trimmedUsername
                )
            )
            guard serverSwitchGeneration == capturedSwitchGen else { return }

            let assertion = try await passkeyController.performAssertion(
                rpId: challenge.rpId,
                challenge: challenge.challenge
            )
            guard serverSwitchGeneration == capturedSwitchGen else { return }

            let envelope: FabushiRPCEnvelopeResult<FabushiAuthSessionResponse> = try await coordinator.dispatchAuthTransition(
                method: FabushiRPCNamespace.auth.method("passkeyVerify"),
                params: FabushiPasskeyVerifyRequest(
                    challenge: challenge.challenge,
                    credentialId: assertion.credentialIdB64,
                    clientDataJson: assertion.clientDataJsonB64,
                    authenticatorData: assertion.authenticatorDataB64,
                    signature: assertion.signatureB64,
                    userId: challenge.userId
                ),
                extractIdentity: { (res: FabushiAuthSessionResponse) in res.identityTuple }
            )
            guard serverSwitchGeneration == capturedSwitchGen else { return }
            if activateTwoFactorChallengeIfPresent(envelope.result) {
                return
            }
            completeAuthentication(expectedGeneration: envelope.generation)
        } catch let webAuthnError as FabushiWebAuthnError {
            guard serverSwitchGeneration == capturedSwitchGen else { return }
            switch webAuthnError {
            case .cancelled:
                errorMessage = theme.localized("hig.auth.passkeyCancelled")
            case .notEntitledOrUnavailable(let detail):
                errorMessage = "\(theme.localized("hig.auth.passkeyUnavailable")) (\(detail))"
            default:
                errorMessage = webAuthnError.localizedDescription
            }
        } catch {
            if serverSwitchGeneration == capturedSwitchGen {
                handleAuthError(error, isQrPair: false)
            }
        }
    }

    public func startQrPair(theme: FabushiTheme) async {
        clearErrors()
        cancelQrPair()
        guard await applyServerURLIfNeeded(theme: theme) else { return }
        let capturedSwitchGen = serverSwitchGeneration

        let submissionToken = beginSubmission()
        defer { endSubmission(submissionToken) }

        do {
            let initResp: FabushiQrPairInitResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.auth.method("qrPairInit"),
                params: FabushiEmptyParams()
            )
            guard serverSwitchGeneration == capturedSwitchGen else { return }
            qrPairToken = initResp.pairToken
            qrPairURL = initResp.qrUrl
            qrPairExpiresAtMs = initResp.expiresAtMs
            #if canImport(UIKit)
            qrPairImage = FabushiQRCodeRenderer.renderQRCodeImage(from: initResp.qrUrl)
            #endif
            qrPairStatusText = theme.localized("hig.auth.qrPairWaiting")
            isQrPairActive = true

            startQrPairPollingLoop(pairToken: initResp.pairToken, theme: theme)
        } catch {
            if serverSwitchGeneration == capturedSwitchGen {
                handleAuthError(error, isQrPair: true)
            }
        }
    }

    public func cancelQrPair() {
        taskBag.cancel(key: "qrPairPoll")
        isQrPairActive = false
        qrPairToken = nil
        qrPairURL = nil
        qrPairExpiresAtMs = nil
        qrPairStatusText = nil
        #if canImport(UIKit)
        qrPairImage = nil
        #endif
    }

    @discardableResult
    public func pollQrPairOnce(theme: FabushiTheme) async -> FabushiQrPairPollResponse? {
        guard let token = qrPairToken else { return nil }
        let capturedSwitchGen = serverSwitchGeneration
        if let expiresAtMs = qrPairExpiresAtMs,
           expiresAtMs > 0,
           Int64(Date().timeIntervalSince1970 * 1_000) > expiresAtMs {
            taskBag.cancel(key: "qrPairPoll")
            qrPairStatusText = theme.localized("hig.auth.qrPairExpired")
            return nil
        }

        do {
            let envelope: FabushiRPCEnvelopeResult<FabushiQrPairPollResponse> = try await coordinator.dispatchAuthTransition(
                method: FabushiRPCNamespace.auth.method("qrPairPoll"),
                params: FabushiQrPairPollRequest(pairToken: token),
                extractIdentity: { (res: FabushiQrPairPollResponse) in res.resolvedIdentity() }
            )
            guard serverSwitchGeneration == capturedSwitchGen, qrPairToken == token else {
                return nil
            }
            let poll = envelope.result
            if poll.resolvedIdentity() != nil || (poll.token != nil && !(poll.token?.isEmpty ?? true)) {
                taskBag.cancel(key: "qrPairPoll")
                qrPairStatusText = theme.localized("hig.auth.qrPairConfirmed")
                if coordinator.authState == .unauthenticated {
                    _ = try? await coordinator.syncAuthoritativeSessionState()
                }
                guard serverSwitchGeneration == capturedSwitchGen else { return nil }
                completeAuthentication(expectedGeneration: envelope.generation)
            } else if poll.requiresTwoFactor {
                taskBag.cancel(key: "qrPairPoll")
                activeTwoFactorChallenge = FabushiTwoFactorChallenge(
                    challengeToken: token,
                    hint: nil,
                    isQrPair: true
                )
            } else if poll.isExpired {
                taskBag.cancel(key: "qrPairPoll")
                qrPairStatusText = theme.localized("hig.auth.qrPairExpired")
            } else {
                qrPairStatusText = theme.localized("hig.auth.qrPairWaiting")
            }
            return poll
        } catch {
            if serverSwitchGeneration == capturedSwitchGen {
                handleAuthError(error, isQrPair: true)
            }
            return nil
        }
    }

    // MARK: - F05: Cloud 2FA Verification Gate

    public func submitTwoFactorVerification(theme: FabushiTheme) async {
        guard let challenge = activeTwoFactorChallenge else { return }
        let capturedSwitchGen = serverSwitchGeneration
        clearErrors()

        guard !twoFactorPasswordText.isEmpty else {
            errorMessage = theme.localized("hig.auth.twoFactorMissingPassword")
            return
        }

        let submissionToken = beginSubmission()
        defer { endSubmission(submissionToken) }

        do {
            let expectedGeneration: UInt64
            if challenge.isQrPair {
                let envelope: FabushiRPCEnvelopeResult<FabushiQrPairPollResponse> = try await coordinator.dispatchAuthTransition(
                    method: FabushiRPCNamespace.auth.method("qrPairVerify"),
                    params: FabushiQrPairVerifyRequest(
                        pairToken: challenge.challengeToken,
                        cloudPassword: twoFactorPasswordText
                    ),
                    extractIdentity: { (res: FabushiQrPairPollResponse) in res.resolvedIdentity() }
                )
                expectedGeneration = envelope.generation
                if envelope.result.resolvedIdentity() == nil,
                   coordinator.authState == .unauthenticated {
                    _ = try? await coordinator.syncAuthoritativeSessionState()
                }
            } else {
                let envelope: FabushiRPCEnvelopeResult<FabushiAuthSessionResponse> = try await coordinator.dispatchAuthTransition(
                    method: FabushiRPCNamespace.auth.method("verifyTwoFactor"),
                    params: FabushiTwoFactorVerifyRequest(
                        challengeToken: challenge.challengeToken,
                        cloudPassword: twoFactorPasswordText,
                        deviceName: "Fabushi iOS"
                    ),
                    extractIdentity: { (res: FabushiAuthSessionResponse) in res.identityTuple }
                )
                expectedGeneration = envelope.generation
            }
            guard serverSwitchGeneration == capturedSwitchGen else { return }
            activeTwoFactorChallenge = nil
            twoFactorPasswordText = ""
            completeAuthentication(expectedGeneration: expectedGeneration)
        } catch {
            if serverSwitchGeneration == capturedSwitchGen {
                errorMessage = error.localizedDescription
            }
        }
    }

    public func cancelTwoFactorChallenge() {
        activeTwoFactorChallenge = nil
        twoFactorPasswordText = ""
        errorMessage = nil
    }

    private func activateTwoFactorChallengeIfPresent(_ response: FabushiAuthSessionResponse) -> Bool {
        guard let challenge = response.twoFactorChallenge else { return false }
        router.endAuthOnboardingHold(isAddAccount: mode == .addAccount)
        activeTwoFactorChallenge = challenge
        errorMessage = nil
        return true
    }

    // MARK: - Private Split-Key V2 Vault Bootstrap & Polling Helpers

    private func fetchKdfParamsOrFallback(username: String) async throws -> FabushiKdfParamsResponse? {
        do {
            return try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.auth.method("kdfParams"),
                params: FabushiKdfParamsRequest(usernameOrEmail: username)
            )
        } catch let hostError as FabushiHostError {
            switch hostError {
            case .notFound, .unknownCommand:
                return nil
            case .rpcError(_, let message, _) where message.contains("404") || message.contains("405"):
                return nil
            default:
                throw hostError
            }
        }
    }

    // MARK: - D4 One-Time Emergency Kit Backup Actions

    @discardableResult
    public func copyGeneratedEmergencyKitToSecurePasteboard() -> Bool {
        guard let kit = generatedEmergencyKit, !kit.isEmpty else { return false }
        guard verifiedEmergencyKitOwnerAccountId() != nil else {
            clearGeneratedEmergencyKit()
            return false
        }
        FabushiSecureClipboard.copySensitive(
            kit,
            expirationSeconds: FabushiSecureClipboard.defaultExpirationSeconds
        )
        didCopyEmergencyKit = true
        return true
    }

    /// Fail-closed: requires an active authenticated session matching the Emergency Kit's owning
    /// account & generation plus `hasAcknowledgedEmergencyKitSaved == true`, then wipes
    /// `generatedEmergencyKit` and ownership metadata from memory, releases the auth onboarding hold,
    /// and completes authentication. If the session logged out or switched accounts before ack,
    /// wipes the kit and ends the hold WITHOUT completing authentication.
    @discardableResult
    public func acknowledgeEmergencyKitAndContinue() -> Bool {
        guard isAwaitingEmergencyKitBackup else {
            return false
        }
        let expectedGeneration = generatedEmergencyKitGeneration
        guard verifiedEmergencyKitOwnerAccountId() != nil else {
            clearGeneratedEmergencyKit()
            router.endAuthOnboardingHold(isAddAccount: mode == .addAccount)
            return false
        }
        guard hasAcknowledgedEmergencyKitSaved else {
            return false
        }
        clearGeneratedEmergencyKit()
        router.endAuthOnboardingHold(isAddAccount: mode == .addAccount)
        completeAuthentication(expectedGeneration: expectedGeneration)
        return true
    }

    private func isSessionInvalidationError(_ error: Error) -> Bool {
        if let coordinatorError = error as? FabushiCoordinatorError {
            switch coordinatorError {
            case .staleGeneration, .notStarted:
                return true
            }
        }
        if let hostError = error as? FabushiHostError {
            switch hostError.code {
            case "stale_generation", "unauthorized", "host_closed", "not_initialized":
                return true
            default:
                return false
            }
        }
        return false
    }

    private func isPostLoginSessionValid(
        expectedGeneration: UInt64?,
        expectedMutationEpoch: UInt64?
    ) -> Bool {
        guard coordinator.authState != .unauthenticated else {
            return false
        }
        if let expectedGeneration, coordinator.accountScopeGeneration != expectedGeneration {
            return false
        }
        if let expectedMutationEpoch, coordinator.sessionMutationEpoch != expectedMutationEpoch {
            return false
        }
        return true
    }

    @discardableResult
    private func bootstrapVaultAfterSplitKeyLogin(
        userId: UInt64,
        password: String,
        vaultKekB64: String,
        saltB64: String,
        kdfParams: FabushiArgon2KdfParamsDTO,
        expectedGeneration: UInt64? = nil,
        expectedMutationEpoch: UInt64? = nil
    ) async -> Bool {
        let accountId = String(userId)
        lastCompletedVaultBootstrap = false
        do {
            let envelopeResp: FabushiVaultEnvelopeResponseDTO = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.vault.method("envelopeGet"),
                params: FabushiEmptyParams()
            )
            guard isPostLoginSessionValid(
                expectedGeneration: expectedGeneration,
                expectedMutationEpoch: expectedMutationEpoch
            ) else {
                return false
            }
            if let flatEnv = envelopeResp.envelope {
                let nested = FabushiVaultEnvelopeConverter.toNested(flatEnv)
                let alg = flatEnv.kdfAlg.trimmingCharacters(in: .whitespacesAndNewlines)
                if alg == "argon2id" {
                    let unlocked: FabushiVaultUnlockStatusResponse = try await coordinator.dispatchFenced(
                        method: FabushiRPCNamespace.vault.method("unlockWithPassphrase"),
                        params: FabushiVaultUnlockPassphraseRequest(
                            userId: userId,
                            passphrase: password,
                            envelope: nested
                        )
                    )
                    guard isPostLoginSessionValid(
                        expectedGeneration: expectedGeneration,
                        expectedMutationEpoch: expectedMutationEpoch
                    ) else {
                        return false
                    }
                    if unlocked.unlocked {
                        if let rootKeyB64 = unlocked.rootKeyB64, !rootKeyB64.isEmpty {
                            try? securityKeychain.saveVaultRootKeyBase64(rootKeyB64, accountId: accountId)
                        }
                        coordinator.vaultStore.setUnlocked(true)
                        lastCompletedVaultBootstrap = true
                    }
                } else if alg == "split_key_v2" {
                    let paramsMatch = flatEnv.kdfSaltB64 == saltB64
                        && flatEnv.kdfMCostKib == kdfParams.mCostKib
                        && flatEnv.kdfTCost == kdfParams.tCost
                        && flatEnv.kdfPCost == kdfParams.pCost
                    let unlocked: FabushiVaultUnlockWithSplitKeyResponse = try await coordinator.dispatchFenced(
                        method: FabushiRPCNamespace.vault.method("unlockWithSplitKey"),
                        params: FabushiVaultUnlockWithSplitKeyRequest(
                            userId: userId,
                            envelope: nested,
                            vaultKekB64: paramsMatch ? vaultKekB64 : nil,
                            password: paramsMatch ? nil : password
                        )
                    )
                    guard isPostLoginSessionValid(
                        expectedGeneration: expectedGeneration,
                        expectedMutationEpoch: expectedMutationEpoch
                    ) else {
                        return false
                    }
                    if unlocked.unlocked {
                        try? securityKeychain.saveVaultRootKeyBase64(unlocked.rootKeyB64, accountId: accountId)
                        coordinator.vaultStore.setUnlocked(true)
                        lastCompletedVaultBootstrap = true
                    }
                } else {
                    // Preserve `device_keychain_v2` or unrecognized cloud envelopes untouched;
                    // vault stays locked so user can unlock via Emergency Kit or Device Sync.
                    lastCompletedVaultBootstrap = false
                }
                return isPostLoginSessionValid(
                    expectedGeneration: expectedGeneration,
                    expectedMutationEpoch: expectedMutationEpoch
                )
            } else {
                return await initializeAndUploadSplitKeyVault(
                    userId: userId,
                    password: password,
                    saltB64: saltB64,
                    kdfParams: kdfParams,
                    presentInShellBanner: true,
                    expectedGeneration: expectedGeneration,
                    expectedMutationEpoch: expectedMutationEpoch
                )
            }
        } catch {
            lastCompletedVaultBootstrap = false
            if isSessionInvalidationError(error)
                || !isPostLoginSessionValid(
                    expectedGeneration: expectedGeneration,
                    expectedMutationEpoch: expectedMutationEpoch
                )
            {
                return false
            }
            // Non-fatal: login succeeded even if server vault envelope endpoint is unavailable.
            return true
        }
    }

    @discardableResult
    private func initializeAndUploadSplitKeyVault(
        userId: UInt64,
        password: String,
        saltB64: String,
        kdfParams: FabushiArgon2KdfParamsDTO,
        presentInShellBanner: Bool,
        expectedGeneration: UInt64? = nil,
        expectedMutationEpoch: UInt64? = nil
    ) async -> Bool {
        let accountId = String(userId)
        do {
            let initResp: FabushiVaultInitSplitKeyResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.vault.method("initSplitKey"),
                params: FabushiVaultInitSplitKeyRequest(
                    userId: userId,
                    password: password,
                    saltB64: saltB64,
                    kdfParams: kdfParams,
                    fastKdf: useFastKdfForTests ? true : nil
                )
            )
            guard isPostLoginSessionValid(
                expectedGeneration: expectedGeneration,
                expectedMutationEpoch: expectedMutationEpoch
            ) else {
                return false
            }
            let flatEnvelope = FabushiVaultEnvelopeConverter.toFlat(initResp.envelope)
            do {
                let _: FabushiJSONValue = try await coordinator.dispatchFenced(
                    method: FabushiRPCNamespace.vault.method("envelopePut"),
                    params: flatEnvelope
                )
            } catch {
                // CRITICAL rollback (FIX-2): vault.initSplitKey installed BOTH vault_unlocked_key
                // and vault_envelope in Rust RAM before upload; lock with clear_envelope: true so
                // failed cloud upload leaves neither unlocked key nor orphan envelope in RAM.
                let sessionInvalidated = isSessionInvalidationError(error)
                    || !isPostLoginSessionValid(
                        expectedGeneration: expectedGeneration,
                        expectedMutationEpoch: expectedMutationEpoch
                    )
                if !sessionInvalidated {
                    let _: FabushiJSONValue? = try? await coordinator.dispatchFenced(
                        method: FabushiRPCNamespace.vault.method("lock"),
                        params: FabushiVaultLockRequest(clearEnvelope: true)
                    )
                    if isPostLoginSessionValid(
                        expectedGeneration: expectedGeneration,
                        expectedMutationEpoch: expectedMutationEpoch
                    ) {
                        coordinator.vaultStore.setUnlocked(false)
                    }
                }
                lastCompletedVaultBootstrap = false
                return !sessionInvalidated
                    && isPostLoginSessionValid(
                        expectedGeneration: expectedGeneration,
                        expectedMutationEpoch: expectedMutationEpoch
                    )
            }

            guard isPostLoginSessionValid(
                expectedGeneration: expectedGeneration,
                expectedMutationEpoch: expectedMutationEpoch
            ) else {
                return false
            }

            try? securityKeychain.saveVaultRootKeyBase64(initResp.rootKeyB64, accountId: accountId)
            coordinator.vaultStore.setUnlocked(initResp.unlocked)
            lastCompletedVaultBootstrap = true
            if presentInShellBanner {
                if coordinator.authState != .unauthenticated, coordinator.activeAccountId == accountId {
                    router.presentPendingEmergencyKit(initResp.emergencyKit, forAccountId: accountId)
                }
            } else if coordinator.authState != .unauthenticated,
                      coordinator.activeAccountId == accountId,
                      !initResp.emergencyKit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                generatedEmergencyKit = initResp.emergencyKit
                generatedEmergencyKitAccountId = accountId
                generatedEmergencyKitGeneration = expectedGeneration ?? coordinator.accountScopeGeneration
            }
            return true
        } catch {
            lastCompletedVaultBootstrap = false
            if isSessionInvalidationError(error)
                || !isPostLoginSessionValid(
                    expectedGeneration: expectedGeneration,
                    expectedMutationEpoch: expectedMutationEpoch
                )
            {
                return false
            }
            return true
        }
    }

    @discardableResult
    private func silentlyUpgradeLegacyV1ToSplitKeyV2(
        userId: UInt64,
        oldPassword: String,
        expectedGeneration: UInt64? = nil,
        expectedMutationEpoch: UInt64? = nil
    ) async -> Bool {
        do {
            let derived: FabushiDeriveSplitKeyResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.vault.method("deriveSplitKey"),
                params: FabushiDeriveSplitKeyRequest(
                    password: oldPassword,
                    saltB64: nil,
                    kdfParams: nil,
                    fastKdf: useFastKdfForTests ? true : nil
                )
            )
            guard isPostLoginSessionValid(
                expectedGeneration: expectedGeneration,
                expectedMutationEpoch: expectedMutationEpoch
            ) else {
                return false
            }
            let _: FabushiAuthCustodyUpdateResponse = try await coordinator.dispatchFenced(
                method: FabushiRPCNamespace.auth.method("upgradeSplitKey"),
                params: FabushiUpgradeSplitKeyRequest(
                    oldPassword: oldPassword,
                    authSaltB64: derived.authSaltB64,
                    authVerifierB64: derived.authVerifierB64,
                    kdfParams: derived.kdfParams
                )
            )
            guard isPostLoginSessionValid(
                expectedGeneration: expectedGeneration,
                expectedMutationEpoch: expectedMutationEpoch
            ) else {
                return false
            }
            // FIX-1: Delegate to bootstrapVaultAfterSplitKeyLogin so vault.envelopeGet runs FIRST,
            // preserving/unlocking existing argon2id/split_key_v2 envelopes, leaving device_keychain_v2
            // intact, and only initializing/uploading when server envelope is confirmed nil.
            return await bootstrapVaultAfterSplitKeyLogin(
                userId: userId,
                password: oldPassword,
                vaultKekB64: derived.vaultKekB64,
                saltB64: derived.authSaltB64,
                kdfParams: derived.kdfParams,
                expectedGeneration: expectedGeneration,
                expectedMutationEpoch: expectedMutationEpoch
            )
        } catch {
            if isSessionInvalidationError(error)
                || !isPostLoginSessionValid(
                    expectedGeneration: expectedGeneration,
                    expectedMutationEpoch: expectedMutationEpoch
                )
            {
                return false
            }
            // Silent upgrade is intentionally non-fatal for legacy servers.
            return true
        }
    }

    private func finishAuthenticationOrRequireEmergencyKitBackup(expectedGeneration: UInt64? = nil) {
        passwordText = ""
        otpCodeText = ""
        twoFactorPasswordText = ""
        if coordinator.authState == .unauthenticated
            || (expectedGeneration != nil && coordinator.accountScopeGeneration != expectedGeneration)
        {
            clearGeneratedEmergencyKit()
            router.endAuthOnboardingHold(isAddAccount: mode == .addAccount)
            return
        }
        if hasViewDisappeared {
            if let kit = generatedEmergencyKit, !kit.isEmpty {
                if let ownerId = verifiedEmergencyKitOwnerAccountId() {
                    router.presentPendingEmergencyKit(kit, forAccountId: ownerId)
                }
                clearGeneratedEmergencyKit()
            }
            router.endAuthOnboardingHold(isAddAccount: mode == .addAccount)
            completeAuthentication(expectedGeneration: expectedGeneration)
            return
        }
        if isAwaitingEmergencyKitBackup {
            guard verifiedEmergencyKitOwnerAccountId() != nil else {
                clearGeneratedEmergencyKit()
                router.endAuthOnboardingHold(isAddAccount: mode == .addAccount)
                return
            }
            cancelActiveTasks()
            hasAcknowledgedEmergencyKitSaved = false
            didCopyEmergencyKit = false
            router.beginAuthOnboardingHold(isAddAccount: mode == .addAccount)
        } else {
            router.endAuthOnboardingHold(isAddAccount: mode == .addAccount)
            completeAuthentication(expectedGeneration: expectedGeneration)
        }
    }

    private func completeAuthentication(expectedGeneration: UInt64? = nil) {
        if coordinator.authState == .unauthenticated
            || (expectedGeneration != nil && coordinator.accountScopeGeneration != expectedGeneration)
        {
            router.endAuthOnboardingHold(isAddAccount: mode == .addAccount)
            return
        }
        cancelActiveTasks()
        passwordText = ""
        otpCodeText = ""
        twoFactorPasswordText = ""
        router.endAuthOnboardingHold(isAddAccount: mode == .addAccount)
        if mode == .primaryGate {
            _ = router.engagePasscodeLockIfEnabledForGeneration(coordinator.accountScopeGeneration)
        }
        router.handleAccountScopeChange(
            generation: coordinator.accountScopeGeneration,
            coordinator: coordinator
        )
        if !router.isPasscodeLocked {
            router.replayPendingDeepLinkIfReady(coordinator: coordinator)
        }
        onAuthenticatedCallback?()
    }

    private func handleAuthError(_ error: Error, isQrPair: Bool) {
        if let challenge = FabushiTwoFactorChallengeParser.extract(from: error) {
            activeTwoFactorChallenge = FabushiTwoFactorChallenge(
                challengeToken: challenge.challengeToken,
                hint: challenge.hint,
                isQrPair: isQrPair
            )
            errorMessage = nil
            return
        }
        errorMessage = error.localizedDescription
    }

    private func startOtpCountdown(seconds: Int) {
        otpResendRemainingSeconds = max(0, seconds)
        guard otpResendRemainingSeconds > 0 else { return }
        let task = Task<Void, Never> { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.otpResendRemainingSeconds > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                if self.otpResendRemainingSeconds > 0 {
                    self.otpResendRemainingSeconds -= 1
                }
            }
        }
        taskBag.replace(key: "otpCountdown", with: task)
    }

    private func startAlipayPollingLoop(attemptId: String, theme: FabushiTheme) {
        let interval = pollIntervalNanoseconds
        let task = Task<Void, Never> { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.isAlipayActive, self.alipayAttemptId == attemptId {
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled, self.isAlipayActive, self.alipayAttemptId == attemptId else { return }
                let poll = await self.pollAlipayOnce(theme: theme)
                if let poll, poll.isCompleted || poll.isExpired {
                    return
                }
            }
        }
        taskBag.replace(key: "alipayPoll", with: task)
    }

    private func startQrPairPollingLoop(pairToken: String, theme: FabushiTheme) {
        let interval = pollIntervalNanoseconds
        let task = Task<Void, Never> { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.isQrPairActive, self.qrPairToken == pairToken {
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled, self.isQrPairActive, self.qrPairToken == pairToken else { return }
                let poll = await self.pollQrPairOnce(theme: theme)
                if let poll, poll.resolvedIdentity() != nil || poll.requiresTwoFactor || poll.isExpired {
                    return
                }
            }
        }
        taskBag.replace(key: "qrPairPoll", with: task)
    }
}
