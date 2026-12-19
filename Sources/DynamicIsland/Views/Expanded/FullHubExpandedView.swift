import SwiftUI

public struct FullHubExpandedView: View {
    @ObservedObject var appState  = AppState.shared
    @ObservedObject var detector  = NotchDetector.shared
    @ObservedObject var settings  = SettingsManager.shared
    @ObservedObject private var notifications = PluginNotificationManager.shared
    @StateObject private var dragCoordinator = TabDragCoordinator()
    @Namespace private var tabNamespace

    private var isNotchMode: Bool { detector.isNotchMode }

    private var notchRowHeight: CGFloat {
        isNotchMode ? max(34.0, detector.currentNotch.notchHeight) : 8.0
    }

    private var notchWidth: CGFloat {
        max(170.0, detector.currentNotch.notchWidth)
    }

    private var expandedWidth: CGFloat { appState.expandedWidth }

    private var earWidth: CGFloat {
        max(0, (expandedWidth - notchWidth) / 2.0)
    }

    public var body: some View {
        VStack(spacing: 0) {
            // ── Row 1: Header ────────────────────────────────────────────
            if isNotchMode {
                HStack(spacing: 0) {
                    // Left Ear: Title
                    headerTitle
                    .padding(.leading, 38)
                    .frame(width: earWidth, alignment: .leading)

                    // Physical notch cutout
                    Color.clear
                        .frame(width: notchWidth, height: notchRowHeight)
                        .contentShape(Rectangle())

                    // Right Ear: Stats + Pin
                    HStack(spacing: 5) {
                        CondensedSystemHUDView()
                        pinButton
                    }
                    .padding(.trailing, 36)
                    .frame(width: earWidth, alignment: .trailing)
                }
                .frame(width: expandedWidth, height: notchRowHeight)

            } else {
                // Floating Mode header
                HStack {
                    headerTitle
                    .padding(.leading, 24)

                    Spacer()

                    HStack(spacing: 5) {
                        CondensedSystemHUDView()
                        pinButton
                    }
                    .padding(.trailing, 22)
                }
                .frame(height: 32)
                .padding(.top, 4)
            }

            // ── Divider ──────────────────────────────────────────────────
            glassRuler
                .padding(.horizontal, 36)
                .padding(.top, 4)
                .padding(.bottom, 5)

            let visibleTabs = IslandTab.allCases.filter { settings.isTabVisible($0) }
            let totalBarWidth = expandedWidth - 80
            let spacing: CGFloat = 4
            let count = max(1, visibleTabs.count)
            let pillWidth = (totalBarWidth - CGFloat(count - 1) * spacing) / CGFloat(count)
            let slotStep = pillWidth + spacing

            HStack(spacing: spacing) {
                ForEach(visibleTabs) { tab in
                    tabPill(tab, visibleTabs: visibleTabs, slotStep: slotStep)
                }
            }
            // While a reorder drag is live this ambient animation is suppressed:
            // it is inherited by every pill, so it would also spring the *dragged*
            // pill's layout slot, fighting the instant `dragOffset` that keeps that
            // pill pinned under the cursor and producing a one-slot-backwards
            // flicker on every crossing. Sibling glide during a drag comes from
            // the explicit per-pill `.animation(_:value: myIndex)` in
            // `IslandTabDragReorder` instead; outside a drag this keeps the bar
            // gliding for show/hide, width and plugin-load changes.
            .animation(
                dragCoordinator.draggingTab == nil ? IslandSpring.tabSlide : nil,
                value: visibleTabs
            )
            .padding(.horizontal, 40)
            .padding(.bottom, 5)
            .onAppear {
                if !settings.isTabVisible(appState.activeTab),
                   let first = visibleTabs.first {
                    appState.activeTab = first
                }
            }
            .onChange(of: settings.hiddenTabs) { _, _ in
                if !settings.isTabVisible(appState.activeTab),
                   let first = visibleTabs.first {
                    withAnimation(IslandSpring.tabSlide) { appState.activeTab = first }
                }
            }

            // ── Thin divider before content ───────────────────────────────
            glassRuler
                .padding(.horizontal, 28)
                .padding(.bottom, 5)

            // ── Tab Content ───────────────────────────────────────────────
            //    Trailing/bottom inset keeps the page clear of the island's
            //    bottom-right corner, where the resize glow lives. The glow is
            //    drawn outside the island's shape and above SwiftUI, but a
            //    `WKWebView` in an `NSViewRepresentable` composites above both —
            //    so the only thing keeping them apart is this inset.
            IslandTabContentView()
                .frame(height: appState.currentContentHeight, alignment: .top)
                .padding(.horizontal, 24)
                .padding(.bottom, 6)
        }
    }

    // ── Helpers ───────────────────────────────────────────────────────────

    @ViewBuilder private var headerTitle: some View {
        if let alert = notifications.activeNotification, let item = alert.item {
            Button { notifications.open(alert) } label: {
                Label("\(alert.tab.displayName) · \(item.compactLabel)", systemImage: item.symbol)
                    .font(IslandFont.caption)
                    .foregroundStyle(item.tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .buttonStyle(.plain)
            .help(alert.title)
        } else {
            Button {
                SoundManager.shared.play(.click)
                SettingsWindowController.shared.show()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "apple.logo")
                        .font(IslandFont.iconSmall)
                        .foregroundColor(.white.opacity(0.5))
                    Text("Dynamic Island")
                        .font(IslandFont.caption)
                        .foregroundColor(.white.opacity(0.9))
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            .help("Open Preferences (⌘,)")
        }
    }

    private var pinButton: some View {
        Button {
            SoundManager.shared.play(.click)
            withAnimation(IslandSpring.bouncy) {
                appState.isPinned.toggle()
            }
        } label: {
            Image(systemName: appState.isPinned ? "pin.fill" : "pin")
                .font(IslandFont.iconRegular)
                .foregroundColor(appState.isPinned ? .orange : .white.opacity(0.7))
                .rotationEffect(appState.isPinned ? .degrees(0) : .degrees(-15))
                .padding(5)
                .background(
                    appState.isPinned
                        ? Color.orange.opacity(0.18)
                        : Color.white.opacity(0.09)
                )
                .clipShape(Circle())
                .overlay(Circle().stroke(
                    appState.isPinned
                        ? Color.orange.opacity(0.35)
                        : Color.white.opacity(0.12),
                    lineWidth: 0.5)
                )
        }
        .buttonStyle(BouncyButtonStyle(scaleAmount: 0.88))
        .help(appState.isPinned ? "Unpin Island" : "Pin Island Open")
    }

    /// A subtle translucent Liquid-Glass divider line.
    ///
    /// Delegates to the shared `IslandDivider` rather than re-declaring the two
    /// half-pixel rectangles. This view previously carried a private copy that was
    /// pixel-identical to `IslandDivider`, which meant a tweak to the island's
    /// divider had to be made in two files to take effect everywhere.
    private var glassRuler: some View { IslandDivider() }

    /// Full-width Liquid Glass tab pill with fluid drag-and-drop reordering and matched-geometry gliding indicator
    @ViewBuilder
    private func tabPill(_ tab: IslandTab, visibleTabs: [IslandTab], slotStep: CGFloat) -> some View {
        let isActive = appState.activeTab == tab
        let isDragging = dragCoordinator.draggingTab == tab

        HStack(spacing: 5) {
            tab.iconView(size: isActive ? 12 : 11)
                .scaleEffect(isActive ? 1.08 : 1.0)
                .frame(width: 16, height: 16)
            if isActive {
                Text(tab.displayName)
                    .font(IslandFont.caption)
                    .lineLimit(1)
                    .transition(.opacity.combined(with: .scale(scale: 0.88)))
            }
        }
        .foregroundColor(isActive ? .white : .white.opacity(0.50))
        .frame(maxWidth: .infinity)
        // App icons have different intrinsic heights from SF Symbols.
        // The capsule and its hit target share one height across all tabs.
        .frame(height: 26)
        // Liquid-Glass matched background slider
        .background {
            ZStack {
                if isActive {
                    Capsule()
                        .fill(Color.white.opacity(isDragging ? 0.24 : 0.18))
                        .overlay(
                            Capsule()
                                .stroke(Color.white.opacity(isDragging ? 0.60 : 0.26), lineWidth: isDragging ? 1.0 : 0.5)
                        )
                        .shadow(color: isDragging ? .white.opacity(0.35) : .white.opacity(0.08), radius: isDragging ? 8 : 4, x: 0, y: isDragging ? 2 : -1)
                        .matchedGeometryEffect(id: "fullHubActiveTabIndicator", in: tabNamespace)
                } else {
                    Capsule()
                        .fill(Color.white.opacity(isDragging ? 0.14 : 0.04))
                        .overlay(
                            Capsule()
                                .stroke(Color.white.opacity(isDragging ? 0.45 : 0.07), lineWidth: isDragging ? 1.0 : 0.5)
                        )
                        .shadow(color: isDragging ? .white.opacity(0.25) : .clear, radius: isDragging ? 6 : 0, x: 0, y: 1)
                }
            }
        }
        .contentShape(Rectangle())
        .help("\(tab.displayName) · Drag to reorder")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tab.displayName)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { selectTab(tab) }
        .islandTabReorderDrag(
            tab: tab,
            orderedTabs: visibleTabs,
            slotStep: slotStep,
            coordinator: dragCoordinator
        ) { selectedTab in selectTab(selectedTab) }
        .animation(
            dragCoordinator.draggingTab == nil ? IslandSpring.tabSlide : nil,
            value: isActive
        )
    }

    private func selectTab(_ tab: IslandTab) {
        SoundManager.shared.play(.click)
        withAnimation(IslandSpring.tabSlide) { appState.activeTab = tab }
    }
}
