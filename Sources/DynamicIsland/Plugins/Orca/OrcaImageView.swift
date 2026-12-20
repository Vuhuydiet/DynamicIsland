import SwiftUI

@MainActor
final class OrcaImageGallery: ObservableObject {
    struct Preview {
        let image: OrcaChatImage
        let thumbnail: CGImage
    }

    let loader: OrcaImageLoader
    @Published var preview: Preview?

    init(read: @escaping OrcaImageLoader.Reader) {
        loader = OrcaImageLoader(hostRead: read)
    }
}

struct OrcaImageView: View {
    let image: OrcaChatImage
    @EnvironmentObject private var gallery: OrcaImageGallery
    @State private var thumbnail: CGImage?
    @State private var allowed = false
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let thumbnail {
                Button {
                    gallery.preview = .init(image: image, thumbnail: thumbnail)
                } label: {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable().scaledToFit()
                        .frame(maxWidth: 320, maxHeight: 178)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption.bold()).foregroundStyle(.white).padding(6)
                                .background(.black.opacity(0.58), in: Circle()).padding(6)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Enlarge \(image.label)")
                .help("Click to enlarge · \(image.label)")
            } else if case .web(let url) = image.source, !allowed {
                Button { allowed = true } label: {
                    Label("Load image from \(url.host ?? "website")", systemImage: "photo")
                }
                .controlSize(.small)
            } else if failed {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Image unavailable", systemImage: "photo.badge.exclamationmark")
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Try again") { failed = false; attempt += 1 }
                        OpenOrcaButton()
                    }
                    .controlSize(.small)
                }
            } else {
                ProgressView().controlSize(.small)
                    .frame(width: 120, height: 64)
                    .task(id: attempt) {
                        do {
                            let bitmap = try await gallery.loader.image(image.source, pixels: 640)
                            if !Task.isCancelled { thumbnail = bitmap }
                        } catch {
                            if !Task.isCancelled { failed = true }
                        }
                    }
            }
        }
        .onDisappear { thumbnail = nil }
    }
}

struct OrcaImagePreview: View {
    let preview: OrcaImageGallery.Preview
    @EnvironmentObject private var gallery: OrcaImageGallery
    @State private var full: CGImage?
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(verbatim: preview.image.label)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                control("minus.magnifyingglass", "Zoom out") { zoom /= 2 }.disabled(zoom <= 1)
                control("plus.magnifyingglass", "Zoom in") { zoom *= 2 }.disabled(zoom >= 8)
                control("xmark.circle.fill", "Close image") { gallery.preview = nil }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            GeometryReader { proxy in
                let bitmap = full ?? preview.thumbnail
                let width = CGFloat(bitmap.width)
                let height = CGFloat(bitmap.height)
                let scale = min(proxy.size.width / width, proxy.size.height / height) * zoom
                let limitX = max(0, (width * scale - proxy.size.width) / 2)
                let limitY = max(0, (height * scale - proxy.size.height) / 2)
                let offset = { (delta: CGSize) in
                    CGSize(width: min(limitX, max(-limitX, pan.width + delta.width)),
                           height: min(limitY, max(-limitY, pan.height + delta.height)))
                }
                Image(decorative: bitmap, scale: 1)
                    .resizable().interpolation(.high)
                    .frame(width: width * scale, height: height * scale)
                    .offset(offset(drag))
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { zoom = zoom == 1 ? 2 : 1 }
                    .gesture(DragGesture()
                        .updating($drag) { value, drag, _ in drag = value.translation }
                        .onEnded { pan = offset($0.translation) })
                    .onChange(of: zoom) { pan = .zero }
                    .onChange(of: proxy.size) { pan = .zero }
            }
        }
        .background(Color.black.opacity(0.96))
        .foregroundStyle(.white)
        .task {
            full = try? await gallery.loader.image(preview.image.source, pixels: 2560)
        }
    }

    private func control(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14)).frame(width: 24, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }
}
