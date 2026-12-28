import Foundation
import XCTest
@testable import MeatcheckCore

final class AIQuizTests: XCTestCase {
    let text = """
    def retry(attempts, override):
        if attempts >= 3:
            return False
        return True if override is None else override
    """
    func context() -> AIQuizContext {
        let session = WorkSession(projectPath: "/project")
        return AIQuizContext(session: session, codeContext: "code-hash", messageIDs: ["one", "two"],
            chats: [QuizChatExcerpt(id: "one", text: "Why do we stop retries after three failures?")],
            code: [QuizCodeExcerpt(path: "retry.py", text: text)], createdAt: Date())
    }
    func response(context: AIQuizContext) throws -> Data {
        let questions: [[String: Any]] = [
            ["prompt": "What happens after three failed attempts?", "source_path": "retry.py", "source_excerpt": "if attempts >= 3:\n        return False", "options": ["Retries stop.", "Retries continue forever.", "The count resets.", "An order is deleted."], "correct_index": 0, "explanation": "The condition includes three and returns False immediately."],
            ["prompt": "What result is used when override is None?", "source_path": "retry.py", "source_excerpt": "return True if override is None else override", "options": ["True is returned.", "False is always returned.", "None is returned.", "The function raises an error."], "correct_index": 0, "explanation": "With None, the conditional selects True as the default."],
            ["prompt": "What does an explicit false override do below the retry limit?", "source_path": "retry.py", "source_excerpt": "return True if override is None else override", "options": ["Returns the false override.", "Always retries.", "Increases the limit.", "Resets attempts to zero."], "correct_index": 0, "explanation": "A non-None override is used directly, including False."]]
        return try JSONSerialization.data(withJSONObject: ["topic": "Retry limits and explicit overrides", "insufficient_context": false, "questions": questions])
    }
    func testContextCanBeSelectedAndDoesNotExportLocalIdentifiers() {
        let full = context(), selected = full.selecting(chats: ["one"], paths: [])
        XCTAssertEqual(selected.code.count, 0); XCTAssertEqual(selected.messageIDs, full.messageIDs)
        XCTAssertFalse(full.prompt.contains("/project")); XCTAssertFalse(full.prompt.contains("code-hash"))
        XCTAssertTrue(full.prompt.contains("retry.py"))
    }
    func testGeneratedQuestionsRequireGroundingAndFourDistinctChoices() throws {
        let ctx = context(), data = try response(context: ctx)
        let quiz = try AIQuizOutput.validate(data, context: ctx, model: "fixture-model")
        XCTAssertEqual(quiz.questions.count, 3); XCTAssertEqual(quiz.model, "fixture-model")
        XCTAssertEqual(quiz.topic, "Retry limits and explicit overrides")
        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        var questions = object["questions"] as! [[String: Any]]
        questions[0]["source_path"] = "secret.py"; object["questions"] = questions
        XCTAssertThrowsError(try AIQuizOutput.validate(JSONSerialization.data(withJSONObject: object), context: ctx, model: "fixture"))
        questions[0]["source_path"] = "retry.py"; questions[0]["source_excerpt"] = "A code excerpt that doesn't exist in the selected context."; object["questions"] = questions
        XCTAssertThrowsError(try AIQuizOutput.validate(JSONSerialization.data(withJSONObject: object), context: ctx, model: "fixture"))
        questions[0]["source_excerpt"] = text; questions[0]["options"] = ["same", "same", "other", "third"]; object["questions"] = questions
        XCTAssertThrowsError(try AIQuizOutput.validate(JSONSerialization.data(withJSONObject: object), context: ctx, model: "fixture"))
        questions[0]["options"] = ["a", "b", "c", "d"]; questions[0]["correct_index"] = 4; object["questions"] = questions
        XCTAssertThrowsError(try AIQuizOutput.validate(JSONSerialization.data(withJSONObject: object), context: ctx, model: "fixture"))
        object["insufficient_context"] = true; object["questions"] = []
        XCTAssertThrowsError(try AIQuizOutput.validate(JSONSerialization.data(withJSONObject: object), context: ctx, model: "fixture"))
    }
    func testOnlySelectedSourcesCanGroundQuestionsAndCredentialsAreRedacted() throws {
        let full = context(), withoutSource = full.selecting(chats: ["one"], paths: [])
        XCTAssertThrowsError(try AIQuizOutput.validate(response(context: full), context: withoutSource, model: "fixture"))
        XCTAssertEqual(AIQuizContextBuilder.redact("Authorization: Bearer fixture.example.secret"), "[REDACTED CREDENTIAL]")
        XCTAssertTrue(AIQuizContextBuilder.redact("-----BEGIN PRIVATE KEY-----\nfixture\n-----END PRIVATE KEY-----").contains("[REDACTED"))
    }
    func testContextBuilderReadsOtherLanguagesAndSkipsOutsideSymlinksAndBinary() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        try Data(text.utf8).write(to: root.appendingPathComponent("retry.py"))
        try Data([0, 1, 2]).write(to: root.appendingPathComponent("binary.py"))
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("outside.py").path, withDestinationPath: "/etc/hosts")
        let changes = ["retry.py", "binary.py", "outside.py"].map { FileChange(path: $0, patch: "", fingerprint: $0) }
        let report = ConversationReport(messages: [ConversationMessage(id: "1", date: Date(), thread: "t", text: "Please fix retry limits."), ConversationMessage(id: "2", date: Date(), thread: "t", text: "Can you implement this retry behavior?")])
        let value = try AIQuizContextBuilder.build(session: WorkSession(projectPath: root.path), report: report, snapshot: RepositorySnapshot(changes: changes, totalCount: 3, branch: "main"))
        XCTAssertEqual(value.code.map(\.path), ["retry.py"])
        XCTAssertLessThanOrEqual(value.characterCount, 22000)
    }

    func testTranscriptCodeExtractorReadsClaudeAndCodexEditsWithoutTouchingDocuments() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("meatcheck-transcript-code-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        // Project path inside a simulated Documents folder that does not even exist on disk.
        let projectPath = tmp.appendingPathComponent("Documents/demo-app").path
        let claudeRoot = tmp.appendingPathComponent(".claude/projects")
        let slugDir = claudeRoot.appendingPathComponent(AgentSessionFiles.claudeSlug(projectPath))
        let codexDir = tmp.appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at: slugDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)

        let claudeRecord: [String: Any] = [
            "type": "assistant",
            "cwd": projectPath,
            "timestamp": Date().ISO8601Format(),
            "message": [
                "role": "assistant",
                "content": [[
                    "type": "tool_use",
                    "name": "Edit",
                    "input": [
                        "file_path": projectPath + "/Sources/Retry.swift",
                        "new_string": "func retry(attempts: Int) -> Bool {\n    let key = \"sk-ant-api03-secret1234567890123456\"\n    return attempts < 3 && !key.isEmpty\n}",
                    ],
                ]],
            ],
        ]
        var claudeData = try JSONSerialization.data(withJSONObject: claudeRecord); claudeData.append(10)
        try claudeData.write(to: slugDir.appendingPathComponent("session.jsonl"))

        let patch = """
        *** Begin Patch
        *** Update File: scripts/check.py
        @@
        +def verify_limit(count):
        +    if count >= 3:
        +        return False
        +    return True
        *** End Patch
        """
        let meta = try JSONSerialization.data(withJSONObject: ["type": "session_meta", "timestamp": Date().ISO8601Format(), "payload": ["cwd": projectPath, "source": "cli"]])
        let call = try JSONSerialization.data(withJSONObject: ["type": "response_item", "timestamp": Date().ISO8601Format(), "payload": ["type": "custom_tool_call", "name": "apply_patch", "input": patch]])
        try (meta + Data([10]) + call + Data([10])).write(to: codexDir.appendingPathComponent("codex.jsonl"))

        let sources = [
            ConversationSource(agent: .claude, directory: claudeRoot),
            ConversationSource(agent: .codex, directory: codexDir),
        ]
        let snapshot = TranscriptCodeExtractor.extract(sources: sources, projectPath: projectPath)
        XCTAssertTrue(snapshot.codeContext.hasPrefix("transcript:"))
        XCTAssertEqual(Set(snapshot.excerpts.map(\.path)), ["Sources/Retry.swift", "scripts/check.py"])

        let report = ConversationReport(messages: [
            ConversationMessage(id: "1", date: Date(), thread: "t", text: "Fix retry limit handling."),
            ConversationMessage(id: "2", date: Date(), thread: "t", text: "Check verify_limit boundary."),
        ])
        let context = try AIQuizContextBuilder.build(session: WorkSession(projectPath: projectPath), report: report, transcript: snapshot)
        XCTAssertEqual(context.code.count, 2)
        XCTAssertFalse(context.prompt.contains("Documents/demo-app"), "Full Documents path must never leave the Mac")
        XCTAssertFalse(context.prompt.contains("sk-ant-api03-secret"), "Credentials must be redacted")
    }
}
