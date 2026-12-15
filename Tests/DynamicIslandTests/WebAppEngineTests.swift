import Foundation
import XCTest
@testable import DynamicIsland

final class WebAppEngineTests: XCTestCase {
    func testExistingAndNewDescriptorsDefaultToChrome() throws {
        let record = Data(#"{"id":"beszel","name":"Beszel","url":"https://beszel.example/","isEnabled":false}"#.utf8)
        let restored = try JSONDecoder().decode(WebAppDescriptor.self, from: record)
        XCTAssertEqual(restored.engine, .chrome)
        XCTAssertFalse(restored.isEnabled)

        let new = WebAppDescriptor(id: restored.id, name: restored.name, url: restored.url)
        XCTAssertEqual(new.engine, .chrome)
    }

    func testEachSiteKeepsItsOwnEngineAfterDecoding() throws {
        let url = try XCTUnwrap(URL(string: "https://beszel.example/"))
        let descriptors = WebAppEngine.allCases.map { engine in
            WebAppDescriptor(id: engine.rawValue, name: "Beszel", url: url, engine: engine)
        }
        let encoded = try JSONEncoder().encode(descriptors)
        let restored = try JSONDecoder().decode([WebAppDescriptor].self, from: encoded)
        XCTAssertEqual(restored, descriptors)
    }
}
