//
// Vespertine: TIDAL's own sign-in page, in a web view that keeps nothing: no cookies, no cache, no saved passwords (a
// non-persistent website data store, made new for each sign-in). The page ends by going to TIDAL's redirect address, which
// is caught and never loaded: it carries the sign-in's answer. Vespertine never reads the page or what is typed into it.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import SwiftUI
import WebKit

struct TidalPageView: NSViewRepresentable {
    let url: URL
    /// Told of each address the page goes to; answers true when that address ended the sign-in (it is then not loaded).
    let went: @MainActor (URL) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(went: went) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        view.setValue(false, forKey: "drawsBackground")
        view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.went = went
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var went: @MainActor (URL) -> Bool

        init(went: @escaping @MainActor (URL) -> Bool) { self.went = went }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
            if went(url) { return decisionHandler(.cancel) }
            // Only https pages (and the blank page a frame starts with) are loaded in a sign-in window.
            let scheme = url.scheme?.lowercased()
            decisionHandler(scheme == "https" || url.absoluteString == "about:blank" || scheme == "data" ? .allow : .cancel)
        }

        /// A link that wants a new window opens in this one.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = navigationAction.request.url, url.scheme?.lowercased() == "https" { webView.load(URLRequest(url: url)) }
            return nil
        }
    }
}
