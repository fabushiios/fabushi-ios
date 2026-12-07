import CryptoKit
import Foundation
import WebKit

/// Retains live `FabushiFocusGatedWKWebView` instances keyed per `(accountScopeGeneration, appKey)`
/// so minimizing a Mini App to floating PiP and restoring from `floatingPiPPill` preserves live
/// DOM, WebMCP, and WASM state **in-place without reloading**, while strictly calling
/// `teardownSession()` and revoking `ActiveMiniAppWebMcpSessionRegistry.shared` on explicit close,
/// logout, or account switch (`D10-12` + `D12-01`), and enforcing all 7 upstream v2.6.1 WKWebView fixes:
/// 1. Deferred signed `#tgWebAppData=...` load coordination.
/// 2. Same-document `#fragment` reload via `window.location.replace(...) + reload()`.
/// 3. Dropping `direction === 'host_to_app'` (and `gpui_webmcp_*`) echo messages.
/// 4. Implementing `Telegram.WebView.receiveEvent(eventType, eventData)` + iframe forwarding.
/// 5. Preserving early `window.__GPUI_WEBMCP__` and `navigator.modelContext` across shim injection.
/// 6. Surfacing `didFailNavigation` / `didFailProvisionalNavigation` with explicit `reloadIgnoringLocalCacheData`
///    and immediately failing queued WebMCP continuations.
/// 7. Allowing `'wasm-unsafe-eval'` in hardened Mini App CSP policies.
@MainActor
public final class FabushiMiniAppSessionPool {
    public struct PoolKey: Hashable, Sendable {
        public let generation: UInt64
        public let appKey: String

        public init(generation: UInt64, appKey: String) {
            self.generation = generation
            self.appKey = appKey
        }
    }

    /// Detects same-document `#fragment` transitions (e.g. refreshed `#tgWebAppData=...`) where
    /// `WKWebView.load(URLRequest)` would otherwise be a silent WebKit no-op.
    public nonisolated static func isSameDocumentFragmentChange(from current: String, to next: String) -> Bool {
        let cur = current.trimmingCharacters(in: .whitespacesAndNewlines)
        let nxt = next.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cur.isEmpty, !nxt.isEmpty, cur != nxt else { return false }
        let curBase = cur.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? cur
        let nxtBase = nxt.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? nxt
        return curBase == nxtBase && (cur.contains("#") || nxt.contains("#"))
    }

    public nonisolated static func isSameDocumentFragmentChange(from currentURL: URL?, to nextURL: URL) -> Bool {
        guard let currentURL else { return false }
        return isSameDocumentFragmentChange(from: currentURL.absoluteString, to: nextURL.absoluteString)
    }

    /// Canonical v2.6.1 document-start JS shim enforcing:
    /// - Echo drop (`direction === 'host_to_app'` and `gpui_webmcp_*` messages never echo back to host).
    /// - `window.Telegram.WebView.receiveEvent(eventType, eventData)` host→app delivery + `#tg-app-frame` forwarding.
    /// - Non-clobbering preservation of early `window.__GPUI_WEBMCP__` & `navigator.modelContext`.
    public nonisolated static let v261BridgeShimJavaScript: String = """
    (function () {
      if (window.__fabushiV261ShimInstalled) return;
      window.__fabushiV261ShimInstalled = true;

      function postBridgeToHost(eventType, eventData) {
        if (!eventType) return;
        var payload = eventData === undefined ? {} : eventData;
        var payloadJson = typeof payload === 'string' ? payload : JSON.stringify(payload);
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.fabushiWebMcp) {
            window.webkit.messageHandlers.fabushiWebMcp.postMessage({
              eventType: String(eventType),
              eventData: payloadJson,
              direction: 'app_to_host'
            });
          }
        } catch (_) {}
      }

      window.Telegram = window.Telegram || {};
      window.Telegram.WebView = window.Telegram.WebView || {};
      var prevReceiveEvent = typeof window.Telegram.WebView.receiveEvent === 'function'
        ? window.Telegram.WebView.receiveEvent
        : null;
      var eventListeners = {};

      function emitLocalEvent(eventType, eventData) {
        var list = eventListeners[eventType];
        if (Array.isArray(list)) {
          for (var i = 0; i < list.length; i++) {
            try { list[i](eventData); } catch (_) {}
          }
        }
        try {
          window.dispatchEvent(new CustomEvent('fabushi:telegramWebViewEvent', {
            detail: { eventType: eventType, eventData: eventData }
          }));
        } catch (_) {}
      }

      window.Telegram.WebView.receiveEvent = function (eventType, rawEventData) {
        if (!eventType) return;
        var eventData = rawEventData;
        if (typeof eventData === 'string') {
          try { eventData = JSON.parse(eventData); } catch (_) {}
        }
        if (prevReceiveEvent) {
          try { prevReceiveEvent(eventType, eventData); } catch (_) {}
        }
        try {
          var webApp = window.Telegram && window.Telegram.WebApp;
          if (webApp) {
            if (eventType === 'main_button_pressed' && webApp.MainButton && typeof webApp.MainButton._fireClick === 'function') {
              webApp.MainButton._fireClick();
            } else if (eventType === 'secondary_button_pressed' && webApp.SecondaryButton && typeof webApp.SecondaryButton._fireClick === 'function') {
              webApp.SecondaryButton._fireClick();
            } else if (eventType === 'back_button_pressed' && webApp.BackButton && typeof webApp.BackButton._fireClick === 'function') {
              webApp.BackButton._fireClick();
            } else if (eventType === 'settings_button_pressed' && webApp.SettingsButton && typeof webApp.SettingsButton._fireClick === 'function') {
              webApp.SettingsButton._fireClick();
            } else if (eventType === 'theme_changed' && eventData && eventData.theme_params && typeof eventData.theme_params === 'object') {
              webApp.themeParams = Object.assign({}, webApp.themeParams || {}, eventData.theme_params);
            }
          }
        } catch (_) {}
        emitLocalEvent(eventType, eventData);
        try {
          var frame = document.getElementById('tg-app-frame');
          if (frame && frame.contentWindow) {
            frame.contentWindow.postMessage({
              eventType: eventType,
              eventData: eventData,
              direction: 'host_to_app'
            }, '*');
          }
        } catch (_) {}
      };
      if (typeof window.Telegram.WebView.postEvent !== 'function') {
        window.Telegram.WebView.postEvent = postBridgeToHost;
      }
      if (typeof window.Telegram.WebView.onEvent !== 'function') {
        window.Telegram.WebView.onEvent = function (eventType, cb) {
          if (!eventType || typeof cb !== 'function') return;
          eventListeners[eventType] = eventListeners[eventType] || [];
          eventListeners[eventType].push(cb);
        };
      }

      window.addEventListener('message', function (ev) {
        var d = ev && ev.data;
        if (typeof d === 'string') {
          try { d = JSON.parse(d); } catch (_) { return; }
        }
        if (!d || typeof d !== 'object') return;
        if (d.direction === 'host_to_app') return;
        if (d.type && String(d.type).indexOf('gpui_webmcp_') === 0) return;
        if (d.eventType) {
          postBridgeToHost(d.eventType, d.eventData);
        }
      });

      // Preserve any early __GPUI_WEBMCP__ & navigator.modelContext without clobbering registered tools.
      var existingMcp = window.__GPUI_WEBMCP__;
      if (!existingMcp || (!existingMcp._isHostWrapper && !existingMcp._isEarlyShim)) {
        var preservedTools = (existingMcp && existingMcp._tools) ? existingMcp._tools : {};
        var preservedStateProvider = (existingMcp && typeof existingMcp._stateProvider === 'function')
          ? existingMcp._stateProvider
          : null;
        window.__GPUI_WEBMCP__ = Object.assign({
          _isEarlyShim: true,
          _tools: preservedTools,
          _stateProvider: preservedStateProvider,
          registerTool: function (name, spec) {
            if (name && spec) { preservedTools[name] = spec; }
          },
          listTools: function () { return Object.keys(preservedTools); }
        }, existingMcp || {});
      }
      if (typeof navigator !== 'undefined' && navigator && !navigator.modelContext) {
        try {
          Object.defineProperty(navigator, 'modelContext', {
            configurable: true,
            enumerable: true,
            value: {
              registerTool: function (tool) {
                if (tool && tool.name && window.__GPUI_WEBMCP__ && typeof window.__GPUI_WEBMCP__.registerTool === 'function') {
                  window.__GPUI_WEBMCP__.registerTool(tool.name, tool);
                }
              },
              listTools: function () {
                return (window.__GPUI_WEBMCP__ && typeof window.__GPUI_WEBMCP__.listTools === 'function')
                  ? window.__GPUI_WEBMCP__.listTools()
                  : [];
              }
            }
          });
        } catch (_) {}
      }
    })();
    """

    /// Hardens inline/generated Mini App HTML with a strict CSP that permits `'wasm-unsafe-eval'`
    /// for portable WebAssembly bundles while forbidding network egress, frames, objects, and form posts.
    public nonisolated static let hardenedMiniAppWasmCspMeta =
        "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; img-src data: blob:; font-src data:; style-src 'unsafe-inline'; script-src 'unsafe-inline' 'wasm-unsafe-eval'; connect-src 'none'; media-src data:; frame-src 'none'; object-src 'none'; form-action 'none'; base-uri 'none'\">"

    public nonisolated static func hardenMiniAppHTMLWithWasmCSP(_ html: String) -> String {
        let baseHardened = hardenGeneratedMiniAppDocument(html)
        if baseHardened.contains("'wasm-unsafe-eval'") {
            return baseHardened
        }
        let legacyDirective = "script-src 'unsafe-inline';"
        if baseHardened.contains(legacyDirective) {
            return baseHardened.replacingOccurrences(
                of: legacyDirective,
                with: "script-src 'unsafe-inline' 'wasm-unsafe-eval';"
            )
        }
        return Self.hardenedMiniAppWasmCspMeta + baseHardened
    }

    @MainActor
    public final class PooledSession {
        public let key: PoolKey
        public let webView: FabushiFocusGatedWKWebView
        public let navigationDelegate: FabushiFocusGatedNavigationDelegate
        public private(set) var loadedURL: URL?
        public private(set) var loadCount: Int = 0
        public private(set) var fragmentReloadCount: Int = 0
        public private(set) var lastReloadCachePolicy: URLRequest.CachePolicy? = nil
        public private(set) var lastNavigationError: String? = nil
        public private(set) var lastDispatchedHostEventType: String? = nil
        public var onNavigationErrorChanged: (@MainActor (String?) -> Void)?
        internal let bridgeSession: MiniAppWebMcpBridgeSession
        internal let messageReceiver: MiniAppPooledMessageReceiver
        private var pendingWebMcpFailCallbacks: [UUID: @MainActor (String) -> Void] = [:]

        internal init(
            key: PoolKey,
            webView: FabushiFocusGatedWKWebView,
            navigationDelegate: FabushiFocusGatedNavigationDelegate,
            bridgeSession: MiniAppWebMcpBridgeSession,
            messageReceiver: MiniAppPooledMessageReceiver
        ) {
            self.key = key
            self.webView = webView
            self.navigationDelegate = navigationDelegate
            self.bridgeSession = bridgeSession
            self.messageReceiver = messageReceiver
        }

        public func loadIfNeeded(_ url: URL) {
            let currentURL = webView.url ?? loadedURL
            if let currentURL, currentURL == url {
                return
            }
            lastNavigationError = nil
            onNavigationErrorChanged?(nil)

            if FabushiMiniAppSessionPool.isSameDocumentFragmentChange(from: currentURL, to: url) {
                loadedURL = url
                loadCount += 1
                fragmentReloadCount += 1
                if let quotedData = try? JSONEncoder().encode(url.absoluteString),
                   let quoted = String(data: quotedData, encoding: .utf8)
                {
                    let js = "(function(){try{window.location.replace(\(quoted));window.location.reload();}catch(_){}})();"
                    webView.evaluateJavaScript(js, completionHandler: nil)
                    return
                }
            }

            loadedURL = url
            loadCount += 1
            let request = URLRequest(url: url)
            lastReloadCachePolicy = request.cachePolicy
            webView.load(request)
        }

        /// Explicitly reloads using `.reloadIgnoringLocalCacheData` (also recovering initial
        /// provisional load failures where `WKWebView.url` is still `nil`).
        public func reloadIgnoringLocalCache(url overrideURL: URL? = nil) {
            lastNavigationError = nil
            onNavigationErrorChanged?(nil)
            loadCount += 1
            if let target = overrideURL ?? loadedURL ?? webView.url {
                loadedURL = target
                let request = URLRequest(
                    url: target,
                    cachePolicy: .reloadIgnoringLocalCacheData,
                    timeoutInterval: 60
                )
                lastReloadCachePolicy = request.cachePolicy
                webView.load(request)
            } else {
                lastReloadCachePolicy = .reloadIgnoringLocalCacheData
                webView.reloadFromOrigin()
            }
        }

        public func loadHardenedHTMLIfNeeded(_ html: String, baseURL: URL?) {
            let hardened = FabushiMiniAppSessionPool.hardenMiniAppHTMLWithWasmCSP(html)
            lastNavigationError = nil
            onNavigationErrorChanged?(nil)
            loadCount += 1
            webView.loadHTMLString(hardened, baseURL: baseURL)
        }

        /// Dispatches a host→app event cleanly through `window.Telegram.WebView.receiveEvent`.
        public func dispatchHostEvent(eventType: String, eventDataJSON: String = "{}") {
            lastDispatchedHostEventType = eventType
            webView.callAsyncJavaScript(
                "if (window.Telegram && window.Telegram.WebView && typeof window.Telegram.WebView.receiveEvent === 'function') { window.Telegram.WebView.receiveEvent(eventType, eventData); }",
                arguments: [
                    "eventType": eventType,
                    "eventData": eventDataJSON,
                ],
                in: nil,
                in: .page,
                completionHandler: nil
            )
        }

        @discardableResult
        public func registerPendingWebMcpFailureHandler(_ handler: @escaping @MainActor (String) -> Void) -> UUID {
            let id = UUID()
            pendingWebMcpFailCallbacks[id] = handler
            return id
        }

        public func unregisterPendingWebMcpFailureHandler(_ id: UUID) {
            pendingWebMcpFailCallbacks.removeValue(forKey: id)
        }

        internal func recordNavigationStart() {
            lastNavigationError = nil
            onNavigationErrorChanged?(nil)
        }

        internal func recordNavigationSuccess() {
            lastNavigationError = nil
            onNavigationErrorChanged?(nil)
        }

        internal func recordNavigationFailure(_ error: any Error) {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                return
            }
            let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved = message.isEmpty ? "Mini App page failed to load" : message
            lastNavigationError = resolved
            settlePendingWebMcpRequests(errorMessage: resolved)
            onNavigationErrorChanged?(resolved)
        }

        public func settlePendingWebMcpRequests(errorMessage: String) {
            let callbacks = Array(pendingWebMcpFailCallbacks.values)
            pendingWebMcpFailCallbacks.removeAll()
            for cb in callbacks {
                cb(errorMessage)
            }
        }
    }

    @MainActor
    internal final class MiniAppPooledMessageReceiver: NSObject, WKScriptMessageHandler {
        private let nativeContextActions = MiniAppNativeContextActions()
        var onWebMcpMessage: (@MainActor ([String: Any]) -> Void)?

        nonisolated static func shouldDropEchoMessage(_ payload: [String: Any]) -> Bool {
            if let direction = payload["direction"] as? String,
               direction.trimmingCharacters(in: .whitespacesAndNewlines) == "host_to_app"
            {
                return true
            }
            if let type = payload["type"] as? String,
               type.hasPrefix("gpui_webmcp_")
            {
                return true
            }
            return false
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard let payload = message.body as? [String: Any] else { return }
            if Self.shouldDropEchoMessage(payload) {
                return
            }
            if message.name == miniAppNativeContextMenuHandler, let webView = message.webView {
                nativeContextActions.present(payload: payload, from: webView)
                return
            }
            onWebMcpMessage?(payload)
        }
    }

    private static var _sharedInstance: FabushiMiniAppSessionPool?
    public static var shared: FabushiMiniAppSessionPool {
        if let existing = _sharedInstance {
            return existing
        }
        let created = FabushiMiniAppSessionPool()
        _sharedInstance = created
        return created
    }

    private var sessions: [PoolKey: PooledSession] = [:]

    public init() {}

    public var activeCount: Int {
        sessions.count
    }

    public func existingSession(generation: UInt64, appKey: String) -> PooledSession? {
        sessions[PoolKey(generation: generation, appKey: appKey)]
    }

    public func acquireOrCreateSession(
        generation: UInt64,
        appKey: String,
        accountId: String?,
        onWebMcpMessage: (@MainActor ([String: Any]) -> Void)? = nil
    ) -> PooledSession {
        let key = PoolKey(generation: generation, appKey: appKey)
        if let existing = sessions[key], !existing.webView.didTeardownSession {
            if let onWebMcpMessage {
                existing.messageReceiver.onWebMcpMessage = onWebMcpMessage
            }
            return existing
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = makeIsolatedDataStore(accountId: accountId, appKey: appKey)
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.userContentController.addUserScript(
            WKUserScript(
                source: Self.v261BridgeShimJavaScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        config.userContentController.addUserScript(
            WKUserScript(
                source: miniAppNativeContextMenuJavaScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )

        let webView = FabushiFocusGatedWKWebView(frame: .zero, configuration: config)
        webView.allowFirstResponder = false
        let navDelegate = FabushiFocusGatedNavigationDelegate()
        navDelegate.shouldAllowNavigation = { action in
            guard let url = action.request.url else { return false }
            if isTrustedWebMcpBridgeURL(url) {
                return true
            }
            guard let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http"
            else {
                return false
            }
            return url.host != nil
        }
        webView.navigationDelegate = navDelegate

        let receiver = MiniAppPooledMessageReceiver()
        receiver.onWebMcpMessage = onWebMcpMessage
        webView.registerWeakMessageHandler(receiver, name: miniAppNativeContextMenuHandler)
        webView.registerWeakMessageHandler(receiver, name: "fabushiWebMcp")

        let bridgeSession = MiniAppWebMcpBridgeSession(
            pluginInstanceId: "\(appKey):\(UUID().uuidString)",
            nonce: UUID().uuidString.replacingOccurrences(of: "-", with: ""),
            grants: [],
            generation: generation
        )

        let pooled = PooledSession(
            key: key,
            webView: webView,
            navigationDelegate: navDelegate,
            bridgeSession: bridgeSession,
            messageReceiver: receiver
        )

        navDelegate.onDidStartNavigation = { [weak pooled] _ in
            pooled?.recordNavigationStart()
        }
        navDelegate.onDidFinishNavigation = { [weak pooled] _ in
            pooled?.recordNavigationSuccess()
        }
        navDelegate.onDidFailNavigation = { [weak pooled] _, error in
            pooled?.recordNavigationFailure(error)
        }

        sessions[key] = pooled
        return pooled
    }

    public func teardownSession(generation: UInt64, appKey: String, accountId: String?) {
        let key = PoolKey(generation: generation, appKey: appKey)
        if let pooled = sessions.removeValue(forKey: key) {
            pooled.settlePendingWebMcpRequests(errorMessage: "Mini App session closed")
            pooled.webView.teardownSession()
            ActiveMiniAppWebMcpSessionRegistry.shared.unregister(
                pluginId: appKey,
                pluginInstanceId: pooled.bridgeSession.pluginInstanceId,
                generation: pooled.bridgeSession.generation
            )
        }
        if let accountId, !accountId.isEmpty {
            ActiveMiniAppWebMcpSessionRegistry.shared.revokeSession(
                accountKey: accountId,
                pluginId: appKey
            )
        }
    }

    public func teardownAll(revokingAccountId accountId: String? = nil) {
        let all = Array(sessions.values)
        sessions.removeAll()
        for pooled in all {
            pooled.settlePendingWebMcpRequests(errorMessage: "Mini App session closed")
            pooled.webView.teardownSession()
            ActiveMiniAppWebMcpSessionRegistry.shared.unregister(
                pluginId: pooled.key.appKey,
                pluginInstanceId: pooled.bridgeSession.pluginInstanceId,
                generation: pooled.bridgeSession.generation
            )
        }
        if let accountId, !accountId.isEmpty {
            ActiveMiniAppWebMcpSessionRegistry.shared.revokeSessions(accountKey: accountId)
        }
    }

    private func makeIsolatedDataStore(accountId: String?, appKey: String) -> WKWebsiteDataStore {
        guard let accountId, !accountId.isEmpty else {
            return .nonPersistent()
        }
        let digest = SHA256.hash(data: Data("fabushi.miniapp.store.v1:\(accountId):\(appKey)".utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let uuid = UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
        return WKWebsiteDataStore(forIdentifier: uuid)
    }
}
