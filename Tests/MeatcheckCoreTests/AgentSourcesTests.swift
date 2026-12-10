import Foundation
import XCTest
@testable import MeatcheckCore

final class AgentSourcesTests: XCTestCase {
    let now = ISO8601DateFormatter().date(from: "2026-12-10T13:00:00Z")!
    func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    func stamp(_ minute: Int) -> String { now.addingTimeInterval(Double(minute - 60) * 60).ISO8601Format() }
    func jsonl(_ records: [[String: Any]]) -> Data {
        records.reduce(into: Data()) { data, record in
            data.append(try! JSONSerialization.data(withJSONObject: record)); data.append(10)
        }
    }
    func makeProject(_ root: URL, _ name: String = "my app") throws -> String {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return ProjectScope.canonical(url.path)
    }
    func claudeUser(_ text: Any, cwd: String, minute: Int, origin: String? = "human", extra: [String: Any] = [:]) -> [String: Any] {
        var record: [String: Any] = ["type": "user", "cwd": cwd, "sessionId": "claude-session", "promptId": UUID().uuidString,
                                     "uuid": UUID().uuidString, "timestamp": stamp(minute), "isSidechain": false,
                                     "message": ["role": "user", "content": text]]
        if let origin { record["turnOrigin"] = origin }
        return record.merging(extra) { $1 }
    }
    func claudeAssistant(cwd: String, minute: Int, blocks: [[String: Any]] = [["type": "text", "text": "Shall I change it?"]]) -> [String: Any] {
        ["type": "assistant", "cwd": cwd, "sessionId": "claude-session", "uuid": UUID().uuidString, "timestamp": stamp(minute),
         "isSidechain": false, "message": ["role": "assistant", "content": blocks]]
    }
    func writeClaude(_ records: [[String: Any]], root: URL, cwd: String, file: String = "session.jsonl") throws {
        let target = root.appendingPathComponent(AgentSessionFiles.claudeSlug(cwd), isDirectory: true).appendingPathComponent(file)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jsonl(records).write(to: target)
    }

    func testClaudeSlugMatchesClaudeCodeFolderNames() {
        XCTAssertEqual(AgentSessionFiles.claudeSlug("/Users/a/.codex/All Perps"), "-Users-a--codex-All-Perps")
    }

    func testClaudeCountsOnlyHumanPromptsFromThisProject() async throws {
        let base = try temporaryDirectory(), project = try makeProject(base), other = try makeProject(base, "other")
        let root = base.appendingPathComponent("claude-projects")
        try writeClaude([
            ["type": "custom-title", "customTitle": "I suspect this title is not a message", "sessionId": "claude-session"],
            claudeUser("I suspect the cache because tests fail. Verify that the eviction runs.", cwd: project, minute: 1),
            claudeAssistant(cwd: project, minute: 2, blocks: [["type": "thinking", "thinking": "private"], ["type": "tool_use", "name": "Bash"]]),
            claudeUser([["type": "tool_result", "content": "I suspect tool output is not the user"]], cwd: project, minute: 3),
            claudeUser("I tested a meta record because hooks inject them.", cwd: project, minute: 4, extra: ["isMeta": true]),
            claudeUser("<task-notification>I suspect a background task</task-notification>", cwd: project, minute: 5, origin: "task_notification"),
            claudeUser("I expect a subagent prompt to be skipped because it is a sidechain.", cwd: project, minute: 6, extra: ["isSidechain": true]),
            claudeUser("A legacy hook prompt that I tested because of the system source.", cwd: project, minute: 7, origin: nil, extra: ["promptSource": "system"]),
            claudeUser("I suspect the other folder because it is unrelated.", cwd: other, minute: 8),
            claudeUser([["type": "text", "text": "<system-reminder>I tested the reminder</system-reminder>\nWhy does this need a lock?"]], cwd: project, minute: 9),
            claudeAssistant(cwd: project, minute: 10),
            claudeUser("yes", cwd: project, minute: 11, origin: nil),
            claudeUser("I suspect a script because it runs headless.", cwd: project, minute: 12, origin: "sdk", extra: ["entrypoint": "sdk-cli"]),
            claudeUser("I expect the host app prompt to count because a person typed it.", cwd: project, minute: 13, origin: "sdk", extra: ["entrypoint": "t3-code"]),
            claudeUser("Injected by the host because it is synthetic.", cwd: project, minute: 14, origin: "host_synthetic", extra: ["entrypoint": "t3-code"]),
        ], root: root, cwd: project)
        // Transcripts of other projects and subagents are never opened.
        try writeClaude([claudeUser("I suspect another project because it is separate.", cwd: other, minute: 1)], root: root, cwd: other)
        try writeClaude([claudeUser("I suspect a subagent because it runs alone.", cwd: project, minute: 2)], root: root, cwd: project, file: "claude-session/subagents/agent.jsonl")

        let report = try await ConversationHistoryReader().poll(sources: [ConversationSource(agent: .claude, directory: root)], projectPath: project, at: now)
        XCTAssertTrue(report.complete)
        XCTAssertEqual(report.messages.map(\.text), ["I suspect the cache because tests fail. Verify that the eviction runs.", "Why does this need a lock?", "yes",
                                                      "I expect the host app prompt to count because a person typed it."])
        XCTAssertEqual(Set(report.messages.map(\.agent)), [.claude])
        XCTAssertEqual(report.messages.map(\.thread), Array(repeating: "claude-session", count: 4))
        XCTAssertEqual(report.messages.map(\.contextualApproval), [false, false, true, false], "Only replies after visible assistant text are approvals")
    }

    func testOversizedClaudeRecordIsSkippedWithoutBlockingTheColor() async throws {
        let base = try temporaryDirectory(), project = try makeProject(base)
        let root = base.appendingPathComponent("claude-projects")
        let blob = String(repeating: "x", count: 9 * 1024 * 1024)
        try writeClaude([
            claudeUser([["type": "tool_result", "content": blob]], cwd: project, minute: 1),
            claudeUser("I suspect the parser because large lines arrive.", cwd: project, minute: 2),
            claudeUser("I tested it because tests fail on big files.", cwd: project, minute: 3),
        ], root: root, cwd: project)
        let report = try await ConversationHistoryReader().poll(sources: [ConversationSource(agent: .claude, directory: root)], projectPath: project, at: now)
        XCTAssertTrue(report.complete)
        XCTAssertEqual(report.messages.count, 2)
    }

    func testGeminiReadsHashedAndRecordedProjectFolders() async throws {
        let base = try temporaryDirectory(), project = try makeProject(base), other = try makeProject(base, "other")
        let tmp = base.appendingPathComponent("gemini/tmp")
        func session(_ folder: String, _ name: String, _ body: [String: Any]) throws {
            let chats = tmp.appendingPathComponent(folder).appendingPathComponent("chats")
            try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: body).write(to: chats.appendingPathComponent(name))
        }
        try session(AgentSessionFiles.sha256(project), "session-2026-12-10T12-00-aaaa.json", [
            "sessionId": "gemini-one", "projectHash": AgentSessionFiles.sha256(project), "startTime": stamp(1),
            "messages": [
                ["id": "m1", "timestamp": stamp(1), "type": "user", "content": "I suspect the retry loop because tests fail."],
                ["id": "m2", "timestamp": stamp(2), "type": "gemini", "content": "Shall I patch it?"],
                ["id": "m3", "timestamp": stamp(3), "type": "user", "content": [["text": "ok"]]],
                ["id": "m4", "timestamp": stamp(4), "type": "info", "content": "I suspect info lines are not the user"],
            ]])
        try session("recorded", "session-2026-12-10T12-05-bbbb.json", [
            "sessionId": "gemini-two", "messages": [["id": "n1", "timestamp": stamp(5), "type": "user", "content": "Why does the subfolder build differ?"]]])
        try ProjectScope.canonical(project + "/sub").write(to: tmp.appendingPathComponent("recorded/.project_root"), atomically: true, encoding: .utf8)
        try session("recorded", "session-2026-12-10T12-06-cccc.json", [
            "sessionId": "gemini-sub", "kind": "subagent", "messages": [["id": "s1", "timestamp": stamp(6), "type": "user", "content": "I suspect a subagent because it is delegated."]]])
        try session("elsewhere", "session-2026-12-10T12-07-dddd.json", [
            "sessionId": "gemini-other", "messages": [["id": "o1", "timestamp": stamp(7), "type": "user", "content": "I suspect another project because it differs."]]])
        try other.write(to: tmp.appendingPathComponent("elsewhere/.project_root"), atomically: true, encoding: .utf8)

        let reader = ConversationHistoryReader()
        let report = try await reader.poll(sources: [ConversationSource(agent: .gemini, directory: tmp)], projectPath: project, at: now)
        XCTAssertTrue(report.complete)
        XCTAssertEqual(report.messages.map(\.text), ["I suspect the retry loop because tests fail.", "ok", "Why does the subfolder build differ?"])
        XCTAssertEqual(report.messages.map(\.contextualApproval), [false, true, false])
        XCTAssertEqual(Set(report.messages.map(\.agent)), [.gemini])
        // Unchanged files are served from cache with identical IDs.
        let again = try await reader.poll(sources: [ConversationSource(agent: .gemini, directory: tmp)], projectPath: project, at: now)
        XCTAssertEqual(again.messages.map(\.id), report.messages.map(\.id))
    }

    func testSelectedSourcesMergeInTimeOrder() async throws {
        let base = try temporaryDirectory(), project = try makeProject(base)
        let codex = base.appendingPathComponent("codex-sessions"), claude = base.appendingPathComponent("claude-projects")
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
        try jsonl([
            ["type": "session_meta", "timestamp": stamp(1), "payload": ["cwd": project, "id": "codex-thread", "source": "cli"]],
            ["type": "response_item", "timestamp": stamp(2), "payload": ["type": "message", "role": "user", "content": [["type": "input_text", "text": "I suspect the lock because tests fail."]]]],
            ["type": "response_item", "timestamp": stamp(6), "payload": ["type": "message", "role": "user", "content": [["type": "input_text", "text": "I tested it because the race reappeared."]]]],
        ]).write(to: codex.appendingPathComponent("rollout.jsonl"))
        try writeClaude([claudeUser("Why does the retry happen twice?", cwd: project, minute: 4)], root: claude, cwd: project)
        let report = try await ConversationHistoryReader().poll(sources: [ConversationSource(agent: .codex, directory: codex), ConversationSource(agent: .claude, directory: claude)],
                                                                 projectPath: project, at: now)
        XCTAssertEqual(report.messages.map(\.agent), [.codex, .claude, .codex])
        XCTAssertTrue(report.complete)
        // An unreadable selected source names the agent instead of silently dropping evidence.
        do {
            _ = try await ConversationHistoryReader().poll(sources: [ConversationSource(agent: .claude, directory: base.appendingPathComponent("missing"))], projectPath: project, at: now)
            XCTFail("Missing source must throw")
        } catch let error as ConversationSourceError { XCTAssertEqual(error.agent, .claude) }
    }

    func testClaudeWrappersAndPastesAreNotTheUsersProse() {
        XCTAssertEqual(ConversationRules.clean("<pasted_content id=\"1\">I suspect pasted logs</pasted_content>\nPlease fix it."), "Please fix it.")
        XCTAssertEqual(ConversationRules.clean("<command-name>/review</command-name><command-args>x</command-args>"), "")
        XCTAssertEqual(ConversationRules.clean("[Request interrupted by user]"), "")
    }

    func testProjectCatalogsMergeByFolder() throws {
        let base = try temporaryDirectory(), shared = try makeProject(base, "shared"), claudeOnly = try makeProject(base, "claude-only")
        let state = base.appendingPathComponent(".claude.json")
        try JSONSerialization.data(withJSONObject: ["projects": [shared: [:], claudeOnly: [:], base.path + "/.t3/scratch": [:], base.path + "/Library/Application Support/x": [:],
                                                                 base.path: [:], "relative": [:]]]).write(to: state)
        let claude = try AgentProjectCatalog.claude(stateFile: state, home: base)
        XCTAssertEqual(Set(claude.map(\.path)), [shared, claudeOnly])
        let codex = AgentProject(projectID: "codex-1", name: "Shared App", path: shared)
        let merged = AgentProjectCatalog.merge([[codex], claude])
        XCTAssertEqual(merged.map(\.label), ["Shared App", "claude-only"])
        XCTAssertEqual(merged.first?.agents, [.codex, .claude])
        XCTAssertEqual(merged.last?.agents, [.claude])
        XCTAssertEqual(try AgentProjectCatalog.claude(stateFile: base.appendingPathComponent("absent.json")), [])
    }

    func testSelectedAgentsDecodeWithDefaults() throws {
        XCTAssertEqual(try JSONDecoder().decode(AppData.self, from: Data("{}".utf8)).selectedAgents, [.codex])
        XCTAssertEqual(try JSONDecoder().decode(AppData.self, from: Data(#"{"selectedAgents":["claude","future-agent"]}"#.utf8)).selectedAgents, [.claude])
        XCTAssertEqual(try JSONDecoder().decode(AppData.self, from: Data(#"{"selectedAgents":[]}"#.utf8)).selectedAgents, [.codex])
        var data = AppData(); data.selectedAgents = [.claude, .gemini]
        XCTAssertEqual(try JSONDecoder().decode(AppData.self, from: JSONEncoder().encode(data)).selectedAgents, [.claude, .gemini])
    }
}
