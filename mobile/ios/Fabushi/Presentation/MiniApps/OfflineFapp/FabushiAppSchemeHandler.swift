import Foundation
import os
import WebKit

private struct UncheckedSchemeTaskBox: @unchecked Sendable {
    let task: any WKURLSchemeTask
}

/// `WKURLSchemeHandler` serving verified offline `fabushi-app://<app_id>/<rel_path>` assets
/// directly from Rust Core (`fapp.resolveAsset`) with strict CSP (`'wasm-unsafe-eval'`) & MIME headers.
///
/// Security invariants:
/// - Pins requests to `expectedAppId` so one Mini-App WebView can never read another app's assets.
/// - Rejects path traversal (`..`, `\`, NUL, percent-encoded dot/slash/backslash segments) before invoking Rust Core.
/// - Sets `Content-Security-Policy`, `X-Content-Type-Options: nosniff`, `Cross-Origin-Resource-Policy: same-origin`,
///   `Cache-Control: no-store`, and `X-Fabushi-Asset-Sha256` on every response.
@MainActor
public final class FabushiAppSchemeHandler: NSObject, WKURLSchemeHandler {
    public nonisolated static let scheme = "fabushi-app"
    public nonisolated static let defaultOfflineCsp =
        "default-src 'self' fabushi-app:; script-src 'self' fabushi-app: 'wasm-unsafe-eval'; " +
        "style-src 'self' fabushi-app: 'unsafe-inline'; img-src 'self' fabushi-app: data: blob:; " +
        "connect-src 'none'; object-src 'none'; frame-ancestors 'none'; base-uri 'none';"

    private nonisolated let expectedAppId: String
    private nonisolated let core: any FabushiMobileAppCoreProtocol
    private nonisolated let workQueue = DispatchQueue(label: "com.fabushi.apphost.scheme", qos: .userInitiated)
    private nonisolated let activeTasksLock = OSAllocatedUnfairLock<Set<ObjectIdentifier>>(initialState: [])

    public init(expectedAppId: String, core: any FabushiMobileAppCoreProtocol) {
        self.expectedAppId = expectedAppId.lowercased()
        self.core = core
        super.init()
    }

    public func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let taskId = ObjectIdentifier(urlSchemeTask)
        activeTasksLock.withLock { $0.insert(taskId) }
        let taskBox = UncheckedSchemeTaskBox(task: urlSchemeTask)

        guard let url = urlSchemeTask.request.url else {
            finishWithError(taskBox, taskId: taskId, code: NSURLErrorBadURL, reason: "Missing URL")
            return
        }

        guard let parsed = Self.validateAndExtractAssetPath(url: url, expectedAppId: expectedAppId) else {
            finishWithStatus(taskBox, taskId: taskId, url: url, statusCode: 403, body: "Forbidden asset path")
            return
        }

        let core = self.core
        workQueue.async { [weak self] in
            guard let self else { return }
            guard self.isTaskActive(taskId) else { return }

            do {
                let payload = try core.resolveAsset(appId: parsed.appId, relPath: parsed.relPath)
                let csp = payload.cspHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? Self.defaultOfflineCsp
                    : payload.cspHeader

                let headers: [String: String] = [
                    "Content-Type": payload.mimeType,
                    "Content-Length": String(payload.bytes.count),
                    "Content-Security-Policy": csp,
                    "X-Content-Type-Options": "nosniff",
                    "Cross-Origin-Resource-Policy": "same-origin",
                    "Cache-Control": "no-store",
                    "X-Fabushi-Asset-Sha256": payload.sha256,
                ]

                guard let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: headers
                ) else {
                    self.finishWithError(
                        taskBox,
                        taskId: taskId,
                        code: NSURLErrorCannotParseResponse,
                        reason: "Failed to construct HTTPURLResponse"
                    )
                    return
                }

                let bytes = payload.bytes
                Task { @MainActor [weak self] in
                    guard let self, self.consumeTask(taskId) else { return }
                    taskBox.task.didReceive(response)
                    taskBox.task.didReceive(bytes)
                    taskBox.task.didFinish()
                }
            } catch FabushiAppCoreError.appNotFound {
                self.finishWithStatus(taskBox, taskId: taskId, url: url, statusCode: 404, body: "Asset not found")
            } catch FabushiAppCoreError.appQuarantined(let msg) {
                self.finishWithStatus(taskBox, taskId: taskId, url: url, statusCode: 423, body: msg)
            } catch {
                self.finishWithStatus(
                    taskBox,
                    taskId: taskId,
                    url: url,
                    statusCode: 403,
                    body: "Asset verification failed: \(error.localizedDescription)"
                )
            }
        }
    }

    public func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        let taskId = ObjectIdentifier(urlSchemeTask)
        activeTasksLock.withLock { _ = $0.remove(taskId) }
    }

    /// Validates `fabushi-app://<app_id>/<rel_path>` and enforces strict host pinning + traversal checks.
    public nonisolated static func validateAndExtractAssetPath(
        url: URL,
        expectedAppId: String
    ) -> (appId: String, relPath: String)? {
        guard url.scheme?.lowercased() == Self.scheme else { return nil }
        guard let host = url.host?.lowercased(), host == expectedAppId.lowercased() else { return nil }

        // Reject percent-encoded traversal, slashes, backslashes, or NUL bytes in the raw URL string
        let absLower = url.absoluteString.lowercased()
        if absLower.contains("%2e") || absLower.contains("%2f") || absLower.contains("%5c") || absLower.contains("%00") {
            return nil
        }

        let rawPath = url.path
        if rawPath.contains("\\") || rawPath.contains("\0") {
            return nil
        }

        let trimmed = rawPath.hasPrefix("/") ? String(rawPath.dropFirst()) : rawPath
        let relPath = trimmed.isEmpty ? "ui/web/index.html" : trimmed

        let segments = relPath.split(separator: "/", omittingEmptySubsequences: false)
        for seg in segments {
            if seg.isEmpty || seg == "." || seg == ".." {
                return nil
            }
        }

        return (appId: host, relPath: relPath)
    }

    private nonisolated func isTaskActive(_ taskId: ObjectIdentifier) -> Bool {
        activeTasksLock.withLock { $0.contains(taskId) }
    }

    private nonisolated func consumeTask(_ taskId: ObjectIdentifier) -> Bool {
        activeTasksLock.withLock { $0.remove(taskId) != nil }
    }

    private nonisolated func finishWithStatus(
        _ taskBox: UncheckedSchemeTaskBox,
        taskId: ObjectIdentifier,
        url: URL,
        statusCode: Int,
        body: String
    ) {
        let data = Data(body.utf8)
        let headers: [String: String] = [
            "Content-Type": "text/plain; charset=utf-8",
            "Content-Length": String(data.count),
            "Content-Security-Policy": "default-src 'none';",
            "X-Content-Type-Options": "nosniff",
            "Cache-Control": "no-store",
        ]
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )
        Task { @MainActor [weak self] in
            guard let self, self.consumeTask(taskId) else { return }
            if let response {
                taskBox.task.didReceive(response)
                taskBox.task.didReceive(data)
                taskBox.task.didFinish()
            } else {
                taskBox.task.didFailWithError(URLError(.cannotLoadFromNetwork))
            }
        }
    }

    private nonisolated func finishWithError(
        _ taskBox: UncheckedSchemeTaskBox,
        taskId: ObjectIdentifier,
        code: Int,
        reason: String
    ) {
        let err = NSError(
            domain: "com.fabushi.apphost.scheme",
            code: code,
            userInfo: [NSLocalizedDescriptionKey: reason]
        )
        Task { @MainActor [weak self] in
            guard let self, self.consumeTask(taskId) else { return }
            taskBox.task.didFailWithError(err)
        }
    }
}
