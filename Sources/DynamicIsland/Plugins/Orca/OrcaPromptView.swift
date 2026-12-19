import SwiftUI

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
