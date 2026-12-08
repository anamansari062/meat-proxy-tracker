import Foundation
import XCTest
@testable import MeatcheckCore

final class UnderstandingQuizTests: XCTestCase {
    let now = ISO8601DateFormatter().date(from: "2026-11-11T10:00:00Z")!
    let code = """
    func choose(count: Int, override: Bool?) -> Bool {
        guard count >= 0 else { return false }
        if count >= 3 { return false }
        return override ?? true
    }
    """
    func message(_ id: String) -> ConversationMessage { ConversationMessage(id: id, date: now, thread: "test", text: "Please implement feature \(id).") }
    var report: ConversationReport { ConversationReport(messages: [message("1"), message("2"), message("3")], scannedAt: now) }
    var session: WorkSession { WorkSession(projectPath: "/project", startedAt: now) }
    var changes: [FileChange] { [FileChange(path: "Sources/Logic.swift", patch: code, fingerprint: "v1")] }
    func quiz() throws -> UnderstandingQuiz { try XCTUnwrap(QuizBuilder.build(changes: changes, totalCount: 1, session: session, report: report, at: now)) }
    func rightAnswers(_ quiz: UnderstandingQuiz) -> [UUID: UUID] {
        Dictionary(uniqueKeysWithValues: quiz.questions.map { question in
            let answer: QuizChoice
            if question.prompt.contains("guard") { answer = question.choices.first { $0.text == "The function exits immediately with false." }! }
            else if question.prompt.contains("smallest") { answer = question.choices.first { $0.text == "3" }! }
            else { answer = question.choices.first { $0.text == "Evaluates true and uses its result." }! }
            return (question.id, answer.id)
        })
    }
    func testGroundedQuestionsGradeOnlyCompleteValidSelections() throws {
        let quiz = try quiz()
        XCTAssertEqual(quiz.questions.count, 3)
        XCTAssertTrue(quiz.questions.allSatisfy { $0.path == "Sources/Logic.swift" && code.contains($0.excerpt) })
        XCTAssertTrue(quiz.questions.allSatisfy { $0.choices.count == 4 && Set($0.choices.map(\.text)).count == 4 })
        XCTAssertNil(quiz.grade([:]))
        var answers = rightAnswers(quiz)
        XCTAssertTrue(try XCTUnwrap(quiz.grade(answers)).passed)
        let first = quiz.questions[0]
        answers[first.id] = UUID()
        XCTAssertNil(quiz.grade(answers))
        answers = rightAnswers(quiz)
        answers[first.id] = first.choices.first { $0.id != answers[first.id] }!.id
        let failed = try XCTUnwrap(quiz.grade(answers))
        XCTAssertEqual(failed.score, 2); XCTAssertFalse(failed.passed)
        XCTAssertFalse(failed.feedback.first { $0.id == first.id }!.correct)
    }
    func testRecoveryIsScopedShortLivedAndEndsWithNewContext() throws {
        let quiz = try quiz(), answers = rightAnswers(quiz)
        let outcome = try XCTUnwrap(quiz.grade(answers))
        let record = QuizRecord(quiz: quiz, outcome: outcome, at: now)
        func valid(_ at: Date, _ report: ConversationReport) -> Bool {
            record.isValid(sessionID: quiz.sessionID, projectPath: "/project", context: quiz.context, report: report, at: at)
        }
        XCTAssertTrue(valid(now, report)); XCTAssertTrue(valid(now.addingTimeInterval(899), report))
        XCTAssertFalse(valid(now.addingTimeInterval(900), report)); XCTAssertFalse(valid(now.addingTimeInterval(-1), report))
        XCTAssertTrue(valid(now, ConversationReport(messages: report.messages + [message("4"), message("5")])))
        XCTAssertFalse(valid(now, ConversationReport(messages: report.messages + [message("4"), message("5"), message("6")])))
        XCTAssertFalse(valid(now, ConversationReport(messages: report.messages, complete: false)))
        let atPass = ConversationReport(messages: report.messages + [message("4"), message("5")])
        let refreshed = QuizRecord(quiz: quiz, outcome: outcome, messageIDs: Set(atPass.messages.map(\.id)), at: now)
        XCTAssertTrue(refreshed.isValid(sessionID: quiz.sessionID, projectPath: "/project", context: quiz.context, report: ConversationReport(messages: atPass.messages + [message("6"), message("7")]), at: now))
        XCTAssertFalse(refreshed.isValid(sessionID: quiz.sessionID, projectPath: "/project", context: quiz.context, report: ConversationReport(messages: atPass.messages + [message("6"), message("7"), message("8")]), at: now))
        XCTAssertFalse(record.isValid(sessionID: UUID(), projectPath: "/project", context: quiz.context, report: report, at: now))
        XCTAssertFalse(record.isValid(sessionID: quiz.sessionID, projectPath: "/elsewhere", context: quiz.context, report: report, at: now))
        XCTAssertFalse(record.isValid(sessionID: quiz.sessionID, projectPath: "/project", context: "changed", report: report, at: now))
        var wrong = answers; let q = quiz.questions[0]; wrong[q.id] = q.choices.first { $0.id != answers[q.id] }!.id
        let failed = QuizRecord(quiz: quiz, outcome: try XCTUnwrap(quiz.grade(wrong)), at: now)
        XCTAssertFalse(failed.isValid(sessionID: quiz.sessionID, projectPath: "/project", context: quiz.context, report: report, at: now))
    }
    func testQuizRecordsPersistWithoutCodeQuestionsOrAnswers() throws {
        let quiz = try quiz(), outcome = try XCTUnwrap(quiz.grade(rightAnswers(quiz)))
        var data = AppData(); data.quizRecords = [QuizRecord(quiz: quiz, outcome: outcome, at: now)]
        let encoded = try JSONEncoder().encode(data)
        let restored = try JSONDecoder().decode(AppData.self, from: encoded)
        XCTAssertTrue(restored.quizRecords[0].passed)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("guard count"))
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("choices"))
    }
    func testNoGenericFallbackForUnknownOrUnsupportedEvidence() {
        XCTAssertNil(QuizBuilder.build(changes: changes, totalCount: 1, session: session, report: ConversationReport(messages: [])))
        XCTAssertNil(QuizBuilder.build(changes: changes, totalCount: 1, session: session, report: ConversationReport(messages: report.messages, complete: false)))
        XCTAssertNil(QuizBuilder.build(changes: changes, totalCount: 201, session: session, report: report))
        for file in ["Tests/Logic.swift", "Sources/QuizView.swift", "Logic.js"] {
            XCTAssertNil(QuizBuilder.build(changes: [FileChange(path: file, patch: code, fingerprint: "x")], totalCount: 1, session: session, report: report))
        }
        XCTAssertNil(QuizBuilder.build(changes: [FileChange(path: "Sources/Logic.swift", patch: "func empty() {}", fingerprint: "x")], totalCount: 1, session: session, report: report))
    }
    func testCommentsStringsAndDeletedBranchesNeverBecomeQuestions() {
        for fake in ["/*\n\(code)\n*/", "let text = \"\"\"\n\(code)\n\"\"\"", code.components(separatedBy: .newlines).map { "// " + $0 }.joined(separator: "\n"), code.components(separatedBy: .newlines).map { "-" + $0 }.joined(separator: "\n")] {
            XCTAssertNil(QuizBuilder.build(changes: [FileChange(path: "Logic.swift", patch: fake, fingerprint: "x")], totalCount: 1, session: session, report: report))
        }
        let nested = "/* outer /* nested */\n\(code)\n*/"
        XCTAssertNil(QuizBuilder.build(changes: [FileChange(path: "Logic.swift", patch: nested, fingerprint: "x")], totalCount: 1, session: session, report: report))
    }
    func testContextHashChangesWhenCodeChangesButNotWhenFileOrderChanges() {
        let other = FileChange(path: "b.swift", patch: "x", fingerprint: "b")
        XCTAssertEqual(QuizBuilder.context(changes: changes + [other], totalCount: 2), QuizBuilder.context(changes: [other] + changes, totalCount: 2))
        XCTAssertNotEqual(QuizBuilder.context(changes: changes, totalCount: 1), QuizBuilder.context(changes: [FileChange(path: changes[0].path, patch: code, fingerprint: "v2")], totalCount: 1))
    }
}
