import Foundation

enum OrcaState: String, Decodable, Sendable {
    case working, waiting, blocked, done, unknown

    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }

    var needsInput: Bool { self == .waiting || self == .blocked }
}

struct OrcaEnvironment: Identifiable, Equatable, Sendable {
    static let local = Self(id: "local", name: "This Mac")
    let id: String
    let name: String
}

struct OrcaChat: Identifiable, Equatable, Sendable {
    let environment: OrcaEnvironment
    let orcaSessionId: String
    let machine: String
    private let row: OrcaAgentList.Row

    fileprivate init?(_ row: OrcaAgentList.Row, environment: OrcaEnvironment) {
        guard row.kind == "chat", let session = row.orcaSessionId, !session.isEmpty else { return nil }
        orcaSessionId = session
        self.environment = environment
        self.row = row
        if let host = row.hostId, host.hasPrefix("ssh:") {
            machine = "\(environment.name) · SSH"
        } else {
            machine = environment.name
        }
    }

    // A session ID is meaningful only to the runtime that listed it. Preserve
    // existing local notification IDs and namespace remote ones by stable ID.
    var id: String {
        environment == .local ? orcaSessionId : "\(environment.id.utf8.count):\(environment.id):\(orcaSessionId)"
    }
    var status: OrcaState { row.state ?? .unknown }
    var updatedAt: Double? { row.updatedAt }
    var lastAssistantMessage: String? { row.lastAssistantMessage }
    var workspace: String? { row.workspace }
    var worktreeId: String? { row.worktreeId }
    var name: String {
        guard let title = row.title, !title.isEmpty else { return project }
        return title
    }
    var project: String { row.repo ?? workspace ?? "Orca" }
    var agentName: String { row.agent?.capitalized ?? "Agent" }
}

struct OrcaHistory: Decodable, Equatable, Sendable {
    struct Entry: Decodable, Equatable, Sendable {
        let kind: String
        let role: String?
        let text: String?
        let pending: Bool?
        let shortened: Bool?
        var images: [OrcaImageRow.Reference]?

        var hasImageMarker: Bool {
            kind == "message" && text?.split(whereSeparator: \.isNewline).contains("[image]") == true
        }

        var visible: Bool {
            guard kind != "tool", let text, !text.isEmpty else { return false }
            // Standalone Codex activity directives belong to the tool UI.
            if kind == "message", role == "assistant", !text.contains("\n"),
               text.hasPrefix("::browser-complete{"), text.hasSuffix("}") { return false }
            return true
        }
    }

    let orcaSessionId: String
    let limited: Bool?
    private(set) var messages: [Entry]
    private let pending: Bool
    fileprivate(set) var prompt: OrcaPrompt?
    var needsAnswer: Bool { pending || prompt != nil }

    private enum Keys: CodingKey { case orcaSessionId, limited, entries }

    init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: Keys.self)
        orcaSessionId = try keys.decode(String.self, forKey: .orcaSessionId)
        limited = try keys.decodeIfPresent(Bool.self, forKey: .limited)
        let entries = try keys.decode([Entry].self, forKey: .entries)
        pending = entries.contains { $0.pending == true }
        // Discard potentially large tool output before publishing the transcript.
        messages = entries.filter(\.visible)
    }

    mutating func attachImages(_ rows: [OrcaImageRow]) {
        // The two history windows can start at different points. Match from the
        // newest end and consume each row once, including repeated image-only turns.
        var remaining = rows[...]
        for index in messages.indices.reversed() where messages[index].hasImageMarker {
            let entry = messages[index]
            guard let match = remaining.lastIndex(where: { $0.role == entry.role && $0.text == entry.text }) else { continue }
            messages[index].images = remaining[match].images
            remaining = remaining[..<match]
        }
    }
}

private struct OrcaAgentList: Decodable, Sendable {
    struct Row: Decodable, Equatable, Sendable {
        let kind: String
        let orcaSessionId: String?
        let hostId: String?
        let agent: String?
        let workspace: String?
        let worktreeId: String?
        let repo: String?
        let title: String?
        let state: OrcaState?
        let updatedAt: Double?
        let lastAssistantMessage: String?
    }
    let agents: [Row]
    let truncated: Bool?
}

struct OrcaList: Sendable {
    let chats: [OrcaChat]
    let truncated: Bool
}

struct OrcaClient: Sendable {
    static let bundleID = "com.stablyai.orca"
    let executable: URL

    private struct Envelope<Value: Decodable>: Decodable {
        let ok: Bool
        let result: Value?
    }

    private struct SendResult: Decodable {
        struct Receipt: Decodable {
            let orcaSessionId: String
            let delivery: String
        }
        let status: String
        let receipt: Receipt
    }

    enum Failure: Error { case unavailable, invalidResponse }

    private struct HostList: Decodable {
        struct Host: Decodable {
            let id: String
            let name: String
            let kind: String
            let state: String?
        }
        let hosts: [Host]
    }

    func remoteEnvironments() async throws -> [OrcaEnvironment] {
        let list: HostList = try await run(["host", "list", "--include-wsl"])
        var seen: Set<String> = [OrcaEnvironment.local.id]
        return list.hosts.compactMap { host in
            // SSH workspaces belong to their answering runtime. Never start an idle WSL host.
            guard host.kind == "environment" || (host.kind == "wsl" && host.state == "ready"),
                  !host.id.isEmpty, seen.insert(host.id).inserted else { return nil }
            return OrcaEnvironment(id: host.id, name: host.name)
        }
    }

    func list(_ environment: OrcaEnvironment) async throws -> OrcaList {
        let result: OrcaAgentList = try await agent(["list"], in: environment)
        var ids = Set<String>()
        let chats = result.agents.compactMap { OrcaChat($0, environment: environment) }
            .sorted { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) }
            .filter { ids.insert($0.id).inserted }
        return OrcaList(chats: chats, truncated: result.truncated ?? false)
    }

    func read(_ chat: OrcaChat) async throws -> OrcaHistory {
        var history: OrcaHistory = try await agent(
            ["read", "orca_session_id:\(chat.orcaSessionId)", "--limit", "100"], in: chat.environment)
        guard history.orcaSessionId == chat.orcaSessionId else { throw Failure.invalidResponse }
        let hasImages = history.messages.contains(where: \.hasImageMarker)
        if history.needsAnswer || chat.status.needsInput || hasImages,
           let details = try? await request(chat, includeImages: hasImages) {
            if let prompt = details.prompt, prompt.matches(chat), prompt.supported {
                history.prompt = prompt
            }
            if let rows = details.imageRows { history.attachImages(rows) }
        }
        return history
    }

    enum AnswerStatus: String, Decodable, Sendable { case accepted, stale, rejected, unconfirmed }

    func answer(_ reply: OrcaPrompt.Reply, in chat: OrcaChat) async -> AnswerStatus {
        guard reply.target.environment == chat.environment.id,
              reply.target.sessionId == chat.orcaSessionId else { return .stale }
        return (try? await request(chat, reply: reply).status) ?? .unconfirmed
    }

    func image(at path: String, in chat: OrcaChat) async throws -> Data {
        let image = ImageRequest(path: path, worktreeId: chat.worktreeId)
        guard let data = try await request(chat, image: image).imageData,
              !data.isEmpty, data.count <= image.maxBytes else { throw Failure.invalidResponse }
        return data
    }

    private struct ImageRequest: Encodable {
        let path: String
        let worktreeId: String?
        let maxBytes = OrcaChatImage.maxBytes
    }

    private struct RuntimeRequest: Encodable {
        let environment: String
        let sessionId: String
        let reply: OrcaPrompt.Reply?
        let includeImages: Bool
        let image: ImageRequest?
    }

    private struct RuntimeResult: Decodable, Sendable {
        let prompt: OrcaPrompt?
        let status: AnswerStatus?
        let imageRows: [OrcaImageRow]?
        let imageData: Data?
    }

    private func request(_ chat: OrcaChat, reply: OrcaPrompt.Reply? = nil,
                         includeImages: Bool = false, image: ImageRequest? = nil) async throws -> RuntimeResult {
        guard let script = Bundle.main.url(forResource: "OrcaRuntime", withExtension: "cjs") else {
            throw Failure.unavailable
        }
        let input = RuntimeRequest(environment: chat.environment.id, sessionId: chat.orcaSessionId,
                                   reply: reply, includeImages: includeImages, image: image)
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try await execute(contents.appendingPathComponent("MacOS/Orca"), [script.path],
                                 input: JSONEncoder().encode(input))
    }

    enum Delivery { case accepted, queued }

    func send(_ text: String, to chat: OrcaChat) async throws -> Delivery {
        let result: SendResult = try await agent(
            ["send", "orca_session_id:\(chat.orcaSessionId)", "--text=\(text)"], in: chat.environment)
        guard result.status == "accepted", result.receipt.orcaSessionId == chat.orcaSessionId else {
            throw Failure.invalidResponse
        }
        return result.receipt.delivery == "admitted_queued" ? .queued : .accepted
    }

    private func agent<Value: Decodable & Sendable>(_ arguments: [String], in environment: OrcaEnvironment) async throws -> Value {
        try await run(["agent"] + arguments + ["--environment", environment.id])
    }

    private func run<Value: Decodable & Sendable>(_ arguments: [String]) async throws -> Value {
        try await execute(executable, arguments + ["--json"])
    }

    private func execute<Value: Decodable & Sendable>(_ tool: URL, _ arguments: [String],
                                                       input: Data? = nil) async throws -> Value {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = tool
                process.arguments = arguments
                let output = Pipe()
                process.standardOutput = output
                let pipe = input.map { _ in Pipe() }
                if let pipe {
                    process.environment = ProcessInfo.processInfo.environment.merging(["ELECTRON_RUN_AS_NODE": "1"]) { _, new in new }
                    process.standardInput = pipe
                } else {
                    process.standardInput = FileHandle.nullDevice
                }
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    if let input, let writer = pipe?.fileHandleForWriting {
                        defer { try? writer.close() }
                        try writer.write(contentsOf: input)
                    }
                    // Drain while the child writes. Long conversations exceed the pipe buffer.
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0 else { throw Failure.unavailable }
                    let response = try JSONDecoder().decode(Envelope<Value>.self, from: data)
                    guard response.ok, let result = response.result else { throw Failure.invalidResponse }
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
