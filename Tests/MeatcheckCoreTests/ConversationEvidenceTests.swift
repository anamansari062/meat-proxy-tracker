import Foundation
import XCTest
@testable import MeatcheckCore

final class ConversationEvidenceTests: XCTestCase {
    let now = ISO8601DateFormatter().date(from: "2026-10-22T13:00:00Z")!
    func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    func record(_ type: String, _ payload: [String: Any], minute: Int = 1) -> Data {
        let date = now.addingTimeInterval(Double(minute - 60) * 60)
        var data = try! JSONSerialization.data(withJSONObject: ["type": type, "timestamp": date.ISO8601Format(), "payload": payload])
        data.append(10); return data
    }
    func meta(_ cwd: String = "/project", source: Any = "cli") -> Data {
        record("session_meta", ["cwd": cwd, "id": "thread", "source": source])
    }
    func user(_ text: String, minute: Int = 1) -> Data {
        record("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]], minute: minute)
    }
    func assistant(minute: Int = 1) -> Data {
        record("response_item", ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "I suspect the cache because the tests fail. Shall I change it?"]]], minute: minute)
    }
    func start(_ id: String, minute: Int = 1) -> Data { record("event_msg", ["type": "task_started", "turn_id": id], minute: minute) }
    func write(_ contents: Data, to file: URL) throws { try contents.write(to: file) }
    func append(_ contents: Data, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file); defer { try? handle.close() }
        try handle.seekToEnd(); try handle.write(contentsOf: contents)
    }
    func message(_ text: String, follows: Bool = false, id: String = UUID().uuidString) -> ConversationMessage {
        ConversationMessage(id: id, date: now, thread: "test", text: text, followsAssistant: follows)
    }

    func testRulesDistinguishParticipationFromDelegationAndQuotedCode() {
        XCTAssertEqual(ConversationRules.signals(in: "Please implement the feature."), [])
        XCTAssertEqual(ConversationRules.signals(in: "yes"), [])
        XCTAssertTrue(ConversationRules.signals(in: "Why does this operation need a lock?").contains(.investigation))
        XCTAssertTrue(ConversationRules.signals(in: "I suspect the race condition happens before the lock.").contains(.hypothesis))
        XCTAssertTrue(ConversationRules.signals(in: "Keep it local because I don't want to upload my chats.").contains(.decision))
        XCTAssertTrue(ConversationRules.signals(in: "We need local analysis instead of screen access.").contains(.constraint))
        XCTAssertTrue(ConversationRules.signals(in: "That won't work with simultaneous requests.").contains(.challenge))
        XCTAssertTrue(ConversationRules.signals(in: "I tested the empty input edge case and it fails.").contains(.verification))
        XCTAssertEqual(ConversationRules.signals(in: "```swift\n// I suspect the race condition because tests fail\n```\n> Why does this fail?\nPlease implement it."), [])
        XCTAssertEqual(ConversationRules.clean("<environment_context>I suspect a race</environment_context>\n<in-app-browser-context>why does this fail?</in-app-browser-context>\n## My request:\nPlease implement it."), "Please implement it.")
        XCTAssertEqual(ConversationRules.clean("# AGENTS.md instructions for /project\nI suspect tests fail"), "")
    }
    func testQuestionRepliesCreditOnlyTheSubmittedAnswer() {
        let wrapper = #"<send_user_message_question_reply>[{"question":"Why does this fail? I suspect a race condition because tests fail.","answer":"unlocked"}]</send_user_message_question_reply>"#
        XCTAssertEqual(ConversationRules.clean(wrapper), "unlocked")
        XCTAssertEqual(ConversationRules.signals(in: wrapper), [])
        let answer = #"<send_user_message_question_reply>[{"question":"Choose a direction","answer":"We should use a lock because two requests overlap."}]</send_user_message_question_reply>"#
        XCTAssertTrue(ConversationRules.signals(in: answer).contains(.decision))
        XCTAssertEqual(ConversationRules.clean("<send_user_message_question_reply>invalid</send_user_message_question_reply>"), "")
    }
    func testMoodNeedsVariedEvidenceAcrossMessagesAndNeverPenalizesSilence() {
        let question = message("Why does the code need a lock?")
        XCTAssertEqual(ConversationReport(messages: [question]).mood, .observing)
        XCTAssertEqual(ConversationReport(messages: [question, question]).mood, .cruise)
        let reasoning = message("I suspect a race condition. We should use the lock because two calls overlap.")
        XCTAssertEqual(ConversationReport(messages: [question, reasoning]).mood, .cruise)
        let verification = message("I tested the empty input edge case and it fails.")
        let prediction = message("I expect a second retry to return the existing order. We should keep the key because retries overlap.")
        XCTAssertEqual(ConversationReport(messages: [question, reasoning, verification, prediction]).mood, .driving)
        XCTAssertEqual(ConversationReport(messages: [question, reasoning], complete: false).mood, .observing)
        XCTAssertEqual(ConversationReport(messages: (0..<12).map { _ in message("Please implement the feature.") }).mood, .passenger)
        XCTAssertEqual(ConversationReport(messages: []).mood, .observing)
    }
    func testBriefApprovalsRequireAssistantContextAndTwoInARow() {
        XCTAssertEqual(ConversationReport(messages: (0..<4).map { _ in message("yes") }).mood, .observing)
        let approvals = (0..<4).map { _ in message("Yes, please!", follows: true) }
        XCTAssertEqual(ConversationReport(messages: Array(approvals.prefix(1))).mood, .observing)
        XCTAssertEqual(ConversationReport(messages: approvals).mood, .passenger)
        XCTAssertEqual(ConversationReport(messages: approvals + [message("Why does this need a lock?")]).mood, .passenger)
        XCTAssertFalse(ConversationRules.isBriefApproval("Okay, keep it local because these chats are private."))
    }
    func testProjectAndRoleScopeExcludeSiblingAndSubagentAndInjectedMessages() async throws {
        let directory = try temporaryDirectory()
        try write(meta() + user("Why does this need a lock?"), to: directory.appendingPathComponent("main.jsonl"))
        try write(meta("/project/src") + user("I tested the empty input edge case."), to: directory.appendingPathComponent("child.jsonl"))
        try write(meta("/project-other") + user("I suspect a race condition."), to: directory.appendingPathComponent("sibling.jsonl"))
        try write(meta(source: ["subagent": ["other": "guardian"]]) + user("I suspect a race condition."), to: directory.appendingPathComponent("agent.jsonl"))
        try write(meta() + assistant() + record("response_item", ["type": "message", "role": "developer", "content": [["type": "input_text", "text": "I suspect a race condition."]]]) + user("<environment_context>We need a local test because the race condition fails.</environment_context>"), to: directory.appendingPathComponent("injected.jsonl"))
        let report = try await ConversationHistoryReader().poll(directory: directory, projectPath: "/project", at: now)
        XCTAssertTrue(report.complete); XCTAssertEqual(report.messages.count, 2)
        XCTAssertFalse(report.messages.contains { $0.text.contains("I suspect") })
    }
    func testIncrementalReaderDeduplicatesFormatsKeepsPartialLinesAndRespectsCwdChanges() async throws {
        let directory = try temporaryDirectory(), file = directory.appendingPathComponent("main.jsonl")
        let text = "Why does this code need a lock?"
        try write(meta() + start("turn") + record("event_msg", ["type": "user_message", "message": text]) + user(text), to: file)
        let reader = ConversationHistoryReader()
        let first = try await reader.poll(directory: directory, projectPath: "/project", at: now)
        XCTAssertEqual(first.messages.count, 1)
        let second = try await reader.poll(directory: directory, projectPath: "/project", at: now)
        XCTAssertEqual(second.messages.count, 1)
        let next = user("I tested the empty input edge case.", minute: 2)
        try append(Data(next.prefix(next.count / 2)), to: file)
        let partial = try await reader.poll(directory: directory, projectPath: "/project", at: now)
        XCTAssertEqual(partial.messages.count, 1)
        try append(Data(next.dropFirst(next.count / 2)), to: file)
        try append(record("turn_context", ["cwd": "/unrelated", "turn_id": "other"]) + user("I suspect a race condition.", minute: 3), to: file)
        let final = try await reader.poll(directory: directory, projectPath: "/project", at: now)
        XCTAssertEqual(final.messages.count, 2)
    }
    func testApprovalsSurviveTurnBoundariesAndExclusionRecomputesColor() async throws {
        let directory = try temporaryDirectory(), file = directory.appendingPathComponent("main.jsonl")
        var data = meta()
        for i in 1...4 { data += assistant(minute: i) + start("turn-\(i)", minute: i) + user("yes", minute: i) }
        try write(data, to: file)
        let reader = ConversationHistoryReader()
        let report = try await reader.poll(directory: directory, projectPath: "/project", at: now)
        XCTAssertEqual(report.messages.count, 4); XCTAssertEqual(report.mood, .passenger)
        let excluded = try await reader.poll(directory: directory, projectPath: "/project", excluding: Set(report.messages.prefix(3).map(\.id)), at: now)
        XCTAssertEqual(excluded.messages.count, 1); XCTAssertEqual(excluded.excludedCount, 3)
        XCTAssertNotEqual(excluded.mood, .passenger)
    }
    func testWindowIsBoundedMalformedHistoryIsNeutralAndTruncationDropsOldEvidence() async throws {
        let directory = try temporaryDirectory(), file = directory.appendingPathComponent("main.jsonl")
        var data = meta()
        data += user("I suspect a race condition.", minute: -11000)
        for i in 1...20 { data += start("turn-\(i)", minute: i) + user("Why does request \(i) need a lock?", minute: i) }
        try write(data, to: file)
        let reader = ConversationHistoryReader()
        let report = try await reader.poll(directory: directory, projectPath: "/project", at: now)
        XCTAssertEqual(report.messages.count, 12); XCTAssertTrue(report.complete)
        XCTAssertFalse(report.messages.contains { $0.text.contains("suspect") })
        try append(Data("bad record\n".utf8), to: file)
        let bad = try await reader.poll(directory: directory, projectPath: "/project", at: now)
        XCTAssertFalse(bad.complete); XCTAssertEqual(bad.mood, .observing)
        try write(meta() + user("Please implement the feature."), to: file)
        let replaced = try await reader.poll(directory: directory, projectPath: "/project", at: now)
        XCTAssertEqual(replaced.messages.count, 1); XCTAssertTrue(replaced.complete)
    }
    func testStrictModeDoesNotRewardConstraintsQuestionsOrRepeatedBoilerplate() {
        let weak = ["We need a smaller widget.", "Why does it have a menu?", "Keep it local instead of uploading it.", "We want a demo mode."]
        XCTAssertEqual(ConversationReport(messages: weak.map { message($0) }).mood, .cruise)
        XCTAssertTrue(ConversationRules.signals(in: "Use local logs instead of a server.").isEmpty)
        let repeated = (0..<6).map { _ in message("I expect this to work because the lock prevents races. I tested the empty input edge case.") }
        XCTAssertEqual(ConversationReport(messages: repeated).substantiveCount, 1)
        XCTAssertNotEqual(ConversationReport(messages: repeated).mood, .driving)
        let handoffs = ["Please implement the feature.", "Can you add a menu?", "Just fix the bug."]
        XCTAssertEqual(ConversationReport(messages: handoffs.map { message($0) }).mood, .passenger)
        XCTAssertEqual(ConversationReport(messages: [message("unlocked"), message("thanks")]).mood, .observing)
    }
    func testOldHistoryDefaultsToOptOutAndPersistsOnlyPreferencesAndExcludedHashes() throws {
        let decoder = JSONDecoder()
        let old = try decoder.decode(AppData.self, from: Data(#"{"schemaVersion":1,"sessions":[],"reminderMinutes":10,"alwaysOnTop":false,"codexDirectory":"/logs"}"#.utf8))
        XCTAssertTrue(old.quizRecords.isEmpty); XCTAssertTrue(old.enabledConversationProjects.isEmpty); XCTAssertTrue(old.excludedConversationMessages.isEmpty)
        XCTAssertEqual(old.reminderMinutes, 10); XCTAssertFalse(old.alwaysOnTop)
        var data = old; data.enabledConversationProjects = ["/project"]; data.excludedConversationMessages = ["sha256-id"]
        let encoded = try JSONEncoder().encode(data)
        let restored = try decoder.decode(AppData.self, from: encoded)
        XCTAssertEqual(restored.enabledConversationProjects, ["/project"])
        XCTAssertEqual(restored.excludedConversationMessages, ["sha256-id"])
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("messages"))
    }
}
