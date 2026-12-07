import SwiftUI
import WebKit

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - SwiftUI WebView Host Container

/// Complete SwiftUI host container for installed `.fapp` Mini-Apps:
/// - Offline `fabushi-app://<app_id>/` rendering via `FabushiAppSchemeHandler`
/// - Bidirectional `fabushi.host.v1` RPC bridge (`webkit.messageHandlers.fabushiHost`)
/// - Human-AI Takeover banner with instant one-tap takeover
/// - Circuit Breaker quarantine recovery banner with one-tap A/B rollback / recovery
/// - Navigation failure banner with explicit Reload (`reloadIgnoringLocalCacheData`) CTA
/// - Native Permission Diff Gate modal sheet on privilege-escalating upgrades
@MainActor
public struct FabushiWebViewHost: View {
    public let appId: String
    public let entryPath: String
    @ObservedObject public var controller: FabushiAppHostController
    public var onClose: (@MainActor () -> Void)?

    @State private var activeWebView: WKWebView?
    @State private var navigationErrorMessage: String?

    public init(
        appId: String,
        entryPath: String = "ui/web/index.html",
        controller: FabushiAppHostController,
        onClose: (@MainActor () -> Void)? = nil
    ) {
        self.appId = appId
        self.entryPath = entryPath
        self.controller = controller
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let agentName = controller.activeTakeoverAgent {
                FabushiTakeoverBanner(agentName: agentName) {
                    controller.releaseTakeoverToHuman()
                    pushHostEvent(
                        event: "host.takeoverChanged",
                        payload: ["active": false, "owner": "human"]
                    )
                }
            }

            if let navErr = navigationErrorMessage {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(navErr)
                        .font(.footnote)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer()
                    Button("Reload") {
                        reloadIgnoringCache()
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.14))
                .accessibilityIdentifier("fabushi.v271.fapp.navigationErrorBanner")
            }

            if controller.quarantinedAppIds.contains(appId) {
                let canRollback = controller.installedApps
                    .first(where: { $0.appId == appId })?
                    .previousSlot != nil
                FabushiQuarantineBanner(
                    appId: appId,
                    canRollback: canRollback,
                    onRollback: {
                        Task { @MainActor in
                            await controller.rollbackAsync(appId: appId)
                        }
                    },
                    onClearQuarantine: {
                        Task { @MainActor in
                            await controller.clearQuarantineAsync(appId: appId)
                        }
                    }
                )
            } else {
                FabushiWKWebViewRepresentable(
                    appId: appId,
                    entryPath: entryPath,
                    controller: controller,
                    onWebViewReady: { wv in
                        self.activeWebView = wv
                    },
                    onNavigationError: { msg in
                        self.navigationErrorMessage = msg
                    },
                    onClose: onClose
                )
            }

            if let toast = controller.lastToastMessage {
                Text(toast)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.82), in: Capsule())
                    .padding(.bottom, 10)
            }
        }
        .sheet(item: $controller.pendingPermissionDiff) { diff in
            FabushiPermissionDiffSheet(
                report: diff,
                onApprove: { controller.approvePendingUpgrade() },
                onCancel: { controller.cancelPendingUpgrade() }
            )
        }
    }

    public func reloadIgnoringCache() {
        navigationErrorMessage = nil
        guard let webView = activeWebView else { return }
        let cleanEntry = entryPath.hasPrefix("/") ? String(entryPath.dropFirst()) : entryPath
        if let launchUrl = URL(string: "\(FabushiAppSchemeHandler.scheme)://\(appId)/\(cleanEntry)") {
            let req = URLRequest(
                url: launchUrl,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 60
            )
            webView.load(req)
        } else {
            webView.reloadFromOrigin()
        }
    }

    public func pushHostEvent(event: String, payload: [String: Any]) {
        guard let webView = activeWebView else { return }
        let envelope: [String: Any] = [
            "protocol": "fabushi.host.v1",
            "event": event,
            "payload": payload,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: envelope),
              let json = String(data: data, encoding: .utf8)
        else { return }
        webView.callAsyncJavaScript(
            "if (window.__fabushiHostReceive) { window.__fabushiHostReceive(payload); }",
            arguments: ["payload": json],
            in: nil,
            in: .page,
            completionHandler: nil
        )
    }
}

// MARK: - Human-AI Takeover Banner & Quarantine Recovery Banner

@MainActor
public struct FabushiTakeoverBanner: View {
    public let agentName: String
    public let onTakeOver: @MainActor () -> Void

    public init(agentName: String, onTakeOver: @escaping @MainActor () -> Void) {
        self.agentName = agentName
        self.onTakeOver = onTakeOver
    }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .foregroundStyle(.yellow)
            Text("AI Agent (\(agentName)) is operating this Mini-App")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer()
            Button("Take Over", action: onTakeOver)
                .font(.footnote.weight(.bold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.white, in: Capsule())
                .foregroundStyle(Color.indigo)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.indigo)
    }
}

@MainActor
public struct FabushiQuarantineBanner: View {
    public let appId: String
    public let canRollback: Bool
    public let onRollback: @MainActor () -> Void
    public let onClearQuarantine: (@MainActor () -> Void)?

    public init(
        appId: String,
        canRollback: Bool = true,
        onRollback: @escaping @MainActor () -> Void,
        onClearQuarantine: (@MainActor () -> Void)? = nil
    ) {
        self.appId = appId
        self.canRollback = canRollback
        self.onRollback = onRollback
        self.onClearQuarantine = onClearQuarantine
    }

    public var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "shield.lefthalf.filled.trianglebadge.exclamationmark")
                .font(.largeTitle)
                .foregroundStyle(.orange)
            Text("Mini-App Quarantined (Circuit Breaker)")
                .font(.headline)
            Text("\(appId) exceeded its crash budget and was safely isolated. You can roll back atomically to the last known-good slot.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            HStack(spacing: 12) {
                if canRollback {
                    Button("Rollback to Previous Version", action: onRollback)
                        .buttonStyle(.borderedProminent)
                }
                if let onClearQuarantine {
                    Button("Reset & Re-enable", action: onClearQuarantine)
                        .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
        .accessibilityIdentifier("fabushi.v271.fapp.quarantineBanner")
    }
}

// MARK: - Permission Diff Gate Sheet

@MainActor
public struct FabushiPermissionDiffSheet: View {
    public let report: FabushiPermissionDiffReport
    public let onApprove: @MainActor () -> Void
    public let onCancel: @MainActor () -> Void

    public init(
        report: FabushiPermissionDiffReport,
        onApprove: @escaping @MainActor () -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        self.report = report
        self.onApprove = onApprove
        self.onCancel = onCancel
    }

    public var body: some View {
        NavigationStack {
            List {
                Section("Upgrade Summary") {
                    LabeledContent("App ID", value: report.appId)
                    LabeledContent("Version", value: "\(report.fromVersion) → \(report.toVersion)")
                    if let tier = report.trustTierChanged {
                        HStack {
                            Image(systemName: tier.downgraded ? "exclamationmark.triangle.fill" : "checkmark.shield")
                                .foregroundStyle(tier.downgraded ? .red : .green)
                            Text("Trust Tier: \(tier.from) → \(tier.to)")
                                .foregroundStyle(tier.downgraded ? .red : .primary)
                        }
                    }
                }

                if !report.addedRequired.isEmpty {
                    Section("New Required Permissions") {
                        ForEach(report.addedRequired, id: \.self) { cap in
                            Label(cap, systemImage: "lock.shield")
                                .foregroundStyle(.orange)
                        }
                    }
                }

                if !report.addedOptional.isEmpty {
                    Section("New Optional Permissions") {
                        ForEach(report.addedOptional, id: \.self) { cap in
                            Label(cap, systemImage: "key")
                        }
                    }
                }

                if !report.addedHosts.isEmpty {
                    Section("New Network Hosts") {
                        ForEach(report.addedHosts, id: \.self) { host in
                            Label(host, systemImage: "network")
                                .foregroundStyle(.blue)
                        }
                    }
                }
            }
            .navigationTitle("Review Permission Changes")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Approve & Upgrade", action: onApprove)
                        .fontWeight(.semibold)
                }
            }
        }
        .accessibilityIdentifier("fabushi.v271.fapp.permissionDiffSheet")
    }
}

// MARK: - Platform WebView Representable + WKScriptMessageHandler Bridge

#if os(iOS)
private typealias PlatformViewRepresentable = UIViewRepresentable
#else
private typealias PlatformViewRepresentable = NSViewRepresentable
#endif

private enum FappNativeUiSideEffect: Sendable {
    case toast(String)
    case close
    case haptics(String)
}

@MainActor
private struct FabushiWKWebViewRepresentable: PlatformViewRepresentable {
    let appId: String
    let entryPath: String
    let controller: FabushiAppHostController
    let onWebViewReady: @MainActor (WKWebView) -> Void
    let onNavigationError: @MainActor (String?) -> Void
    let onClose: (@MainActor () -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(
            appId: appId,
            controller: controller,
            onNavigationError: onNavigationError,
            onClose: onClose
        )
    }

    #if os(iOS)
    func makeUIView(context: Context) -> WKWebView {
        buildWebView(coordinator: context.coordinator)
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
    #else
    func makeNSView(context: Context) -> WKWebView {
        buildWebView(coordinator: context.coordinator)
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
    #endif

    private func buildWebView(coordinator: Coordinator) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let schemeHandler = FabushiAppSchemeHandler(expectedAppId: appId, core: controller.core)
        config.setURLSchemeHandler(schemeHandler, forURLScheme: FabushiAppSchemeHandler.scheme)

        let userContent = WKUserContentController()
        let weakProxy = FabushiWeakScriptMessageHandlerProxy(target: coordinator)
        userContent.add(weakProxy, name: Coordinator.messageHandlerName)

        let bootstrapScript = WKUserScript(
            source: Self.bridgeBootstrapSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        userContent.addUserScript(bootstrapScript)
        config.userContentController = userContent

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = coordinator
        coordinator.webView = webView

        let cleanEntry = entryPath.hasPrefix("/") ? String(entryPath.dropFirst()) : entryPath
        if let launchUrl = URL(string: "\(FabushiAppSchemeHandler.scheme)://\(appId)/\(cleanEntry)") {
            webView.load(URLRequest(url: launchUrl))
        }

        Task { @MainActor in
            onWebViewReady(webView)
        }
        return webView
    }

    /// Document-start helper binding `window.__fabushiHostReceive` to emit DOM events
    /// consumable by `@fabushi/app-sdk`'s `FabushiHostClient`.
    private static let bridgeBootstrapSource = """
    (function () {
      if (window.__fabushiBridgeBootstrapped) return;
      window.__fabushiBridgeBootstrapped = true;
      window.__fabushiHostReceive = function (msg) {
        try {
          var parsed = typeof msg === 'string' ? JSON.parse(msg) : msg;
          window.dispatchEvent(new CustomEvent('fabushi:hostMessage', { detail: parsed }));
        } catch (_) {}
      };
    })();
    """

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        static let messageHandlerName = "fabushiHost"

        let appId: String
        let controller: FabushiAppHostController
        let onNavigationError: @MainActor (String?) -> Void
        let onClose: (@MainActor () -> Void)?
        weak var webView: WKWebView?
        private let rpcQueue = DispatchQueue(label: "com.fabushi.apphost.rpc", qos: .userInitiated)

        init(
            appId: String,
            controller: FabushiAppHostController,
            onNavigationError: @escaping @MainActor (String?) -> Void,
            onClose: (@MainActor () -> Void)?
        ) {
            self.appId = appId
            self.controller = controller
            self.onNavigationError = onNavigationError
            self.onClose = onClose
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == Self.messageHandlerName else { return }
            // Strict origin & main-frame enforcement
            guard message.frameInfo.isMainFrame,
                  let originUrl = message.frameInfo.request.url,
                  originUrl.scheme?.lowercased() == FabushiAppSchemeHandler.scheme,
                  originUrl.host?.lowercased() == appId.lowercased()
            else {
                return
            }

            let requestJson: String
            if let str = message.body as? String {
                requestJson = str
            } else if JSONSerialization.isValidJSONObject(message.body),
                      let data = try? JSONSerialization.data(withJSONObject: message.body),
                      let encoded = String(data: data, encoding: .utf8)
            {
                requestJson = encoded
            } else {
                return
            }

            // Extract Sendable side-effect metadata on @MainActor BEFORE crossing to rpcQueue.
            let pendingSideEffect = Self.extractSideEffect(from: requestJson)
            let core = controller.core
            let targetAppId = appId

            rpcQueue.async { [weak self] in
                let responseJson: String
                do {
                    responseJson = try core.dispatchBridgeRpc(appId: targetAppId, requestJson: requestJson)
                } catch {
                    responseJson = Self.makeErrorJson(
                        id: "",
                        code: -32603,
                        kind: "INTERNAL_ERROR",
                        message: error.localizedDescription
                    )
                }

                // Trigger native UI side effects ONLY AFTER Rust Core authorizes & approves (`ok == true`).
                let authorizedOk: Bool = {
                    guard let data = responseJson.data(using: .utf8),
                          let resp = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let ok = resp["ok"] as? Bool
                    else { return false }
                    return ok
                }()

                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if authorizedOk, let effect = pendingSideEffect {
                        self.applyNativeUiSideEffect(effect)
                    }
                    guard let wv = self.webView else { return }
                    wv.callAsyncJavaScript(
                        "if (window.__fabushiHostReceive) { window.__fabushiHostReceive(payload); }",
                        arguments: ["payload": responseJson],
                        in: nil,
                        in: .page,
                        completionHandler: nil
                    )
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else {
                return .cancel
            }
            // Only permit navigation within this app's verified offline fabushi-app:// origin
            if url.scheme?.lowercased() == FabushiAppSchemeHandler.scheme &&
               url.host?.lowercased() == appId.lowercased()
            {
                return .allow
            }
            return .cancel
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            onNavigationError(nil)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onNavigationError(nil)
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: any Error
        ) {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                return
            }
            onNavigationError(error.localizedDescription)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: any Error
        ) {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                return
            }
            onNavigationError(error.localizedDescription)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            controller.recordCrash(appId: appId, reason: "WKWebView WebContent process terminated")
        }

        private func applyNativeUiSideEffect(_ effect: FappNativeUiSideEffect) {
            switch effect {
            case .toast(let msg):
                controller.lastToastMessage = msg
            case .close:
                onClose?()
            case .haptics(let style):
                #if os(iOS)
                switch style {
                case "heavy":
                    UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                case "medium":
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                case "success":
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                case "warning":
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                case "error":
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                case "selection":
                    UISelectionFeedbackGenerator().selectionChanged()
                default:
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                #endif
            }
        }

        private static func extractSideEffect(from requestJson: String) -> FappNativeUiSideEffect? {
            guard let data = requestJson.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let method = parsed["method"] as? String
            else {
                return nil
            }
            let params = parsed["params"] as? [String: Any] ?? [:]
            switch method {
            case "ui.toast":
                if let msg = params["message"] as? String {
                    return .toast(msg)
                }
                return nil
            case "ui.close":
                return .close
            case "ui.haptics":
                return .haptics(params["style"] as? String ?? "light")
            default:
                return nil
            }
        }

        private nonisolated static func makeErrorJson(
            id: String,
            code: Int,
            kind: String,
            message: String
        ) -> String {
            let obj: [String: Any] = [
                "protocol": "fabushi.host.v1",
                "id": id,
                "ok": false,
                "error": [
                    "code": code,
                    "kind": kind,
                    "message": message,
                ],
            ]
            if let data = try? JSONSerialization.data(withJSONObject: obj),
               let str = String(data: data, encoding: .utf8)
            {
                return str
            }
            return #"{"protocol":"fabushi.host.v1","id":"","ok":false,"error":{"code":-32603,"kind":"INTERNAL_ERROR","message":"serialization failed"}}"#
        }
    }
}
