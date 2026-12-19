import AppKit
import SwiftUI

final class OrcaPlugin: IslandPlugin {
    static let identifier = "com.dynamicisland.plugin.orca"
    static let tab = IslandTab.plugin(id: identifier)

    let id = OrcaPlugin.identifier
    let name = "Orca"
    let icon = "bubble.left.and.bubble.right.fill"
    let subtitle = "Read and reply to chats on this Mac and paired machines."
    let capabilities: IslandPluginCapabilities = [.variableHeight, .compactAccessory]
    let preferredIslandWidth: CGFloat? = 800
    let preferredContentHeight: CGFloat = 430
    let defaultSoundProfile = IslandPluginSoundProfile(isEnabled: false)
    var isEnabled = true
    private let logo = PluginManager.appIcon(bundleIdentifier: OrcaClient.bundleID)

    func makeIconView(size: CGFloat) -> AnyView? {
        guard let logo else { return nil }
        return AnyView(Image(nsImage: logo).resizable().scaledToFit().frame(width: size, height: size))
    }

    func onRegister() {
        Task { @MainActor in
            _ = OrcaChatStore.shared
            _ = OrcaSidePanel.shared
        }
    }

    func openNotification(itemID: String) {
        Task { @MainActor in
            OrcaChatStore.shared.openNotification(itemID)
            OrcaSidePanel.shared.openChat()
        }
    }

    func makeContentView() -> AnyView {
        AnyView(OrcaChatView(surface: .island))
    }
}
