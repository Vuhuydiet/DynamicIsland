import SwiftUI

public struct EqualizerVisualizerView: View {
    @ObservedObject var mediaManager = MediaManager.shared
    @ObservedObject var appState = AppState.shared
    private let pattern: [CGFloat] = [0.35, 0.55, 0.75, 1.0, 0.75, 0.55]
    public var tint: Color
    public var maxHeight: CGFloat
    
    public init(tint: Color = .green, maxHeight: CGFloat = 14) {
        self.tint = tint
        self.maxHeight = maxHeight
    }
    
    public var body: some View {
        TimelineView(.animation(minimumInterval: 0.12, paused: !mediaManager.currentTrack.isPlaying || !appState.isIslandVisible)) { context in
            let playing = mediaManager.currentTrack.isPlaying
            let phase = Int(context.date.timeIntervalSinceReferenceDate / 0.12) % pattern.count
            HStack(spacing: 2.2) {
                ForEach(0..<7, id: \.self) { idx in
                    let height = playing ? pattern[(idx + phase) % pattern.count] : 0.15
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(tint)
                        .frame(width: 2.5, height: max(2.5, maxHeight * height))
                        .animation(IslandSpring.visualizer.delay(Double(idx) * 0.015), value: height)
                }
            }
            .frame(height: maxHeight)
        }
    }
}
