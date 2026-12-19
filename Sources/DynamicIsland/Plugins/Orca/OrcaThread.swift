import SwiftUI

struct OrcaThread: View {
    let chat: OrcaChat
    let side: Bool
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var store = OrcaChatStore.shared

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
    }

    private func transcript(_ history: OrcaHistory) -> some View {
        let messages = history.messages.filter { entry in
            entry.pending != true || history.prompt?.questions.contains(where: { $0.question == entry.text }) != true
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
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
            let source = entry.text ?? ""
            if fromUser {
                Text(verbatim: source)
            } else {
                let parts = source.components(separatedBy: "```")
                ForEach(parts.indices, id: \.self) { index in
                    let part = parts[index].trimmingCharacters(in: .newlines)
                    if !part.isEmpty {
                        if index % 2 == 1 {
                            Text(verbatim: part)
                                .font(.system(size: 12, design: .monospaced))
                                .padding(9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.black.opacity(0.23), in: RoundedRectangle(cornerRadius: 8))
                        } else {
                            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                            Text((try? AttributedString(markdown: part, options: options)) ?? AttributedString(part))
                        }
                    }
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

/// Both surfaces use the same picks and submission state for a live prompt.
@MainActor
final class OrcaAnswerForm: ObservableObject {
    enum State: Equatable {
        case editing, sending, finished(OrcaClient.AnswerStatus)
    }

    let prompt: OrcaPrompt
    @Published var choices: [String: OrcaPrompt.Choice] = [:]
    @Published private(set) var state = State.editing

    init(_ prompt: OrcaPrompt) { self.prompt = prompt }

    func beginSending() -> OrcaPrompt.Reply? {
        guard state == .editing, let reply = prompt.reply(for: choices) else { return nil }
        state = .sending
        return reply
    }

    func finish(_ status: OrcaClient.AnswerStatus) {
        state = .finished(status)
    }
}

struct OrcaPromptView: View {
    @ObservedObject var form: OrcaAnswerForm
    let submit: () -> Void
    private var approval: Bool { form.prompt.target.kind == .approval }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .vertical) {
                fields.fixedSize(horizontal: false, vertical: true)
                ScrollView { fields }
            }
            .disabled(form.state != .editing)
            HStack(spacing: 8) {
                OpenOrcaButton().controlSize(.small)
                Spacer(minLength: 0)
                switch form.state {
                case .editing:
                    Button(approval ? "Confirm decision" : "Send answer", action: submit)
                        .buttonStyle(.borderedProminent)
                        .tint(Color.accentColor)
                        .disabled(form.prompt.reply(for: form.choices) == nil)
                case .sending:
                    ProgressView().controlSize(.small)
                    Text("Sending…")
                case .finished(.accepted):
                    Label("Sent", systemImage: "checkmark.circle").foregroundStyle(.mint)
                case .finished(.stale):
                    Text("Request changed. Check Orca.").foregroundStyle(.orange)
                case .finished(.rejected):
                    Text("Orca declined this response.").foregroundStyle(.orange)
                case .finished(.unconfirmed):
                    Text("Unconfirmed. Check Orca before retrying.").foregroundStyle(.orange)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.primary.opacity(0.045))
        .overlay(alignment: .top) { Divider() }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(form.prompt.questions) { question in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: approval ? "lock.shield" : OrcaActivity.needsInput.symbol)
                            .foregroundStyle(.orange)
                        Text(verbatim: question.question)
                            .font(.system(size: 13, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let detail = question.detail {
                        Text(verbatim: detail).font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        Text("One-time decisions only").font(.caption).foregroundStyle(.secondary)
                    }
                    if question.multiSelect {
                        Text("Select all that apply").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(question.options) { option in
                        optionRow(option, in: question)
                    }
                    if question.allowsText {
                        let text = Binding(
                            get: { form.choices[question.id]?.text ?? "" },
                            set: { form.choices[question.id, default: .init()].type($0, in: question) }
                        )
                        let placeholder = question.options.isEmpty ? "Your answer" : "Other answer"
                        TextField(question.freeTextInput?.placeholder ?? placeholder, text: text, axis: .vertical)
                            .textFieldStyle(.plain)
                            .lineLimit(1...4)
                            .padding(8)
                            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func optionRow(_ option: OrcaPrompt.Option, in question: OrcaPrompt.Question) -> some View {
        let selected = form.choices[question.id]?.picks.contains(option.id) == true
        let icon = question.multiSelect ? (selected ? "checkmark.square.fill" : "square")
                                      : (selected ? "checkmark.circle.fill" : "circle")
        return Button {
            form.choices[question.id, default: .init()].toggle(option.id, in: question)
        } label: {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: icon)
                    .foregroundStyle(selected ? OrcaPalette.accent : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: option.label).fontWeight(.medium)
                    if let detail = option.description, !detail.isEmpty {
                        Text(verbatim: detail).foregroundStyle(.secondary)
                    }
                    if let preview = option.preview {
                        Text(verbatim: preview).font(.system(size: 11, design: .monospaced))
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? OrcaPalette.accent.opacity(0.16) : Color.primary.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
