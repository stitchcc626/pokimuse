// MuseWebView.swift — pokimuse
// Loads the bundled nanoMuse Web UI through the read-only `pokimuse-muse://app` scheme.
// It never loads file:// or remote pages inside the web view. The only script injected is a
// small read-only config object (relay address + status word); no API key, token, or model
// prompt ever reaches the page.
import SwiftUI
import UIKit
import WebKit

/// The minimal one-way JS bridge: `window.__POKIMUSE__` is a plain read-only config object.
enum MuseBridge {
    static func documentStartScript(configJSON: String) -> String {
        "window.__POKIMUSE__ = \(safe(configJSON));"
    }

    static func updateScript(configJSON: String) -> String {
        "window.__POKIMUSE__ = \(safe(configJSON)); try { window.dispatchEvent(new CustomEvent('pokimuse-config', { detail: window.__POKIMUSE__ })); } catch (e) {}"
    }

    private static func safe(_ source: String) -> String {
        source
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }
}

struct MuseWebView: UIViewRepresentable {
    /// Pre-encoded JSON from `ModeController.bridgeConfigJSON` (public config only).
    var configJSON: String
    /// When a reachable relay is configured, load its own same-origin Web UI. nil = bundled preview.
    var remoteURL: URL? = nil
    /// Increments to reload the bundled page from scratch.
    var reloadToken: Int
    var onLoaded: () -> Void = {}
    var onFailed: (String) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let handler = MuseSchemeHandler(responder: MuseAssetResponder(store: MuseStaticStore()))
        configuration.setURLSchemeHandler(handler, forURLScheme: MuseScheme.urlScheme)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.backgroundColor = .systemBackground
        webView.isOpaque = true
        #if DEBUG
        if #available(iOS 16.4, *) { webView.isInspectable = true }
        #endif
        context.coordinator.attach(webView: webView)
        context.coordinator.update(configJSON: configJSON, token: reloadToken, remoteURL: remoteURL)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.update(configJSON: configJSON, token: reloadToken, remoteURL: remoteURL)
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.stopLoading()
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
        uiView.configuration.userContentController.removeAllUserScripts()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: MuseWebView
        private weak var webView: WKWebView?
        private var loadedToken = -1
        private var loadedRemote: URL?
        private var lastConfigJSON = ""

        init(_ parent: MuseWebView) {
            self.parent = parent
        }

        func attach(webView: WKWebView) {
            self.webView = webView
        }

        /// First load, or a reload when the token changed. Re-registers the document-start
        /// script with the current config so a reload never shows a stale relay address.
        func update(configJSON: String, token: Int, remoteURL: URL?) {
            guard let webView else { return }
            if token != loadedToken || remoteURL != loadedRemote {
                loadedToken = token
                loadedRemote = remoteURL
                lastConfigJSON = configJSON
                let controller = webView.configuration.userContentController
                controller.removeAllUserScripts()
                if let remoteURL {
                    // The relay serves the real Muse Web UI. No JS bridge or secret is injected into it.
                    var request = URLRequest(url: remoteURL)
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    webView.load(request)
                } else {
                    controller.addUserScript(WKUserScript(
                        source: MuseBridge.documentStartScript(configJSON: configJSON),
                        injectionTime: .atDocumentStart,
                        forMainFrameOnly: true))
                    var request = URLRequest(url: MuseScheme.startURL)
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    webView.load(request)
                }
                return
            }
            guard remoteURL == nil, configJSON != lastConfigJSON else { return }
            lastConfigJSON = configJSON
            webView.evaluateJavaScript(MuseBridge.updateScript(configJSON: configJSON), completionHandler: nil)
        }

        // MARK: Navigation policy

        /// Only the bundled `pokimuse-muse://app` origin loads inside the web view. Every other
        /// URL is cancelled there; a user-tapped http/https/mailto link is handed to iOS, and
        /// anything else (file, data, javascript, custom schemes) is dropped.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .cancel }
            // With a configured relay, allow navigation only inside that relay's own origin
            // (scheme + host + port). Cross-origin links are handed to iOS only when the owner tapped them.
            if let remote = parent.remoteURL,
               url.scheme?.lowercased() == remote.scheme?.lowercased(),
               url.host?.lowercased() == remote.host?.lowercased(),
               url.port == remote.port {
                return .allow
            }
            if url.scheme?.lowercased() == MuseScheme.urlScheme {
                return url.host?.lowercased() == MuseScheme.host ? .allow : .cancel
            }
            if navigationAction.navigationType == .linkActivated, let target = MuseExternalLink.allowed(url) {
                UIApplication.shared.open(target, options: [:], completionHandler: nil)
            }
            return .cancel
        }

        /// `target=_blank`: never create a second web view; a tapped safe link goes to iOS.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url, let target = MuseExternalLink.allowed(url) {
                UIApplication.shared.open(target, options: [:], completionHandler: nil)
            }
            return nil
        }

        // MARK: Load feedback

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.onLoaded()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            parent.onFailed(ModeCopy.text(
                en: "The web content process ended. Reload the preview.",
                zhHans: "Web 内容进程已终止，请重新加载预览。",
                zhHant: "Web 內容處理程序已終止，請重新載入預覽。"))
        }

        private func report(_ error: Error) {
            let ns = error as NSError
            // Cancelled navigations are our own policy or a replaced load (e.g. reload).
            if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled || ns.code == 102 { return }
            parent.onFailed(error.localizedDescription)
        }
    }
}
