import Foundation
import SwiftUI
import Combine
import ServiceManagement

public enum NotchStyle: String, CaseIterable, Identifiable, Sendable {
    case auto = "Auto Detect"
    case notch = "Attach to Notch / Top"
    case floating = "Floating Pill"
    
    public var id: String { rawValue }
}

public enum ExpandTrigger: String, CaseIterable, Identifiable {
    case hoverAndClick = "Hover & Click"
    case clickOnly = "Click Only"
    
    public var id: String { rawValue }
}

public enum IslandTheme: String, CaseIterable, Identifiable {
    case liquidGlass = "Liquid Glass"
    case dark        = "Dark"
    case light       = "Light"

    public var id: String { rawValue }
}

public enum ClosedNotchStyle: String, CaseIterable, Identifiable {
    case defaultStyle = "Default"
    
    public var id: String { rawValue }

    public init?(rawValue: String) {
        switch rawValue {
        case "Default", "Option 1 (Default)", "Option 1":
            self = .defaultStyle
        default:
            return nil
        }
    }
}

/// Opened-island shell style.
///
/// The app now ships a single opened shell (`FullHubExpandedView`, the "Default"
/// layout). The enum is deliberately kept as a one-case `CaseIterable` type rather
/// than deleted so that:
/// - the persisted `openedIslandStyle` preference key and its accessor remain valid;
/// - a future shell can be added as a new case without a settings migration;
/// - any Preferences gallery driven by `allCases` keeps working automatically.
///
/// Legacy values ("Bottom Deck", "Compact HUD", "Floating Cards", "Command Center")
/// from earlier builds are still recognised by `init(rawValue:)` and coerced to
/// `.defaultStyle`, so upgrading users with a stale saved preference are not reset
/// to a blank value or left with an unparsable setting.
public enum OpenedIslandStyle: String, CaseIterable, Identifiable {
    case defaultStyle = "Default"

    public var id: String { rawValue }

    /// Short marketing name shown as a badge in the Settings picker.
    public var badgeText: String {
        switch self {
        case .defaultStyle: return "Full Hub"
        }
    }

    /// One-line summary of the shell's layout, shown under its name in Settings.
    public var styleDescription: String {
        switch self {
        case .defaultStyle:
            return "Full multi-tab workspace with persistent header HUD, fluid sliding tab bar, and tool views."
        }
    }

    public init?(rawValue: String) {
        switch rawValue {
        case "Default", "Option 1 (Default)", "Option 1":
            self = .defaultStyle
        // Removed shells: fall back to Default rather than failing to parse.
        case "Bottom Deck", "Compact HUD", "Floating Cards", "Command Center":
            self = .defaultStyle
        default:
            return nil
        }
    }
}

public enum SoundScheme: String, CaseIterable, Identifiable, Sendable {
    case classic = "macOS Classic"
    case modern = "Modern Clicks"
    case subtle = "Subtle / Soft"
    
    public var id: String { rawValue }
}

public enum TimerAlertCadence: String, CaseIterable, Identifiable {
    case rapid = "Rapid (0.65s)"
    case balanced = "Balanced (1.0s)"
    case relaxed = "Relaxed (1.5s)"
    
    public var id: String { rawValue }
    
    public var interval: TimeInterval {
        switch self {
        case .rapid: return 0.65
        case .balanced: return 1.0
        case .relaxed: return 1.5
        }
    }
    
    public var repeatCount: Int {
        switch self {
        case .rapid: return 6
        case .balanced: return 4
        case .relaxed: return 3
        }
    }
}

public enum DropShelfCardStyle: String, CaseIterable, Identifiable {
    case square = "Square Cards"
    case compact = "Compact Strip"
    
    public var id: String { rawValue }
}

public class SettingsManager: ObservableObject {
    public static let shared = SettingsManager()

    private let defaults = UserDefaults.standard

    /// Tokens for the block-based distributed-notification observers installed in
    /// `init`. Held so `deinit` can unregister them.
    private var observationTokens: [any NSObjectProtocol] = []
    
    @Published public var dropShelfCardStyle: DropShelfCardStyle {
        didSet { defaults.set(dropShelfCardStyle.rawValue, forKey: "dropShelfCardStyle") }
    }
    
    @Published public var notchStyle: NotchStyle {
        didSet { defaults.set(notchStyle.rawValue, forKey: "notchStyle") }
    }
    
    @Published public var expandTrigger: ExpandTrigger {
        didSet { defaults.set(expandTrigger.rawValue, forKey: "expandTrigger") }
    }
    
    @Published public var islandTheme: IslandTheme {
        didSet { defaults.set(islandTheme.rawValue, forKey: "islandTheme") }
    }

    @Published public var hideClosedIsland: Bool {
        didSet { defaults.set(hideClosedIsland, forKey: "hideClosedIsland") }
    }

    @Published public var closedNotchStyle: ClosedNotchStyle {
        didSet { defaults.set(closedNotchStyle.rawValue, forKey: "closedNotchStyle") }
    }

    @Published public var openedIslandStyle: OpenedIslandStyle {
        didSet { defaults.set(openedIslandStyle.rawValue, forKey: "openedIslandStyle") }
    }

    @Published public var expansionAnimation: ExpansionAnimationStyle {
        didSet { defaults.set(expansionAnimation.rawValue, forKey: "expansionAnimation") }
    }

    @Published public var animationSpeedMultiplier: Double {
        didSet { defaults.set(animationSpeedMultiplier, forKey: "animationSpeedMultiplier") }
    }

    /// Raw values of tabs the user wants hidden from the tab bar.
    @Published public var hiddenTabs: Set<String> {
        didSet {
            defaults.set(Array(hiddenTabs), forKey: "hiddenTabs")
        }
    }

    /// Returns true when the given tab should appear in the tab bar.
    public func isTabVisible(_ tab: IslandTab) -> Bool {
        !resolvedHiddenTabs.contains(IslandTab.migrateLegacyTabID(tab.rawValue))
    }

    /// Rewrites a persisted tab id through `IslandTab.migrateLegacyTabID`.
    ///
    /// Reading a raw id is the only point where a stored string becomes a live tab,
    /// so migrating there covers `customTabOrder` and `hiddenTabs` together. Doing
    /// it in the accessors rather than as a one-off migration at launch means a tab
    /// id that gains a mapping later is fixed for existing users too, with no second
    /// migration path to forget.
    private static func migratedTabID(_ raw: String) -> String {
        IslandTab.migrateLegacyTabID(raw)
    }

    /// The user's tab order, with any legacy ids rewritten to current ones.
    public var resolvedCustomTabOrder: [String] {
        customTabOrder.map(Self.migratedTabID)
    }

    /// The user's hidden set, with any legacy ids rewritten to current ones.
    public var resolvedHiddenTabs: Set<String> {
        Set(hiddenTabs.map(Self.migratedTabID))
    }

    /// Raw values of tabs specifying their custom display order.
    @Published public var customTabOrder: [String] {
        didSet {
            defaults.set(customTabOrder, forKey: "customTabOrder")
        }
    }
    
    // MARK: - Per-Plugin Sound Overrides
    
    /// User overrides of each plugin's `defaultSoundProfile`, keyed by plugin id.
    /// Only stored entries (i.e. ones the user actually customized) live here;
    /// unstored ids fall back to the plugin's declared defaults, so shipping a new
    /// plugin with a new default cue never requires a migration.
    @Published public var pluginSoundOverrides: [String: IslandPluginSoundProfile] {
        didSet {
            guard let data = try? JSONEncoder().encode(pluginSoundOverrides) else { return }
            defaults.set(data, forKey: "pluginSoundOverrides")
        }
    }
    
    /// Effective audio configuration for a plugin: the user override if one exists,
    /// otherwise the plugin's declared `defaultSoundProfile`.
    public func soundProfile(forPlugin id: String) -> IslandPluginSoundProfile {
        if let override = pluginSoundOverrides[id] { return override }
        return PluginManager.shared.plugin(for: id)?.defaultSoundProfile ?? .standard
    }
    
    /// Writes a partial change into a plugin's profile, seeding it from the plugin's
    /// defaults on first write so a brand-new plugin is immediately customizable.
    public func updatePluginSound(_ id: String, _ mutate: (inout IslandPluginSoundProfile) -> Void) {
        var profile = soundProfile(forPlugin: id)
        mutate(&profile)
        var next = pluginSoundOverrides
        next[id] = profile
        pluginSoundOverrides = next
    }
    
    /// Clears a plugin's override so it inherits its declared defaults again.
    public func resetPluginSound(_ id: String) {
        var next = pluginSoundOverrides
        next.removeValue(forKey: id)
        pluginSoundOverrides = next
    }

    // MARK: - Per-Plugin Island Size Overrides

    /// User-chosen island sizes, keyed by plugin id.
    ///
    /// Stored **sparsely**, for the same reason as `pluginSoundOverrides`: only
    /// plugins the user actually resized have an entry, so shipping a new plugin
    /// — or changing a plugin's declared default — needs no migration. A plugin
    /// with no entry resolves to whatever it declares.
    ///
    /// Publication is **debounced**, and this is load-bearing rather than a nicety.
    /// A resize drag calls `setIslandSizeOverride` on every pointer frame. Writing
    /// through to `UserDefaults` synchronously on the main thread at 60–120Hz — a
    /// `JSONEncoder` allocation plus a `defaults.set` per frame — put that whole
    /// cost on the same thread that has to lay out and draw the island, and the
    /// island visibly trailed the pointer, the further edge lagging worst because
    /// every resize also invalidates the layout of everything inside it.
    ///
    /// A drag's *intermediate* values are throwaway: the only one that matters is
    /// the last, which `endResize` flushes synchronously. So the live value is
    /// published immediately (drawing must not wait on the timer) while only the
    /// *write* is deferred, and `flush` is what makes the final value durable
    /// before the process can exit.
    @Published public var islandSizeOverrides: [String: IslandSize] {
        didSet {
            schedulePersistIslandSizeOverrides()
        }
    }

    /// Timer backing the debounced size write. Owned here so it can be cancelled.
    private var islandSizePersistWorkItem: DispatchWorkItem?

    /// How long the size write waits for the drag to go quiet.
    ///
    /// Long enough to collapse a whole drag into a single write on a fast flick,
    /// short enough that a crash in that window costs at most the last few
    /// frames of a gesture — and those are never the value the user meant to keep,
    /// because the meaningful one is flushed on drag end anyway.
    private static let islandSizePersistDelay: TimeInterval = 0.35

    /// Queues the debounced `UserDefaults` write for the current sizes.
    private func schedulePersistIslandSizeOverrides() {
        islandSizePersistWorkItem?.cancel()
        let snapshot = islandSizeOverrides
        let work = DispatchWorkItem { [weak self] in
            self?.islandSizePersistWorkItem = nil
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            self?.defaults.set(data, forKey: "islandSizeOverrides")
        }
        islandSizePersistWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.islandSizePersistDelay, execute: work)
    }

    /// Writes any pending debounced size immediately, on the calling thread.
    ///
    /// Called when a resize drag ends, so the size the user actually chose is on
    /// disk before anything else can happen — including the app being quit, where
    /// a still-queued write would simply be lost.
    public func flushIslandSizeOverride() {
        guard let work = islandSizePersistWorkItem else { return }
        work.cancel()
        islandSizePersistWorkItem = nil
        guard let data = try? JSONEncoder().encode(islandSizeOverrides) else { return }
        defaults.set(data, forKey: "islandSizeOverrides")
    }

    /// The stored size for a plugin, or `nil` when the user has never resized it.
    public func islandSizeOverride(for id: String) -> IslandSize? {
        islandSizeOverrides[id]
    }

    /// Stores the size a resize drag produced.
    ///
    /// An unusable size is never stored: a `NaN` that reached `UserDefaults` would
    /// outlive the session, and the resolution path would have to distrust it on
    /// every launch. Refusing at the door is cheaper than defending downstream.
    public func setIslandSizeOverride(_ size: IslandSize, for id: String) {
        guard IslandSize.isUsable(size) else { return }
        var next = islandSizeOverrides
        next[id] = IslandSize.clamp(size)
        islandSizeOverrides = next
    }

    /// Drops a plugin's stored size so it falls back to its declared default.
    ///
    /// This is also the escape hatch: a user who has dragged the island into an
    /// unusable size can get back to a working one without editing preferences.
    public func clearIslandSizeOverride(for id: String) {
        guard islandSizeOverrides[id] != nil else { return }
        var next = islandSizeOverrides
        next.removeValue(forKey: id)
        islandSizeOverrides = next
    }

    /// Orders the provided array of tabs according to customTabOrder.
    /// Unlisted tabs (e.g. newly loaded plugins) are cleanly appended at the end.
    public func orderedTabs(from tabs: [IslandTab]) -> [IslandTab] {
        let order = resolvedCustomTabOrder
        guard !order.isEmpty else { return tabs }

        var tabMap: [String: IslandTab] = [:]
        for tab in tabs {
            tabMap[IslandTab.migrateLegacyTabID(tab.rawValue)] = tab
        }

        var result: [IslandTab] = []
        var consumed = Set<String>()

        for id in order {
            if let tab = tabMap[id] {
                result.append(tab)
                consumed.insert(id)
            }
        }

        for tab in tabs {
            if !consumed.contains(IslandTab.migrateLegacyTabID(tab.rawValue)) {
                result.append(tab)
            }
        }

        return result
    }

    /// Moves a tab up (towards index 0) in the custom tab order.
    public func moveTabUp(_ tab: IslandTab) {
        let current = IslandTab.allCases
        guard let index = current.firstIndex(of: tab), index > 0 else { return }
        
        var order = current.map(\.rawValue)
        order.swapAt(index, index - 1)
        self.customTabOrder = order
    }

    /// Moves a tab down (towards the end) in the custom tab order.
    public func moveTabDown(_ tab: IslandTab) {
        let current = IslandTab.allCases
        guard let index = current.firstIndex(of: tab), index < current.count - 1 else { return }
        
        var order = current.map(\.rawValue)
        order.swapAt(index, index + 1)
        self.customTabOrder = order
    }

    /// Moves a tab directly to the position of another target tab in the custom tab order.
    public func moveTab(_ tab: IslandTab, toPositionOf targetTab: IslandTab) {
        guard tab != targetTab else { return }
        var currentOrder = customTabOrder.isEmpty ? IslandTab.allCases.map(\.rawValue) : customTabOrder
        
        let allIds = IslandTab.allCases.map(\.rawValue)
        for id in allIds where !currentOrder.contains(id) {
            currentOrder.append(id)
        }
        
        guard let fromIndex = currentOrder.firstIndex(of: tab.rawValue),
              let targetIndex = currentOrder.firstIndex(of: targetTab.rawValue) else { return }
        
        currentOrder.remove(at: fromIndex)
        guard let newTargetIndex = currentOrder.firstIndex(of: targetTab.rawValue) else { return }
        
        let insertionIndex = (fromIndex < targetIndex) ? newTargetIndex + 1 : newTargetIndex
        currentOrder.insert(tab.rawValue, at: insertionIndex)
        self.customTabOrder = currentOrder
    }

    /// Resets the tab order to the default built-in order.
    public func resetTabOrder() {
        self.customTabOrder = []
    }
    
    // MARK: - Sound Settings
    @Published public var soundEffectsEnabled: Bool {
        didSet { defaults.set(soundEffectsEnabled, forKey: "soundEffectsEnabled") }
    }
    
    @Published public var soundVolume: Double {
        didSet { defaults.set(soundVolume, forKey: "soundVolume") }
    }
    
    @Published public var soundScheme: SoundScheme {
        didSet { defaults.set(soundScheme.rawValue, forKey: "soundScheme") }
    }
    
    @Published public var soundOnExpand: Bool {
        didSet { defaults.set(soundOnExpand, forKey: "soundOnExpand") }
    }
    
    @Published public var soundOnCollapse: Bool {
        didSet { defaults.set(soundOnCollapse, forKey: "soundOnCollapse") }
    }
    
    @Published public var soundOnTabSwitch: Bool {
        didSet { defaults.set(soundOnTabSwitch, forKey: "soundOnTabSwitch") }
    }
    
    @Published public var soundOnDrop: Bool {
        didSet { defaults.set(soundOnDrop, forKey: "soundOnDrop") }
    }
    
    @Published public var soundOnTimer: Bool {
        didSet { defaults.set(soundOnTimer, forKey: "soundOnTimer") }
    }
    
    @Published public var timerAlertCadence: TimerAlertCadence {
        didSet { defaults.set(timerAlertCadence.rawValue, forKey: "timerAlertCadence") }
    }
    
    // MARK: - General & Geometry Settings
    @Published public var showMenuBarIcon: Bool {
        didSet {
            defaults.set(showMenuBarIcon, forKey: "showMenuBarIcon")
            AppDelegate.shared?.updateStatusItemVisibility(showMenuBarIcon)
        }
    }
    
    @Published public var hoverDelay: Double {
        didSet { defaults.set(hoverDelay, forKey: "hoverDelay") }
    }
    
    @Published public var customWidthOffset: Double {
        didSet { defaults.set(customWidthOffset, forKey: "customWidthOffset") }
    }
    
    @Published public var customYOffset: Double {
        didSet { defaults.set(customYOffset, forKey: "customYOffset") }
    }
    
    @Published public var liveActivityCompact: Bool {
        didSet { defaults.set(liveActivityCompact, forKey: "liveActivityCompact") }
    }
    
    // MARK: - Open / Launch at Login
    @Published public var launchAtLogin: Bool = false
    
    private init() {
        let savedStyle = defaults.string(forKey: "notchStyle").flatMap(NotchStyle.init) ?? .auto
        let savedTrigger = defaults.string(forKey: "expandTrigger").flatMap(ExpandTrigger.init) ?? .hoverAndClick
        let savedTheme = defaults.string(forKey: "islandTheme").flatMap(IslandTheme.init) ?? .liquidGlass
        let savedClosedStyle = defaults.string(forKey: "closedNotchStyle").flatMap(ClosedNotchStyle.init) ?? .defaultStyle
        let savedOpenedStyle = defaults.string(forKey: "openedIslandStyle").flatMap(OpenedIslandStyle.init) ?? .defaultStyle
        let savedAnim = defaults.string(forKey: "expansionAnimation").flatMap(ExpansionAnimationStyle.init) ?? .fluidApple
        let savedSpeed = defaults.object(forKey: "animationSpeedMultiplier") as? Double ?? 1.0
        let savedScheme = defaults.string(forKey: "soundScheme").flatMap(SoundScheme.init) ?? .classic
        let savedCardStyle = defaults.string(forKey: "dropShelfCardStyle").flatMap(DropShelfCardStyle.init) ?? .square

        self.dropShelfCardStyle = savedCardStyle
        self.notchStyle = savedStyle
        self.expandTrigger = savedTrigger
        self.islandTheme = savedTheme
        self.hideClosedIsland = defaults.bool(forKey: "hideClosedIsland")
        self.closedNotchStyle = savedClosedStyle
        self.openedIslandStyle = savedOpenedStyle
        self.expansionAnimation = savedAnim
        self.animationSpeedMultiplier = savedSpeed
        self.soundScheme = savedScheme

        // Restore hidden tabs (stored as array of raw-value strings)
        let savedHidden = defaults.stringArray(forKey: "hiddenTabs") ?? []
        self.hiddenTabs = Set(savedHidden)

        // Restore custom tab ordering
        let savedCustomOrder = defaults.stringArray(forKey: "customTabOrder") ?? []
        self.customTabOrder = savedCustomOrder
        
        if let soundData = defaults.data(forKey: "pluginSoundOverrides"),
           let decoded = try? JSONDecoder().decode([String: IslandPluginSoundProfile].self, from: soundData) {
            self.pluginSoundOverrides = decoded
        } else {
            self.pluginSoundOverrides = [:]
        }

        if let sizeData = defaults.data(forKey: "islandSizeOverrides"),
           let decoded = try? JSONDecoder().decode([String: IslandSize].self, from: sizeData) {
            // Discard any stored size that is not usable, in case a hand-edited
            // preferences file or a future regression has left a corrupt entry
            // behind. Otherwise the resolution path would have to defend on
            // every read, which is the wrong layer.
            self.islandSizeOverrides = decoded.filter { IslandSize.isUsable($0.value) }
        } else {
            self.islandSizeOverrides = [:]
        }
        
        self.soundEffectsEnabled = defaults.object(forKey: "soundEffectsEnabled") as? Bool ?? true
        self.soundVolume = defaults.object(forKey: "soundVolume") as? Double ?? 0.75
        self.soundOnExpand = defaults.object(forKey: "soundOnExpand") as? Bool ?? true
        self.soundOnCollapse = defaults.object(forKey: "soundOnCollapse") as? Bool ?? true
        self.soundOnTabSwitch = defaults.object(forKey: "soundOnTabSwitch") as? Bool ?? true
        self.soundOnDrop = defaults.object(forKey: "soundOnDrop") as? Bool ?? true
        self.soundOnTimer = defaults.object(forKey: "soundOnTimer") as? Bool ?? true
        let savedCadence = defaults.string(forKey: "timerAlertCadence").flatMap(TimerAlertCadence.init) ?? .rapid
        self.timerAlertCadence = savedCadence
        
        self.showMenuBarIcon = defaults.object(forKey: "showMenuBarIcon") as? Bool ?? true
        self.hoverDelay = defaults.object(forKey: "hoverDelay") as? Double ?? 0.05
        self.customWidthOffset = defaults.object(forKey: "customWidthOffset") as? Double ?? 0.0
        self.customYOffset = defaults.object(forKey: "customYOffset") as? Double ?? 0.0
        self.liveActivityCompact = defaults.object(forKey: "liveActivityCompact") as? Bool ?? true
        
        var isEnabled = defaults.bool(forKey: "launchAtLogin")
        if #available(macOS 13.0, *) {
            if SMAppService.mainApp.status == .enabled {
                isEnabled = true
            }
        }
        self.launchAtLogin = isEnabled

        // See `DistributedObservationTokens`: the block-based registration API
        // returns a token that must be given back to `removeObserver`. The tokens
        // are held so `deinit` can release them.
        observationTokens = DistributedObservationTokens.observe([
            "com.dynamicisland.setOpenedIslandStyle": { [weak self] note in
                if let styleStr = note.object as? String,
                   let style = OpenedIslandStyle(rawValue: styleStr) {
                    self?.openedIslandStyle = style
                }
            },
            "com.dynamicisland.reorderTabs": { [weak self] note in
                if let orderStr = note.object as? String {
                    let ids = orderStr.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    if !ids.isEmpty {
                        self?.customTabOrder = ids
                    }
                }
            },
            "com.dynamicisland.resetTabOrder": { [weak self] _ in
                self?.resetTabOrder()
            },
        ])
    }

    deinit {
        DistributedObservationTokens.remove(observationTokens)
    }
    
    public func setLaunchAtLogin(_ enable: Bool) {
        self.launchAtLogin = enable
        defaults.set(enable, forKey: "launchAtLogin")
        
        // 1. Modern macOS 13+ ServiceManagement SMAppService
        if #available(macOS 13.0, *) {
            do {
                if enable {
                    if SMAppService.mainApp.status != .enabled {
                        try SMAppService.mainApp.register()
                    }
                } else {
                    if SMAppService.mainApp.status == .enabled {
                        try SMAppService.mainApp.unregister()
                    }
                }
            } catch {
                print("SMAppService register note: \(error)")
            }
        }
        
        // 2. Synchronize with macOS System Events login items in background
        let bundlePath = Bundle.main.bundlePath
        let appName = (Bundle.main.infoDictionary?["CFBundleName"] as? String) ?? "DynamicIsland"
        
        DispatchQueue.global(qos: .utility).async {
            let script: String
            if enable {
                script = "tell application \"System Events\" to make login item at end with properties {path:\"\(bundlePath)\", hidden:false, name:\"\(appName)\"}"
            } else {
                script = "tell application \"System Events\" to delete (every login item whose name is \"\(appName)\")"
            }
            if let appleScript = NSAppleScript(source: script) {
                var err: NSDictionary?
                appleScript.executeAndReturnError(&err)
            }
        }
    }
    
    public func refreshLaunchAtLoginStatus() {
        if #available(macOS 13.0, *) {
            if SMAppService.mainApp.status == .enabled {
                self.launchAtLogin = true
                return
            }
        }
        self.launchAtLogin = defaults.bool(forKey: "launchAtLogin")
    }
}
