import AppKit
import Combine
import SwiftUI

/// The straight edge of the island ends inside its curved top flare.
private struct SidePanelLayout {
    static let defaultHeight: CGFloat = 500
    static let minimumHeight: CGFloat = 260
    let screen: CGRect
    let flare: CGFloat
    let gap: CGFloat = 4
    let minimumWidth: CGFloat = 300

    var islandWidthLimit: CGFloat {
        screen.width - 2 * (minimumWidth + gap - flare)
    }

    func frame(beside islandWidth: CGFloat, height preferredHeight: CGFloat) -> CGRect? {
        let x = screen.midX + islandWidth / 2 - flare + gap
        let width = screen.maxX - x
        let height = min(screen.height, max(Self.minimumHeight, preferredHeight))
        guard width >= minimumWidth else { return nil }
        return CGRect(x: x, y: screen.maxY - height, width: width, height: height)
    }
}

@MainActor
final class OrcaSidePanel: ObservableObject {
    static let shared = OrcaSidePanel()
    static let gripHeight: CGFloat = 16
    private static let heightKey = "orcaSidePanelHeight"
    private var preferredHeight: CGFloat
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: "orcaSidePanelEnabled")
    private var panel: Panel?
    private var observations = Set<AnyCancellable>()

    private final class ChatHost: NSHostingView<OrcaChatView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            super.resetCursorRects()
            let y = isFlipped ? bounds.maxY - gripHeight : bounds.minY
            addCursorRect(NSRect(x: bounds.minX, y: y, width: bounds.width, height: gripHeight),
                          cursor: .resizeUpDown)
        }
    }

    private final class Panel: DynamicIslandPanel, IslandAttachment {
        private var dragStart: (screenY: CGFloat, height: CGFloat)?
        var isResizingHeight: Bool { dragStart != nil }

        override func sendEvent(_ event: NSEvent) {
            if event.type == .leftMouseDown {
                IslandFocusController.shared.islandDidReceiveClick(in: self)
                if event.locationInWindow.y < gripHeight {
                    if event.clickCount == 2 {
                        OrcaSidePanel.shared.resetHeight()
                    } else {
                        dragStart = (convertPoint(toScreen: event.locationInWindow).y, frame.height)
                    }
                    return
                }
            }
            if let start = dragStart, event.type == .leftMouseDragged || event.type == .leftMouseUp {
                // The window origin moves during the drag, so use screen coordinates throughout.
                let y = convertPoint(toScreen: event.locationInWindow).y
                OrcaSidePanel.shared.resize(to: start.height + start.screenY - y)
                if event.type == .leftMouseUp {
                    dragStart = nil
                    if frame.height != start.height { OrcaSidePanel.shared.saveHeight() }
                }
                return
            }
            super.sendEvent(event)
        }
    }

    private init() {
        let saved = UserDefaults.standard.double(forKey: Self.heightKey)
        preferredHeight = saved.isFinite && saved > 0 ? saved : SidePanelLayout.defaultHeight
        if enabled { observeIsland() }
    }

    private func resize(to height: CGFloat) {
        guard let panel, let layout,
              let frame = layout.frame(beside: AppState.shared.expandedWidth, height: height),
              panel.frame != frame else { return }
        panel.setFrame(frame, display: true)
    }

    private func saveHeight() {
        guard let panel else { return }
        preferredHeight = panel.frame.height
        UserDefaults.standard.set(preferredHeight, forKey: Self.heightKey)
    }

    private func resetHeight() {
        preferredHeight = SidePanelLayout.defaultHeight
        UserDefaults.standard.removeObject(forKey: Self.heightKey)
        sync()
    }

    private var companionTab: IslandTab? {
        let tabs = IslandTab.allCases.filter {
            $0 != OrcaPlugin.tab && SettingsManager.shared.isTabVisible($0)
        }
        // Avoid waking a web engine just to fill the island.
        return tabs.first { IslandTab.builtInTabs.contains($0) } ?? tabs.first
    }

    private var layout: SidePanelLayout? {
        guard let screen = WindowController.shared.panel?.screen else { return nil }
        let flare = NotchDetector.shared.isNotchMode ? NotchIslandShape.expandedFlareWidth : 0
        return SidePanelLayout(screen: screen.frame, flare: flare)
    }

    var canEnable: Bool {
        guard let tab = companionTab, let layout else { return false }
        let minimum = IslandTab.builtInTabs.contains(tab) ? AppState.expandedWidth : IslandSize.minWidth
        return layout.islandWidthLimit >= minimum
    }

    func toggle() {
        if enabled {
            disable()
        } else if canEnable, let tab = companionTab {
            enabled = true
            UserDefaults.standard.set(true, forKey: "orcaSidePanelEnabled")
            AppState.shared.expand(tab: tab)
            observeIsland()
            focusChat()
        }
    }

    func disable() {
        enabled = false
        UserDefaults.standard.set(false, forKey: "orcaSidePanelEnabled")
        observations.removeAll()
        hide()
    }

    func dock() {
        disable()
        AppState.shared.expand(tab: OrcaPlugin.tab)
        IslandFocusController.shared.islandDidReceiveClick()
    }

    func openChat() {
        let island = AppState.shared
        if enabled, island.activeTab != OrcaPlugin.tab {
            island.expand()
            sync()
            if panel != nil {
                focusChat()
                return
            }
        }
        island.expand(tab: OrcaPlugin.tab)
    }

    private func focusChat() {
        if let panel { IslandFocusController.shared.islandDidReceiveClick(in: panel) }
    }

    private func observeIsland() {
        let island = AppState.shared
        let settings = SettingsManager.shared
        Publishers.MergeMany([
            island.$activeTab.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            island.$isExpanded.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$islandSizeOverrides.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$notchStyle.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$hiddenTabs.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            PluginManager.shared.$activePlugins.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            NotchDetector.shared.$currentNotch.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
                .map { _ in () }.eraseToAnyPublisher()
        ])
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in self?.sync() }
        .store(in: &observations)
        sync()
    }

    private func sync() {
        let island = AppState.shared
        guard enabled, island.isExpanded, island.activeTab != OrcaPlugin.tab,
              SettingsManager.shared.isTabVisible(OrcaPlugin.tab),
              PluginManager.shared.isPluginEnabled(id: OrcaPlugin.identifier),
              let parent = WindowController.shared.panel, let layout,
              layout.islandWidthLimit >= IslandSize.minWidth else {
            hide()
            return
        }
        if island.attachedPanelWidthLimit != layout.islandWidthLimit {
            island.attachedPanelWidthLimit = layout.islandWidthLimit
        }
        guard let frame = layout.frame(beside: island.expandedWidth, height: preferredHeight) else {
            hide()
            return
        }
        if let panel {
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            return
        }
        let window = Panel(contentRect: frame)
        window.title = "Orca Chat"
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        let host = ChatHost(rootView: OrcaChatView(surface: .side))
        host.sizingOptions = []
        window.contentView = host
        panel = window
        WindowController.shared.attachedPanel = window
        parent.addChildWindow(window, ordered: .above)
        window.orderFrontRegardless()
    }

    private func hide() {
        let island = AppState.shared
        if island.attachedPanelWidthLimit != nil { island.attachedPanelWidthLimit = nil }
        guard let panel else { return }
        WindowController.shared.attachedPanel = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        panel.contentView = nil
        self.panel = nil
        IslandFocusController.shared.resignFocusIfIdle()
    }
}
