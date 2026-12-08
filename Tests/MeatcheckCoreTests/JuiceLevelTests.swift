import Foundation
import XCTest
@testable import MeatcheckCore

final class JuiceLevelTests: XCTestCase {
    func message(_ text: String, approval: Bool = false) -> ConversationMessage {
        ConversationMessage(id: UUID().uuidString, date: Date(), thread: "test", text: text, followsAssistant: approval)
    }
    var participating: [ConversationMessage] {
        [message("Why does this code need a lock?"),
         message("I suspect overlapping requests. We should keep the lock because retries can overlap. I tested the empty input edge case."),
         message("I expect two retries to leave one order. Verify that the existing result is returned."),
         message("We should reject empty identifiers because retries need a stable key. I checked the validation path.")]
    }
    func testHandoffsDrainProgressivelyThroughOrangeInsteadOfImmediatelyRed() throws {
        var messages = participating
        var previous = try XCTUnwrap(ConversationReport(messages: messages).juiceLevel)
        XCTAssertGreaterThanOrEqual(previous, 0.85)
        var levels: [Double] = []
        for _ in 0..<6 {
            messages.append(message("yes", approval: true))
            let level = try XCTUnwrap(ConversationReport(messages: messages).juiceLevel)
            XCTAssertLessThanOrEqual(level, previous); XCTAssertGreaterThanOrEqual(level, 0)
            levels.append(level); previous = level
        }
        XCTAssertGreaterThan(levels[1], 0.25, "Two approvals should be a transition, not immediately empty red")
        XCTAssertTrue(levels.contains { $0 >= 0.4 && $0 <= 0.6 })
        XCTAssertEqual(levels.last, 0)
    }
    func testRealParticipationRefillsAndWeakOrRepeatedPhrasesCannotFillGreen() throws {
        var messages = (0..<6).map { _ in message("Please implement the feature.") }
        XCTAssertEqual(ConversationReport(messages: messages).juiceLevel, 0)
        messages += participating.suffix(3)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(ConversationReport(messages: messages).juiceLevel), 0.85)
        let weak = (0..<6).map { _ in message("Why does this code need a lock?") }
        XCTAssertLessThanOrEqual(try XCTUnwrap(ConversationReport(messages: weak).juiceLevel), 0.7)
        let repeats = (0..<6).map { _ in participating[1] }
        XCTAssertLessThanOrEqual(try XCTUnwrap(ConversationReport(messages: repeats).juiceLevel), 0.7)
    }
    func testMissingOrUnrecognizedEvidenceIsUnscoredAndTimeDoesNotDrain() {
        XCTAssertNil(ConversationReport(messages: []).juiceLevel)
        XCTAssertNil(ConversationReport(messages: [participating[0]]).juiceLevel)
        XCTAssertNil(ConversationReport(messages: [message("unlocked"), message("thanks")]).juiceLevel)
        XCTAssertNil(ConversationReport(messages: participating, complete: false).juiceLevel)
        let first = ConversationReport(messages: participating, scannedAt: Date())
        let later = ConversationReport(messages: participating, scannedAt: Date().addingTimeInterval(3600))
        XCTAssertEqual(first.juiceLevel, later.juiceLevel)
    }
}
