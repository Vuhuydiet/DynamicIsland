import AppKit
import SwiftUI
import UserNotifications

public class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    public static var shared: AppDelegate!
    public var statusItem: NSStatusItem?
    
    public override init() {
        super.init()
        AppDelegate.shared = self
    }
    
    public func applicationDidFinishLaunching(_ notification: Notification) {
        // Run as accessory app (no dock icon, sits in menu bar & floating island)
        NSApp.setActivationPolicy(.accessory)

        // Install the main menu FIRST. AppKit routes ⌘C / ⌘V / ⌘Z through
        // `NSMenu.performKeyEquivalent(_:)` rather than delivering them to views as
        // key events, and this bundle has no `NSMainNibFile`, so without this the
        // main menu is nil for the entire process lifetime and those shortcuts are
        // dead everywhere — including plugin tabs. See `IslandFocusController`.
        IslandFocusController.shared.installMainMenu()
        
        // Initialize plugins and app integrations
        PluginManager.shared.setup()
        
        // Become the UNUserNotificationCenter delegate so banners show while app is active
        UNUserNotificationCenter.current().delegate = self
        
        // Initialize plugin notifications coordinator
        _ = PluginNotificationManager.shared
        
        // Initialize window and notch detector
        _ = NotchDetector.shared
        WindowController.shared.setup()
        
        // Initialize timer manager (triggers notification permission request)
        _ = TimerManager.shared
        
        // Initialize settings controller to observe notifications
        _ = SettingsWindowController.shared
        
        // Initialize media manager to begin observing system playback
        _ = MediaManager.shared
        
        // Setup menu bar extra
        setupStatusItem()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        for plugin in WebAppRegistry.shared.plugins {
            plugin.webController.closeSession()
        }
        NativeWebEngine.shutdown()
    }
    
    // MARK: - UNUserNotificationCenterDelegate
    
    /// Show notification banners even when the app is in the foreground.
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .badge])
    }
    
    /// Handle notification tap – expand island to target plugin or timer.
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        DispatchQueue.main.async {
            // `IslandTab(rawValue:)` applies `migrateLegacyTabID` itself, so the
            // legacy `"Messenger"` id in a delivered notification resolves here
            // exactly as it does for a persisted tab order. Migrating before
            // constructing the case would be a second copy of the same map, and
            // the one that a future legacy id silently skips.
            if let pluginId = (userInfo["tab"] ?? userInfo["pluginId"]) as? String,
               let tab = IslandTab(rawValue: pluginId) {
                PluginNotificationManager.shared.open(tab: tab, itemID: userInfo["itemID"] as? String)
            } else {
                AppState.shared.expand(tab: .timer)
            }
        }
        completionHandler()
    }
    
    // MARK: - Status Item
    
    public func updateStatusItemVisibility(_ isVisible: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if isVisible {
                if self.statusItem == nil {
                    self.setupStatusItem()
                }
            } else {
                if let item = self.statusItem {
                    NSStatusBar.system.removeStatusItem(item)
                    self.statusItem = nil
                }
            }
        }
    }
    
    public func setupStatusItem() {
        guard SettingsManager.shared.showMenuBarIcon else { return }
        
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem?.button {
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            button.image = NSImage(systemSymbolName: "capsule.portrait.fill", accessibilityDescription: "Dynamic Island")?
                .withSymbolConfiguration(config)
            button.imagePosition = .imageOnly
        }
        
        let menu = NSMenu()
        
        let settingsItem = NSMenuItem(title: "Preferences...", action: #selector(openPreferences), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        
        let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin(_:)), keyEquivalent: "")
        loginItem.state = SettingsManager.shared.launchAtLogin ? .on : .off
        loginItem.target = self
        menu.addItem(loginItem)
        
        menu.addItem(NSMenuItem.separator())
        
        let quitItem = NSMenuItem(title: "Quit Dynamic Island", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        
        menu.delegate = self
        statusItem?.menu = menu
    }
    
    @objc public func toggleIsland() {
        AppState.shared.toggleExpand()
    }
    
    @objc public func openSpecificTab(_ sender: NSMenuItem) {
        if let tab = sender.representedObject as? IslandTab {
            AppState.shared.expand(tab: tab)
        }
    }
    
    @objc public func openPreferences() {
        SettingsWindowController.shared.show()
    }
    
    @objc public func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        let newState = !SettingsManager.shared.launchAtLogin
        SettingsManager.shared.setLaunchAtLogin(newState)
        sender.state = newState ? .on : .off
    }
    
    public func menuWillOpen(_ menu: NSMenu) {
        if let loginItem = menu.item(withTitle: "Launch at Login") {
            loginItem.state = SettingsManager.shared.launchAtLogin ? .on : .off
        }
    }

    @objc public func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
