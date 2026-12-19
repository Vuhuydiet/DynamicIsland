import AppKit
import SwiftUI

enum OrcaPalette {
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua {
            return NSColor(srgbRed: 0.04, green: 0.30, blue: 0.65, alpha: 1)
        }
        return NSColor(srgbRed: 0.61, green: 0.77, blue: 1, alpha: 1)
    })
}

extension OrcaState {
    var label: String {
        switch self {
        case .working: return "Working"
        case .waiting, .blocked: return "Needs input"
        case .done: return "Done"
        case .unknown: return "Unknown"
        }
    }

    var tint: Color {
        switch self {
        case .working: return OrcaPalette.accent
        case .waiting, .blocked: return .orange
        case .done: return .mint
        case .unknown: return .secondary
        }
    }

    var symbol: String {
        switch self {
        case .working: return "waveform"
        case .waiting, .blocked: return OrcaActivity.needsInput.symbol
        case .done: return OrcaActivity.finished.symbol
        case .unknown: return "circle.dotted"
        }
    }
}

struct OrcaChatView: View {
    let surface: OrcaChatStore.Surface
    @ObservedObject private var store = OrcaChatStore.shared
    @ObservedObject private var sidePanel = OrcaSidePanel.shared
    @ObservedObject private var settings = SettingsManager.shared
    private var side: Bool { surface == .side }
    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: side ? NotchIslandShape.expandedFlareWidth : 16,
                               bottomLeadingRadius: side ? 21 : 16,
                               bottomTrailingRadius: side ? 21 : 16,
                               topTrailingRadius: side ? 0 : 16)
    }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 590
            let showList = store.selectedChat == nil || (wide ? store.showSidebar : store.browsing)
            VStack(spacing: 0) {
                toolbar(wide: wide, showList: showList)
                Divider()
                if let problem = store.problem {
                    disconnected(problem)
                } else if store.loading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if store.chats.isEmpty {
                    disconnected(store.unavailable.isEmpty ? "Start a chat in Orca to see it here." :
                                 "No chats on reachable machines. Unavailable: " + store.unavailable.joined(separator: ", "))
                } else {
                    HStack(spacing: 0) {
                        if showList {
                            OrcaChatSidebar(store: store)
                                .frame(width: wide ? 226 : nil)
                                .transition(.move(edge: .leading).combined(with: .opacity))
                            if wide { Divider() }
                        }
                        if wide || !showList {
                            if let chat = store.selectedChat {
                                OrcaThread(chat: chat, side: side)
                                    .id(chat.id)
                            } else {
                                Text("This chat is unavailable. Choose another chat or refresh the list.")
                                    .foregroundStyle(.secondary)
                                    .padding()
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                    }
                    .clipped()
                }
                if side {
                    Capsule()
                        .fill(.primary.opacity(0.28))
                        .frame(width: 36, height: 3)
                        .frame(maxWidth: .infinity)
                        .frame(height: OrcaSidePanel.gripHeight)
                        .contentShape(Rectangle())
                        .help("Drag to resize chat height · Double-click to reset")
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .tint(OrcaPalette.accent)
            .environment(\.colorScheme, settings.islandTheme == .light ? .light : .dark)
            .background {
                if side {
                    IslandSurface(
                        shape: shape, rim: shape, theme: settings.islandTheme,
                        isExpanded: true, isHovering: AppState.shared.isHovering,
                        material: LiquidGlassBackground(cornerRadius: 0)
                    )
                }
            }
            .clipShape(shape)
        }
        .onAppear { store.present(surface, visible: true) }
        .onDisappear { store.present(surface, visible: false) }
    }

    private func toolbar(wide: Bool, showList: Bool) -> some View {
        HStack(spacing: 6) {
            toolbarButton(showList ? "Hide chats" : "Show chats", "sidebar.left", active: showList) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    if wide { store.showSidebar.toggle() }
                    else { store.browsing.toggle() }
                }
            }
            .disabled(store.selectedChat == nil)

            if let chat = store.selectedChat, store.problem == nil, wide || !showList {
                VStack(alignment: .leading, spacing: 2) {
                    Text(chat.name)
                        .font(.system(size: 13, weight: .semibold))
                        .help(chat.name)
                    HStack(spacing: 5) {
                        if wide || chat.environment != .local {
                            Text(chat.machine).foregroundStyle(OrcaPalette.accent)
                                .help(chat.machine)
                            Text("·")
                        }
                        Text(chat.project)
                        if wide || chat.environment == .local {
                            Text("·")
                            Text(chat.agentName)
                        }
                        if !wide {
                            Text("·")
                            Text(chat.status.label).foregroundStyle(chat.status.tint)
                        }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if wide {
                    Label(chat.status.label, systemImage: chat.status.symbol)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(chat.status.tint)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(chat.status.tint.opacity(0.11), in: Capsule())
                        .fixedSize()
                }
            } else {
                Text("Orca chats").font(IslandFont.title)
                Spacer()
            }
            toolbarButton(store.alerts ? "Mute completion and input alerts" : "Notify when done or waiting for input",
                          store.alerts ? "bell.fill" : "bell.slash", active: store.alerts) {
                store.alerts.toggle()
            }
            if side {
                toolbarButton("Return to island", "arrow.down.left.square") { sidePanel.dock() }
                toolbarButton("Turn off side panel", "xmark") { sidePanel.disable() }
            } else {
                let enabled = sidePanel.enabled
                let available = enabled || sidePanel.canEnable
                toolbarButton("Side panel", "sidebar.right", active: enabled) {
                    sidePanel.toggle()
                }
                .disabled(!available)
                .accessibilityValue(enabled ? "On" : "Off")
                .help(!available ? "Needs another visible tab and space on the right" :
                      enabled ? "Turn off chat alongside other tabs" : "Show chat beside other tabs whenever the island opens")
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 51)
        .background(.primary.opacity(0.025))
    }

    private func toolbarButton(_ title: String, _ icon: String, active: Bool = false,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? OrcaPalette.accent : Color.primary.opacity(0.7))
                .frame(width: 26, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    private func disconnected(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "bubble.left.and.bubble.right").font(.title2).foregroundStyle(OrcaPalette.accent)
            Text(message).multilineTextAlignment(.center)
            HStack {
                OpenOrcaButton()
                Button(store.refreshing ? "Refreshing…" : "Refresh") { store.refreshMachines() }
                    .disabled(store.refreshing)
            }
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct OpenOrcaButton: View {
    var body: some View {
        Button {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: OrcaClient.bundleID) {
                NSWorkspace.shared.openApplication(at: url, configuration: .init())
            }
        } label: {
            Label("Open Orca", systemImage: "arrow.up.forward.app")
        }
    }
}
