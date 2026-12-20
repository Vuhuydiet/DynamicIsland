import SwiftUI

struct OrcaThread: View {
    let chat: OrcaChat
    let side: Bool
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var store = OrcaChatStore.shared
    @StateObject private var gallery: OrcaImageGallery

    init(chat: OrcaChat, side: Bool) {
        self.chat = chat
        self.side = side
        let id = chat.id
        _gallery = StateObject(wrappedValue: OrcaImageGallery { path in
            try await OrcaChatStore.shared.image(at: path, chatID: id)
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            if store.readFailed {
                HStack {
                    Text("Couldn’t load this conversation.")
                    Button("Try again") { store.readSelection(force: true) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let history = store.history, history.orcaSessionId == chat.orcaSessionId {
                if let form = store.form(for: chat) {
                    GeometryReader { proxy in
                        VStack(spacing: 0) {
                            transcript(history)
                            OrcaPromptView(form: form) { store.answer(form, in: chat) }
                                .id(form.prompt.id)
                                .frame(maxHeight: proxy.size.height * 0.8, alignment: .bottom)
                                .padding(.trailing, side ? 0 : IslandGripRegion.side - 24)
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                } else {
                    transcript(history)
                    if history.needsAnswer || chat.status.needsInput {
                        HStack(spacing: 8) {
                            Image(systemName: OrcaActivity.needsInput.symbol).foregroundStyle(.orange)
                            Text("Answer in Orca.")
                            Spacer(minLength: 0)
                            OpenOrcaButton().controlSize(.small)
                            Button("Reload") { store.readSelection(force: true) }.controlSize(.small)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Color.orange.opacity(0.08))
                    }
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if store.history?.needsAnswer != true && !chat.status.needsInput {
                composer
            }
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .disabled(gallery.preview != nil)
        .accessibilityHidden(gallery.preview != nil)
        .overlay {
            if let preview = gallery.preview { OrcaImagePreview(preview: preview) }
        }
        .environmentObject(gallery)
    }

    private func transcript(_ history: OrcaHistory) -> some View {
        let messages = history.messages.filter { entry in
            entry.pending != true || history.prompt?.questions.contains(where: { $0.question == entry.text }) != true
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if history.limited == true {
                    Text("Showing recent messages. Open Orca for the full history.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if messages.isEmpty && history.prompt == nil {
                    Text("No messages in the latest entries.").foregroundStyle(.secondary)
                }
                ForEach(messages.indices, id: \.self) { index in
                    let entry = messages[index]
                    let continued = index > 0 && entry.role == "assistant" && entry.kind == "message"
                        && messages[index - 1].role == entry.role && messages[index - 1].kind == entry.kind
                    OrcaMessage(entry: entry, agent: chat.agentName, continued: continued).equatable()
                }
                if chat.status == .working {
                    Label("\(chat.agentName) is working", systemImage: "ellipsis.bubble")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .textSelection(.enabled)
        }
        .defaultScrollAnchor(.bottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var delivery: some View {
        switch store.deliveries[chat.id] {
        case .sending: Text("Sending…")
        case .accepted: Text("Accepted by Orca")
        case .queued: Text("Orca accepted the follow-up into its queue")
        case .unconfirmed: Text("Delivery unconfirmed. Check Orca before resending.").foregroundStyle(.orange)
        case nil: EmptyView()
        }
    }

    private var composer: some View {
        let draft = Binding(get: { store.drafts[chat.id] ?? "" },
                            set: { store.edit($0, in: chat.id) })
        let canSend = store.canSend(chat)
        return VStack(alignment: .leading, spacing: 5) {
            delivery.font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .bottom, spacing: 8) {
                TextField(chat.status == .working ? "Queue a follow-up…" : "Message \(chat.agentName)…",
                          text: draft, axis: .vertical)
                    .font(.system(size: 13))
                    .textFieldStyle(.plain)
                    .lineLimit(1...4)
                    .padding(.vertical, 5)
                    .onSubmit { store.send(in: chat) }
                Button { store.send(in: chat) } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(canSend ? (scheme == .light ? Color.white : .black) : .primary.opacity(0.45))
                        .frame(width: 27, height: 27)
                        .background(canSend ? OrcaPalette.accent : .primary.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .help("Send (⌘Return)")
                .accessibilityLabel("Send message")
            }
            .padding(.leading, 12).padding(.trailing, 7).padding(.vertical, 7)
            .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false))
        }
        .padding(.top, 6)
        .padding(.bottom, side ? 0 : 12)
        .padding(.leading, 13)
        // Keep the send button clear of the island's bottom resize target.
        .padding(.trailing, side ? 13 : IslandGripRegion.side - 24)
    }
}

private struct OrcaMessage: View, Equatable {
    let entry: OrcaHistory.Entry
    let agent: String
    let continued: Bool

    private var fromUser: Bool { entry.role == "user" }

    private var heading: String {
        switch entry.kind {
        case "message": return entry.role == "assistant" ? agent : entry.role?.capitalized ?? agent
        case "error": return "Error"
        case "permission": return "Permission request"
        default: return entry.kind.capitalized
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !fromUser && !continued {
                Label(heading, systemImage: entry.pending == true ? OrcaActivity.needsInput.symbol : "terminal")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(entry.pending == true ? Color.orange : OrcaPalette.accent)
            }
            let parts = OrcaMessagePart.parts(for: entry)
            ForEach(parts.indices, id: \.self) { index in
                switch parts[index] {
                case .prose(let text):
                    Text(text)
                case .code(let code):
                    Text(verbatim: code)
                        .font(.system(size: 12, design: .monospaced))
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.black.opacity(0.23), in: RoundedRectangle(cornerRadius: 8))
                case .image(let image):
                    OrcaImageView(image: image).id(image.source)
                case .unavailable:
                    HStack {
                        Label("Image unavailable", systemImage: "photo")
                        OpenOrcaButton().controlSize(.small)
                    }.foregroundStyle(.secondary)
                }
            }
            if entry.shortened == true {
                Text("Shortened by Orca").font(.caption).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 13))
        .lineSpacing(3)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, fromUser ? 12 : 0)
        .padding(.vertical, fromUser ? 9 : 0)
        .background(fromUser ? OrcaPalette.accent.opacity(0.17) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.leading, fromUser ? 30 : 0)
        .frame(maxWidth: .infinity, alignment: fromUser ? .trailing : .leading)
    }
}
