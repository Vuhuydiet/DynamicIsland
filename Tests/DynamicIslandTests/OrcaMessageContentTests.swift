import XCTest
@testable import DynamicIsland

final class OrcaMessageContentTests: XCTestCase {
    private func parts(_ text: String) -> [OrcaMessagePart] {
        OrcaMessagePart.parts(for: .init(kind: "message", role: "assistant", text: text, pending: nil, shortened: nil))
    }

    private func images(_ parts: [OrcaMessagePart]) -> [OrcaChatImage.Source] {
        parts.compactMap { if case let .image(image) = $0 { return image.source }; return nil }
    }

    func testAttachmentsMatchTheRoleAndMessageFromTheLatestEnd() throws {
        let json = #"""
        {"orcaSessionId":"offline","entries":[
          {"kind":"message","role":"user","text":"[image]"},
          {"kind":"message","role":"assistant","text":"[image]"},
          {"kind":"message","role":"user","text":"[image]"},
          {"kind":"message","role":"assistant","text":"Result\n[image]\n[image]"}
        ]}
        """#
        var history = try JSONDecoder().decode(OrcaHistory.self, from: Data(json.utf8))
        history.attachImages([
            .init(role: "assistant", text: "[image]", images: [.init(source: "/a.png", alt: nil)]),
            .init(role: "user", text: "[image]", images: [.init(source: "/b #2.png", alt: nil)]),
            .init(role: "assistant", text: "Result\n[image]\n[image]", images: [
                .init(source: "/c.png", alt: "First"), .init(source: "/d.png", alt: "Second")
            ])
        ])
        let entries = history.messages.map { OrcaMessagePart.parts(for: $0) }
        XCTAssertEqual(entries[0], [.unavailable])
        XCTAssertEqual(images(entries[1]), [.host("/a.png")])
        XCTAssertEqual(images(entries[2]), [.host("/b #2.png")])
        XCTAssertEqual(images(entries[3]), [.host("/c.png"), .host("/d.png")])
        XCTAssertEqual(entries[3].first, .prose(AttributedString("Result")))
    }

    func testMarkdownSupportsAbsoluteRelativeAndWindowsHostPaths() {
        XCTAssertEqual(images(parts("![Result](file:///tmp/test%20shot.png)")), [.host("/tmp/test shot.png")])
        XCTAssertEqual(images(parts("![Result](shots/render 42.png)")), [.host("shots/render 42.png")])
        XCTAssertEqual(images(parts(#"![Preview](C:\Work\test.png)"#)), [.host(#"C:\Work\test.png"#)])
        XCTAssertEqual(images(parts("![Preview](file:///C:/Work/test.png)")), [.host("C:/Work/test.png")])
        XCTAssertEqual(images(parts("[File](#orca-native-chat-file=%2Fout%2Fa.png)")), [.host("/out/a.png")])
        XCTAssertEqual(images(parts("![](./docs/photo.jpg)")), [.host("./docs/photo.jpg")])
    }

    func testMarkdownAltTextCannotConsumeAnAttachment() {
        let row = OrcaHistory.Entry(kind: "message", role: "assistant",
                                    text: "![image](figure.png)\n[image]\nAfter", pending: nil, shortened: nil,
                                    images: [.init(source: "/attach.png", alt: nil)])
        let result = OrcaMessagePart.parts(for: row)
        XCTAssertEqual(images(result), [.host("figure.png"), .host("/attach.png")])
        XCTAssertEqual(result.last, .prose(AttributedString("After")))
    }

    func testCodeAndOrdinaryLinksRemainText() {
        XCTAssertTrue(images(parts("```\n![Result](/tmp/example.jpg)\n```")).isEmpty)
        XCTAssertTrue(images(parts("`![Result](/tmp/example.jpg)`")).isEmpty)
        XCTAssertTrue(images(parts("[Project](https://example.org)")).isEmpty)
        XCTAssertEqual(images(parts("Hello ![one](a.jpg) and [another](b.png)")),
                       [.host("a.jpg"), .host("b.png")])
    }

    func testWebImagesAreSeparateFromHostReads() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/view?id=11"))
        XCTAssertEqual(images(parts("![Result](\(url))")), [.web(url)])
        XCTAssertEqual(images(parts("![data](data:image/png;base64,AAAA)")), [.embedded("AAAA")])
        for ref in ["javascript:void(0)", "data:text/html;base64,AAAA", "file://other/p.png",
                    "../photo.png", "//host/share/p.png", "https://a:b@example.org/p.png"] {
            XCTAssertNil(OrcaChatImage(ref), ref)
        }
    }
}
