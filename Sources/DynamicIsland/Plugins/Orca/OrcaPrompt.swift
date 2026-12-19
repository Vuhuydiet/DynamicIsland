import Foundation

struct OrcaPrompt: Decodable, Equatable, Identifiable, Sendable {
    struct Target: Codable, Hashable, Sendable {
        enum Kind: String, Codable, Sendable { case question, approval }
        let environment: String
        let sessionId: String
        let epoch: String
        let fence: Int
        let itemId: String
        let revision: Int
        let kind: Kind
    }

    struct Option: Decodable, Equatable, Identifiable, Sendable {
        let id: String
        let label: String
        let description: String?
        let preview: String?
    }

    struct Question: Decodable, Equatable, Identifiable, Sendable {
        struct TextInput: Decodable, Equatable, Sendable {
            let placeholder: String?
            let allowEmpty: Bool?
        }

        let id: String
        let question: String
        let detail: String?
        let options: [Option]
        let multiSelect: Bool
        let skippable: Bool?
        let freeTextQuestionId: String?
        let freeTextInput: TextInput?
        var allowsText: Bool { freeTextQuestionId?.isEmpty == false }
    }

    struct Choice: Equatable {
        private(set) var picks: Set<String> = []
        private(set) var text = ""
        private(set) var typing = false

        mutating func toggle(_ id: String, in question: Question) {
            if picks.remove(id) != nil { return }
            if !question.multiSelect {
                picks.removeAll()
                typing = false
                text = ""
            }
            picks.insert(id)
        }

        mutating func type(_ value: String, in question: Question) {
            text = value
            typing = !text.isEmpty || question.freeTextInput?.allowEmpty == true
            if typing && !question.multiSelect { picks.removeAll() }
        }
    }

    struct Reply: Encodable, Sendable {
        struct Answer: Encodable, Sendable {
            let questionId: String
            let optionIds: [String]
            let other: String?
        }
        let target: Target
        let answers: [Answer]

        fileprivate init(target: Target, answers: [Answer]) {
            self.target = target
            self.answers = answers
        }
    }

    let target: Target
    let questions: [Question]
    var id: Target { target }

    func matches(_ chat: OrcaChat) -> Bool {
        target.environment == chat.environment.id && target.sessionId == chat.orcaSessionId
    }

    var supported: Bool {
        guard !target.itemId.isEmpty, target.revision > 0, (1...4).contains(questions.count),
              Set(questions.map(\.id)).count == questions.count else { return false }
        return questions.allSatisfy { question in
            !question.question.isEmpty && !question.id.isEmpty &&
            (question.allowsText || !question.options.isEmpty) &&
            question.options.allSatisfy { !$0.id.isEmpty && !$0.label.isEmpty } &&
            Set(question.options.map(\.id)).count == question.options.count
        }
    }

    func reply(for choices: [String: Choice]) -> Reply? {
        var answers: [Reply.Answer] = []
        var answered = false
        for question in questions {
            let choice = choices[question.id] ?? Choice()
            let ids = question.options.map(\.id).filter { choice.picks.contains($0) }
            guard ids.count == choice.picks.count, ids.count <= 64 else { return nil }
            if choice.typing {
                guard question.allowsText, choice.text.utf8.count <= 65536,
                      question.freeTextInput?.allowEmpty == true ||
                      !choice.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            }
            let count = ids.count + (choice.typing ? 1 : 0)
            guard count > 0 || question.skippable == true, count <= 1 || question.multiSelect else { return nil }
            if count > 0 { answered = true }
            answers.append(.init(questionId: question.id, optionIds: ids, other: choice.typing ? choice.text : nil))
        }
        return answered ? Reply(target: target, answers: answers) : nil
    }
}
