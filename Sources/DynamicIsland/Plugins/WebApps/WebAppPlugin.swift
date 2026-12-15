import SwiftUI
import AppKit

/// The single `IslandPlugin` implementation behind every web app.
///
/// There is deliberately no per-app subclass. `MessengerPlugin` existed only because
/// one hardcoded site made a class look necessary; with the site as data, every web
/// app — seeded, typed by the user, or restored from a preset — takes this one path.
/// Per-app behaviour that cannot be derived from the descriptor does not belong here
/// at all; it belongs in the page.
public final class WebAppPlugin: ObservableObject, IslandPlugin {
    public let id: String
    public var name: String
    public var icon: String
    public var subtitle: String { "Web app inside the notch" }
    public var author: String { "Dynamic Island Community" }
    public var version: String { "1.0.0" }

    public var capabilities: IslandPluginCapabilities {
        [.variableHeight, .compactAccessory, .customSettings]
    }

    /// Backing data. Mutations go through `apply` so the descriptor stays the
    /// single source of truth rather than drifting from the live fields.
    public private(set) var descriptor: WebAppDescriptor

    /// Per-install preferences storage. Injected so tests can use a private
    /// suite (mirrors `WebAppStore.init`). Production uses `.standard`.
    private let defaults: UserDefaults

    public private(set) var webController: IslandWebController

    public var isEnabled: Bool {
        get { descriptor.isEnabled }
        set {
            guard descriptor.isEnabled != newValue else { return }
            if !newValue { webController.closeSession() }
            descriptor.isEnabled = newValue
            WebAppStore.shared.setEnabled(newValue, id: id)
        }
    }

    public convenience init(descriptor: WebAppDescriptor) {
        self.init(descriptor: descriptor, defaults: .standard)
    }

    /// Designated init that takes a `UserDefaults` instance.
    ///
    /// Tests inject a per-suite defaults so persistent state cannot leak across
    /// runs (mirrors `WebAppStore.init`). Production uses `.standard`.
    init(descriptor: WebAppDescriptor, defaults: UserDefaults) {
        self.descriptor = descriptor
        self.id = descriptor.id
        self.name = descriptor.name
        self.icon = WebAppPlugin.systemSymbol(for: descriptor)
        self.defaults = defaults
        self.webController = IslandWebController(configuration: WebAppPlugin.configuration(for: descriptor))
        configureController()
    }

    /// Changing the engine or address requires a separate browser session.
    func apply(_ updated: WebAppDescriptor) {
        let needsNewSession = updated.url != descriptor.url || updated.engine != descriptor.engine
        descriptor = updated
        name = updated.name
        if needsNewSession || !updated.isEnabled {
            webController.closeSession()
        }
        if needsNewSession {
            webController = IslandWebController(configuration: WebAppPlugin.configuration(for: updated))
            configureController()
        }
        objectWillChange.send()
    }

    private func configureController() {
        webController.plugin = self
        webController.onNotificationReceived = { [weak self] title, body, iconURL in
            self?.handleNotification(title: title, body: body, iconURL: iconURL)
        }
    }

    // MARK: - Derived configuration

    static func configuration(for descriptor: WebAppDescriptor) -> IslandWebConfiguration {
        IslandWebConfiguration(
            initialURL: descriptor.url,
            engine: descriptor.engine,
            siteID: descriptor.id,
            customUserAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15",
            zoomFactor: 0.88,
            customCSS: Self.notchCSS,
            customJS: nil,
            allowsBackForwardNavigationGestures: true
        )
    }

    /// Thins out the page's own scrollbars so they don't fight the island's chrome.
    private static let notchCSS = """
    ::-webkit-scrollbar {
        width: 4px;
        height: 4px;
    }
    ::-webkit-scrollbar-thumb {
        background: rgba(255, 255, 255, 0.25);
        border-radius: 4px;
    }
    ::-webkit-scrollbar-track {
        background: transparent;
    }
    """

    /// A neutral SF Symbol. A web app has no authentic logo unless one was cached,
    /// and inventing a branded glyph would be fabricating identity (docs/DESIGN.md §7).
    static func systemSymbol(for descriptor: WebAppDescriptor) -> String {
        "globe"
    }

    public var preferredContentHeight: CGFloat { 400.0 }
    public var preferredIslandWidth: CGFloat? { 740.0 }

    /// Never a fabricated count.
    ///
    /// The old Messenger badge parsed `(3) Alice: hi` out of the page title, which is
    /// page-controlled content — a URL the user typed could display an invented
    /// unread count. Unread presence is carried by the ear and the right-ear icon
    /// instead.
    public var tabBadge: String? { nil }

    public var defaultSoundProfile: IslandPluginSoundProfile {
        IslandPluginSoundProfile(isEnabled: true, volume: 0.9, alertCue: .ping, interactionCue: .pop)
    }

    // MARK: - Gateway token
    //
    // Per-app storage for the OpenClaw gateway token, keyed by the descriptor id so
    // that retargeting the URL keeps the saved token. Lives on the plugin rather
    // than the descriptor because the token is a per-install user setting, not
    // part of the persisted descriptor list. Empty input removes the key so
    // "unset" is a single observable state rather than a meaningless empty
    // string sitting in defaults (see issue #2 / #3 for the slice context).

    /// Returns the `UserDefaults` key the gateway token is stored under for the
    /// given descriptor. Deterministic and pure so tests can assert it without
    /// touching `UserDefaults`.
    public static func tokenDefaultsKey(for descriptor: WebAppDescriptor) -> String {
        "webAppGatewayToken.\(descriptor.id)"
    }

    /// Persists `token` against this plugin's descriptor id. Empty input removes
    /// the key so "unset" is a single observable state.
    public func setGatewayToken(_ token: String) {
        let key = Self.tokenDefaultsKey(for: descriptor)
        if token.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(token, forKey: key)
        }
    }

    /// Returns the gateway token stored for the given descriptor, or `nil` when
    /// unset. Reads through `UserDefaults` so the call site does not need the
    /// owning plugin instance.
    public func gatewayToken(for descriptor: WebAppDescriptor) -> String? {
        defaults.string(forKey: Self.tokenDefaultsKey(for: descriptor))
    }

    // MARK: - Notifications

    /// Alerts only on a real `new Notification()` from the page.
    ///
    /// The HTML5 bridge stays, because a site asking permission and then firing a
    /// notification is the genuine article. The page-title heuristic is gone: it
    /// turned ordinary page text into a native macOS banner, and a URL the user
    /// typed could therefore display any text it liked in a banner that looked
    /// like it came from the island (docs/DESIGN.md §6/§7).
    ///
    /// That removal cost the seeded Messenger app its alerts, because Messenger
    /// does not call `new Notification()` for chats — it signals unread state by
    /// changing the document title. This is a deliberate, accepted trade: the
    /// user chose `user_initiated_only`, so a banner is only ever the result of
    /// the site explicitly asking to show one. The trade is that the seed is
    /// largely silent in practice, and `displayNotice` is what an alert says
    /// instead of echoing the page.
    private func handleNotification(title: String, body: String, iconURL: String?) {
        guard isEnabled else { return }
        let notice = Self.displayNotice(from: title, appName: name)
        PluginNotificationManager.shared.post(
            pluginId: id,
            tab: .plugin(id: id),
            title: notice.title,
            body: notice.body,
            subtitle: nil,
            iconURL: iconURL.flatMap { URL(string: $0) },
            soundEnabled: true
        )
    }

    /// What an alert is allowed to say.
    ///
    /// A page-authored `title` and `body` are attacker-controlled: the site chose
    /// every character. Displaying them in a banner that appears to come from the
    /// island lends them the app's identity, so neither string is rendered.
    ///
    /// The alert reports *that* the app signalled, and nothing about *what* it
    /// said. The app name is safe because it is the user's own label, not the
    /// page's.
    ///
    /// Pure, so the policy is asserted in tests rather than trusted (AGENTS.md §3).
    static func displayNotice(from rawTitle: String, appName: String) -> (title: String, body: String) {
        let label = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = label.isEmpty ? "Web App" : label
        return (name, "New notification")
    }

    // MARK: - Lifecycle

    public func onRegister() {
        // Fetched from the plugin's own lifecycle hook rather than from
        // `PluginManager.register`, so the manager never needs to know this plugin
        // type and the fetch stays attached to the object that has a URL.
        FaviconFetcher.fetchIfAbsent(for: descriptor, into: PluginIconManager.shared)
    }

    public func onEnable() { PluginManager.shared.notifyPluginStateChanged() }
    public func onDisable() {
        webController.closeSession()
        PluginManager.shared.notifyPluginStateChanged()
    }

    // MARK: - View Providers

    @ViewBuilder
    public func makeContentView() -> AnyView {
        AnyView(WebAppContentView(plugin: self))
    }

    /// Left-ear items for a live alert: the app's glyph plus the sender's name.
    ///
    /// Text is permitted on the left ear, and the sender is the one piece of
    /// information that makes an alert actionable, so the count is not needed.
    public func compactItems() -> [CompactEarItem] {
        guard let live = PluginNotificationManager.shared.activeNotification,
              live.pluginId == id else { return [] }

        return [CompactEarItem(
            id: "webapp-\(live.id.uuidString)",
            symbol: icon,
            image: PluginIconManager.shared.icon(for: id),
            text: live.title,
            tint: .white
        )]
    }

    public func compactStatusToken() -> RightEarToken? {
        guard let live = PluginNotificationManager.shared.activeNotification,
              live.pluginId == id else { return nil }
        return .notificationIcon(systemName: icon)
    }

    public func makeSettingsView() -> AnyView? {
        AnyView(WebAppSettingsCard(plugin: self))
    }
}

