import SwiftUI
import AppKit
import WebKit

// MARK: - Web Plugin Configuration

public struct IslandWebConfiguration {
    public var initialURL: URL
    public var engine: WebAppEngine
    public var siteID: String
    public var customUserAgent: String
    public var zoomFactor: Double
    public var customCSS: String?
    public var customJS: String?
    public var allowsBackForwardNavigationGestures: Bool
    
    public init(
        initialURL: URL,
        engine: WebAppEngine,
        siteID: String,
        customUserAgent: String = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15",
        zoomFactor: Double = 0.88,
        customCSS: String? = nil,
        customJS: String? = nil,
        allowsBackForwardNavigationGestures: Bool = true
    ) {
        self.initialURL = initialURL
        self.engine = engine
        self.siteID = siteID
        self.customUserAgent = customUserAgent
        self.zoomFactor = zoomFactor
        self.customCSS = customCSS
        self.customJS = customJS
        self.allowsBackForwardNavigationGestures = allowsBackForwardNavigationGestures
    }
}

// MARK: - Web Plugin Controller

public class IslandWebController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    @Published public var title: String = ""
    @Published public var isLoading: Bool = false
    @Published public var canGoBack: Bool = false
    @Published public var canGoForward: Bool = false
    @Published public var estimatedProgress: Double = 0.0
    @Published public var currentURL: URL?

    /// Callback when the web page issues an HTML5 Web Notification via window.Notification
    public var onNotificationReceived: ((_ title: String, _ body: String, _ icon: String?) -> Void)?
    
    public let configuration: IslandWebConfiguration
    @Published private(set) var contentView: NSView?
    @Published private(set) var loadingError: String?
    private var webView: WKWebView?
    private var nativeEngine: NativeWebEngine?

    /// Back-reference to the owning plugin, set by `WebAppPlugin.init(descriptor:defaults:)`.
    ///
    /// The controller needs the plugin to read the gateway token and the origin URL
    /// inside `decidePolicyFor`. A weak reference keeps the controller from
    /// extending the plugin's lifetime — the plugin owns the controller, not the
    /// other way around.
    public weak var plugin: WebAppPlugin?
    
    private var observers: [NSKeyValueObservation] = []

    public init(configuration: IslandWebConfiguration) {
        self.configuration = configuration
        super.init()
        // Restore the user's saved zoom before the web view is built, so the
        // restored value is what `setupWebView` applies as the initial
        // `pageZoom` rather than the config default that would override it.
        self.currentZoom = UserDefaults.standard.object(forKey: zoomDefaultsKey) as? Double
            ?? configuration.zoomFactor
    }

    func prepareForPresentation() {
        guard contentView == nil, let plugin, plugin.isEnabled, plugin.webController === self else { return }
        loadingError = nil
        isLoading = true

        if configuration.engine == .webKit {
            setupWebView()
            return
        }

        do {
            let url = navigationReplacement(for: configuration.initialURL) ?? configuration.initialURL
            let engine = try NativeWebEngine(engine: configuration.engine, url: url, siteID: configuration.siteID,
                                             zoom: currentZoom, onEvent: { [weak self] event, payload in
                self?.receive(event, payload: payload)
            }, navigation: { [weak self] url in
                self?.navigationReplacement(for: url)
            })
            nativeEngine = engine
            contentView = engine.view
        } catch {
            isLoading = false
            loadingError = error.localizedDescription
        }
    }

    func closeSession() {
        webView?.stopLoading()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "islandNotification")
        observers.removeAll()
        webView = nil
        nativeEngine = nil
        contentView = nil
        isLoading = false
        canGoBack = false
        canGoForward = false
        estimatedProgress = 0
        currentURL = nil
        title = ""
        loadingError = nil
    }
    
    private func setupWebView() {
        let config = WKWebViewConfiguration()
        
        // Persistent cookies, localStorage, session across island invocations
        config.websiteDataStore = WKWebsiteDataStore.default()
        
        // Inject custom CSS & JS if provided
        let userContentController = WKUserContentController()
        
        if let css = configuration.customCSS {
            let cssSource = """
            var style = document.createElement('style');
            style.innerHTML = `\(css)`;
            document.head.appendChild(style);
            """
            let userScript = WKUserScript(source: cssSource, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
            userContentController.addUserScript(userScript)
        }
        
        if let js = configuration.customJS {
            let userScript = WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
            userContentController.addUserScript(userScript)
        }
        
        // Inject Web Notifications API polyfill bridge
        let notificationBridgeJS = """
        (function() {
            if (window._islandNotificationBridgeInstalled) return;
            window._islandNotificationBridgeInstalled = true;
            
            function IslandWebNotification(title, options) {
                options = options || {};
                this.title = title || "";
                this.body = options.body || "";
                this.icon = options.icon || "";
                this.tag = options.tag || "";
                
                try {
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.islandNotification) {
                        window.webkit.messageHandlers.islandNotification.postMessage({
                            title: String(this.title),
                            body: String(this.body),
                            icon: String(this.icon),
                            tag: String(this.tag)
                        });
                    }
                } catch(e) {
                    console.error("[IslandWebNotification] Error posting message:", e);
                }
            }
            
            IslandWebNotification.permission = "granted";
            IslandWebNotification.requestPermission = function(callback) {
                if (typeof callback === "function") {
                    try { callback("granted"); } catch(e) {}
                }
                return Promise.resolve("granted");
            };
            
            IslandWebNotification.prototype.close = function() {};
            IslandWebNotification.prototype.addEventListener = function() {};
            IslandWebNotification.prototype.removeEventListener = function() {};
            IslandWebNotification.prototype.dispatchEvent = function() { return true; };
            
            window.Notification = IslandWebNotification;
            
            if (typeof navigator !== "undefined" && navigator.permissions && navigator.permissions.query) {
                var origQuery = navigator.permissions.query.bind(navigator.permissions);
                navigator.permissions.query = function(param) {
                    if (param && param.name === "notifications") {
                        return Promise.resolve({ state: "granted", onchange: null });
                    }
                    return origQuery(param);
                };
            }
        })();
        """
        let bridgeScript = WKUserScript(source: notificationBridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        userContentController.addUserScript(bridgeScript)
        userContentController.add(WebNotificationHandler(controller: self), name: "islandNotification")
        
        config.userContentController = userContentController
        
        // Optimize process configuration
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.customUserAgent = configuration.customUserAgent
        web.allowsBackForwardNavigationGestures = configuration.allowsBackForwardNavigationGestures
        // Apply the *current* zoom (restored from UserDefaults in `init`), not the
        // raw config default, otherwise the restore is immediately overwritten.
        web.pageZoom = CGFloat(currentZoom)
        
        // Set transparent background to blend into Island glass
        web.setValue(false, forKey: "drawsBackground")
        
        self.webView = web
        contentView = web
        
        setupObservers(for: web)
        loadInitialURL()
    }
    
    public func loadInitialURL() {
        let request = URLRequest(
            url: configuration.initialURL,
            cachePolicy: .useProtocolCachePolicy,
            timeoutInterval: 30.0
        )
        webView?.load(request)
    }
    
    public func reload() {
        if let nativeEngine {
            nativeEngine.send(.reload)
        } else if let webView {
            webView.reload()
        } else {
            prepareForPresentation()
        }
    }
    
    public func goBack() {
        guard canGoBack else { return }
        if let nativeEngine { nativeEngine.send(.back) }
        else { webView?.goBack() }
    }
    
    public func goForward() {
        guard canGoForward else { return }
        if let nativeEngine { nativeEngine.send(.forward) }
        else { webView?.goForward() }
    }
    
    /// Restored from `UserDefaults` on launch so a chosen zoom survives relaunch.
    /// `configuration.zoomFactor` is only the initial default, not the source of
    /// truth — without this, every launch silently reverted to 0.88 and the zoom
    /// controls read as if they were not sticking.
    ///
    /// Assigned in `init` rather than in an initializer expression because it
    /// depends on `configuration`, which is not yet set at that point.
    @Published public var currentZoom: Double = 1.0

    /// Per-site key, so two web plugins do not share one zoom setting.
    private var zoomDefaultsKey: String {
        let host = configuration.initialURL.host ?? configuration.initialURL.absoluteString
        return "islandWebZoom_\(host)"
    }

    public func openInExternalBrowser() {
        let target = currentURL.flatMap { Self.isWebURL($0) ? $0 : nil } ?? configuration.initialURL
        openExternally(target)
    }
    
    public func setZoom(_ zoom: Double) {
        currentZoom = max(0.50, min(1.50, zoom))
        webView?.pageZoom = CGFloat(currentZoom)
        nativeEngine?.send(.zoom, value: currentZoom)
        UserDefaults.standard.set(currentZoom, forKey: zoomDefaultsKey)
    }
    
    public func zoomIn() {
        setZoom(currentZoom + 0.08)
    }
    
    public func zoomOut() {
        setZoom(currentZoom - 0.08)
    }
    
    public func resetZoom() {
        setZoom(configuration.zoomFactor)
    }
    
    public func clearCache() {
        if let nativeEngine {
            nativeEngine.send(.clearCache)
            return
        }
        guard let webView else { return }
        let dataTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        let dateFrom = Date(timeIntervalSince1970: 0)
        webView.configuration.websiteDataStore.removeData(ofTypes: dataTypes, modifiedSince: dateFrom) { [weak self, weak webView] in
            DispatchQueue.main.async {
                guard let self, let webView, self.webView === webView else { return }
                self.loadInitialURL()
            }
        }
    }
    
    private func setupObservers(for webView: WKWebView) {
        let update: (WKWebView) -> Void = { [weak self] web in
            DispatchQueue.main.async {
                guard let self, self.webView === web else { return }
                self.apply(State(url: web.url, title: web.title ?? "", loading: web.isLoading,
                                 canGoBack: web.canGoBack, canGoForward: web.canGoForward,
                                 progress: web.estimatedProgress))
            }
        }
        observers = [
            webView.observe(\.title) { web, _ in update(web) },
            webView.observe(\.isLoading) { web, _ in update(web) },
            webView.observe(\.estimatedProgress) { web, _ in update(web) },
            webView.observe(\.url) { web, _ in update(web) },
            webView.observe(\.canGoBack) { web, _ in update(web) },
            webView.observe(\.canGoForward) { web, _ in update(web) },
        ]
    }

    private struct State: Decodable {
        var url: URL?
        var title: String?
        var loading: Bool?
        var canGoBack: Bool?
        var canGoForward: Bool?
        var progress: Double?
    }

    private struct NotificationPayload: Decodable {
        var title: String?
        var body: String?
        var icon: String?
    }

    private func apply(_ state: State) {
        if let url = state.url, currentURL != url { currentURL = url }
        if let value = state.title, title != value { title = value }
        if let value = state.loading, isLoading != value { isLoading = value }
        if let value = state.canGoBack, canGoBack != value { canGoBack = value }
        if let value = state.canGoForward, canGoForward != value { canGoForward = value }
        if let value = state.progress, estimatedProgress != value { estimatedProgress = value }
    }

    private func receive(_ event: NativeWebEngine.Event, payload: String) {
        switch event {
        case .state:
            guard let state = try? JSONDecoder().decode(State.self, from: Data(payload.utf8)) else { return }
            if state.loading == true, loadingError != nil { loadingError = nil }
            apply(state)
        case .notification:
            guard let notice = try? JSONDecoder().decode(NotificationPayload.self, from: Data(payload.utf8)) else { return }
            onNotificationReceived?(notice.title ?? "", notice.body ?? "", notice.icon)
        case .error:
            isLoading = false
            loadingError = payload
        case .openExternal:
            if let url = URL(string: payload) { openExternally(url) }
        }
    }

    private static func isWebURL(_ url: URL) -> Bool {
        url.scheme.map { WebAppDescriptor.supportedSchemes.contains($0.lowercased()) } ?? false
    }

    private func openExternally(_ url: URL) {
        if Self.isWebURL(url) { NSWorkspace.shared.open(url) }
    }

    private func navigationReplacement(for url: URL) -> URL? {
        guard let plugin else { return nil }
        let descriptor = plugin.descriptor
        let token = plugin.gatewayToken(for: descriptor)
        if case .redirect(let target) = WebAppURLToken.decidePolicy(token: token, origin: descriptor.url, navigation: url) {
            return target
        }
        return nil
    }

    // MARK: - WKScriptMessageHandler
    
    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "islandNotification",
              let dict = message.body as? [String: Any] else { return }
        
        let title = dict["title"] as? String ?? ""
        let body = dict["body"] as? String ?? ""
        let icon = dict["icon"] as? String
        
        DispatchQueue.main.async { [weak self] in
            self?.onNotificationReceived?(title, body, icon)
        }
    }
    
    // MARK: - WKNavigationDelegate

    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, let target = navigationReplacement(for: url) else {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        webView.load(URLRequest(url: target))
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        loadingError = nil
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        isLoading = false
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView, (error as NSError).code != NSURLErrorCancelled else { return }
        isLoading = false
        loadingError = error.localizedDescription
    }

    // Handle external links (target="_blank" or window.open)
    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            // Open external link in system default browser
            openExternally(url)
        }
        return nil
    }
}

private final class WebNotificationHandler: NSObject, WKScriptMessageHandler {
    weak var controller: IslandWebController?

    init(controller: IslandWebController) {
        self.controller = controller
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        controller?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - SwiftUI NSViewRepresentable Host

public struct IslandWebViewHost: NSViewRepresentable {
    @ObservedObject public var controller: IslandWebController

    public init(controller: IslandWebController) {
        self.controller = controller
    }

    public func makeNSView(context: Context) -> NSView {
        NSView()
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        if let view = controller.contentView, view.superview === nsView { return }
        nsView.subviews.forEach { $0.removeFromSuperview() }
        guard let view = controller.contentView else { return }
        view.removeFromSuperview()
        view.frame = nsView.bounds
        view.autoresizingMask = [.width, .height]
        nsView.addSubview(view)
    }
}
