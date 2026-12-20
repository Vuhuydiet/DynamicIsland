import Foundation

struct OrcaImageRow: Decodable, Equatable, Sendable {
    struct Reference: Decodable, Equatable, Sendable {
        let source: String
        let alt: String?
    }
    let role: String
    let text: String
    let images: [Reference]
}

struct OrcaChatImage: Equatable, Hashable, Sendable {
    static let maxBytes = 16 * 1024 * 1024
    private static let extensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "avif", "bmp", "tif", "tiff"
    ]

    enum Source: Hashable, Sendable {
        case host(String)
        case web(URL)
        case embedded(String)
    }

    let source: Source
    let label: String

    init?(_ raw: String, alt: String? = nil, explicit: Bool = true, literal: Bool = false) {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["#orca-native-chat-file=", "#orca-native-chat-file-path="] where value.hasPrefix(prefix) {
            guard let decoded = value.dropFirst(prefix.count).removingPercentEncoding else { return nil }
            value = decoded
            break
        }
        guard !value.isEmpty, let url = URL(string: value) else { return nil }
        let scheme = url.scheme?.lowercased()
        guard explicit || Self.extensions.contains(url.pathExtension.lowercased()) else { return nil }

        switch scheme {
        case "https", "http":
            guard url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
            source = .web(url)
        case "data":
            guard let comma = value.firstIndex(of: ",") else { return nil }
            let header = value[..<comma].lowercased()
            guard header.hasPrefix("data:image/"), header.hasSuffix(";base64"),
                  value.utf8.count <= 4 * ((Self.maxBytes + 2) / 3) + header.count + 1 else { return nil }
            source = .embedded(String(value[value.index(after: comma)...]))
        default:
            // Absolute Windows paths belong to the chat host even on a Mac.
            let decoded = value.removingPercentEncoding ?? value
            let windows = scheme?.count == 1 && decoded.dropFirst(2).first.map { $0 == "/" || $0 == "\\" } == true
            guard windows || scheme == nil || scheme == "file" || scheme == "sandbox",
                  url.host == nil || url.host == "" || url.host == "localhost" else { return nil }
            var path = windows ? decoded : url.path(percentEncoded: false)
            if literal && (scheme == nil || windows) { path = value }
            if path.hasPrefix("/"), path.dropFirst().dropFirst().hasPrefix(":/") { path.removeFirst() }
            let components = path.split { $0 == "/" || $0 == "\\" }
            guard !path.isEmpty, !path.hasPrefix("//"), !path.hasPrefix("\\\\"),
                  !components.contains(".."), !path.contains("\0") else { return nil }
            source = .host(path)
        }
        let name = alt?.replacingOccurrences(of: "\u{fffc}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let name, !name.isEmpty { label = name }
        else if case .host(let path) = source { label = String(path.split { $0 == "/" || $0 == "\\" }.last ?? "Image") }
        else { label = "Image" }
    }
}

enum OrcaMessagePart: Equatable {
    case prose(AttributedString)
    case code(String)
    case image(OrcaChatImage)
    case unavailable

    // Some agents write a raw filename with spaces instead of a Markdown
    // angle-bracket destination. Limit the repair to inline image syntax.
    private static let spacedImage = try! NSRegularExpression(
        pattern: #"(!\[[^\]\r\n]*\]\()([^<>()\r\n]+\.[a-zA-Z0-9]+)\)"#
    )

    static func parts(for entry: OrcaHistory.Entry) -> [Self] {
        let source = entry.text ?? ""
        let user = entry.role == "user"
        guard entry.hasImageMarker else { return parse(source, user: user) }
        // Only a standalone [image] is an Orca placeholder. In particular,
        // ![image](...) in another paragraph must not consume a reference.
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let markers = lines.indices.filter { lines[$0] == "[image]" }
        let images = entry.images ?? []
        guard images.count == markers.count else {
            if markers.count == lines.count { return [.unavailable] }
            return parse(source, user: user)
        }
        var result: [Self] = []
        var start = 0
        for (line, image) in zip(markers, images) {
            result += parse(lines[start..<line].joined(separator: "\n"), user: user)
            result.append(OrcaChatImage(image.source, alt: image.alt, literal: true).map(Self.image) ?? .unavailable)
            start = line + 1
        }
        result += parse(lines[start...].joined(separator: "\n"), user: user)
        return result
    }

    private static func parse(_ source: String, user: Bool) -> [Self] {
        if user && !source.contains("![") {
            let text = source.trimmingCharacters(in: .newlines)
            return text.isEmpty ? [] : [.prose(AttributedString(text))]
        }
        var result: [Self] = []
        for (index, chunk) in source.components(separatedBy: "```").enumerated() {
            let text = chunk.trimmingCharacters(in: .newlines)
            guard !text.isEmpty else { continue }
            if index % 2 != 0 {
                result.append(.code(text))
                continue
            }
            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            let markdown = text.contains("![") && text.contains(" ") && !text.contains("`")
                ? spacedImage.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                       withTemplate: "$1<$2>)")
                : text
            let rich = (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(text)
            var start = rich.startIndex
            for run in rich.runs {
                guard let url = run.imageURL ?? run.link else { continue }
                let alt = String(rich[run.range].characters)
                let image = OrcaChatImage(url.absoluteString, alt: alt, explicit: run.imageURL != nil)
                guard image != nil || run.imageURL != nil else { continue }
                if start < run.range.lowerBound {
                    result.append(.prose(AttributedString(rich[start..<run.range.lowerBound])))
                }
                result.append(image.map(Self.image) ?? .unavailable)
                start = run.range.upperBound
            }
            if start < rich.endIndex { result.append(.prose(AttributedString(rich[start...]))) }
        }
        return result
    }
}
