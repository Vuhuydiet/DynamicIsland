import XCTest
@testable import DynamicIsland

final class OrcaPromptTests: XCTestCase {
    private func fixture(multiple: Bool = false) throws -> OrcaPrompt {
        let json = #"""
        {
          "target": {"environment":"sample-host","sessionId":"sample-chat","epoch":"epoch-a",
                     "fence":8,"itemId":"question-1","revision":3,"kind":"question"},
          "questions": [
            {"id":"theme","question":"Pick a theme","multiSelect":\#(multiple),
             "options":[{"id":"sky","label":"Sky"},{"id":"sand","label":"Sand"}],
             "freeTextQuestionId":"theme"}
          ]
        }
        """#
        return try JSONDecoder().decode(OrcaPrompt.self, from: Data(json.utf8))
    }

    func testSingleChoiceCanChangeAndClearWithoutCreatingAnEmptyReply() throws {
        let prompt = try fixture()
        XCTAssertTrue(prompt.supported)
        let question = try XCTUnwrap(prompt.questions.first)
        var choice = OrcaPrompt.Choice()
        XCTAssertNil(prompt.reply(for: [:]))
        choice.toggle("sky", in: question)
        choice.toggle("sand", in: question)
        let reply = try XCTUnwrap(prompt.reply(for: [question.id: choice]))
        XCTAssertEqual(reply.target, prompt.target)
        XCTAssertEqual(reply.answers.first?.questionId, "theme")
        XCTAssertEqual(reply.answers.first?.optionIds, ["sand"])
        choice.toggle("sand", in: question)
        XCTAssertNil(prompt.reply(for: [question.id: choice]))
    }

    func testTypingReplacesSingleChoiceAndPickingAgainClearsTheText() throws {
        let prompt = try fixture()
        let question = try XCTUnwrap(prompt.questions.first)
        var choice = OrcaPrompt.Choice()
        choice.toggle("sky", in: question)
        choice.type("Fern", in: question)
        let typed = try XCTUnwrap(prompt.reply(for: [question.id: choice])?.answers.first)
        XCTAssertEqual(typed.optionIds, [])
        XCTAssertEqual(typed.other, "Fern")
        choice.toggle("sand", in: question)
        let picked = try XCTUnwrap(prompt.reply(for: [question.id: choice])?.answers.first)
        XCTAssertEqual(picked.optionIds, ["sand"])
        XCTAssertNil(picked.other)
    }

    func testMultiplePicksKeepDisplayOrderAndAllowAdditionalText() throws {
        let prompt = try fixture(multiple: true)
        let question = try XCTUnwrap(prompt.questions.first)
        var choice = OrcaPrompt.Choice()
        choice.toggle("sand", in: question)
        choice.toggle("sky", in: question)
        choice.type("Fern", in: question)
        let answer = try XCTUnwrap(prompt.reply(for: [question.id: choice])?.answers.first)
        XCTAssertEqual(answer.optionIds, ["sky", "sand"])
        XCTAssertEqual(answer.other, "Fern")
    }

    func testUnknownOptionsAndBlankAnswersCannotBeSubmitted() throws {
        let prompt = try fixture()
        let question = try XCTUnwrap(prompt.questions.first)
        var choice = OrcaPrompt.Choice()
        choice.toggle("removed-option", in: question)
        XCTAssertNil(prompt.reply(for: [question.id: choice]))
        choice.type("  \n", in: question)
        XCTAssertNil(prompt.reply(for: [question.id: choice]))
    }
}
