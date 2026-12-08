// Exercises real app-state recovery using an isolated Git project and synthetic Codex logs.
import AppKit
import Foundation
import MeatcheckCore

@main
struct VerifyQuiz {
    @MainActor static func main() async throws {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--data-directory"), args.indices.contains(index + 1) else { fatalError("Pass an isolated .build directory") }
        let directory = URL(fileURLWithPath: args[index + 1]).standardizedFileURL
        precondition(directory.path.hasPrefix(FileManager.default.currentDirectoryPath + "/.build/"))
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = directory.appendingPathComponent("project"), logs = directory.appendingPathComponent("logs")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let git = Process(); git.executableURL = URL(fileURLWithPath: "/usr/bin/git"); git.arguments = ["-C", root.path, "init", "-q"]
        git.standardOutput = FileHandle.nullDevice; git.standardError = FileHandle.nullDevice; try git.run(); git.waitUntilExit(); precondition(git.terminationStatus == 0)
        let code = """
        func choose(count: Int, override: Bool?) -> Bool {
            guard count >= 0 else { return false }
            if count >= 3 { return false }
            return override ?? true
        }
        """
        let source = root.appendingPathComponent("Logic.swift")
        try Data(code.utf8).write(to: source)
        let old = Date().addingTimeInterval(-120), log = logs.appendingPathComponent("fixture.jsonl")
        func record(_ type: String, _ payload: [String: Any], date: Date) throws -> Data {
            var data = try JSONSerialization.data(withJSONObject: ["type": type, "timestamp": date.ISO8601Format(), "payload": payload]); data.append(10); return data
        }
        func user(_ number: Int, date: Date) throws -> Data {
            try record("event_msg", ["type": "task_started", "turn_id": "request-\(number)"], date: date) +
            record("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": "Please implement feature \(number)."]]], date: date)
        }
        var content = try record("session_meta", ["cwd": root.path, "id": "fixture", "source": "cli", "timestamp": old.ISO8601Format()], date: old)
        for i in 1...3 { content += try user(i, date: old.addingTimeInterval(Double(i))) }
        content += try record("event_msg", ["type": "token_count", "info": ["total_token_usage": ["total_tokens": 100]]], date: old)
        try content.write(to: log)
        var fixture = AppData(); let session = WorkSession(projectPath: root.path)
        fixture.sessions = [session]; fixture.activeSessionID = session.id; fixture.codexDirectory = logs.path
        fixture.enabledConversationProjects = [ProjectScope.canonical(root.path)]
        let history = HistoryStore(file: directory.appendingPathComponent("history.json")); try history.save(fixture)
        func connect(_ store: AppStore) async throws {
            store.resume()
            for _ in 0..<100 where !store.usageStatus.hasPrefix("Connected") { try await Task.sleep(nanoseconds: 50_000_000) }
            for _ in 0..<100 where store.conversation == nil { await store.refreshConversation(force: true); try await Task.sleep(nanoseconds: 20_000_000) }
            precondition(store.conversation?.mood == .passenger && store.mood == .passenger)
        }
        func rightAnswers(_ quiz: UnderstandingQuiz) -> [UUID: UUID] {
            Dictionary(uniqueKeysWithValues: quiz.questions.map { q in
                let text = q.prompt.contains("guard") ? "The function exits immediately with false." : (q.prompt.contains("smallest") ? "3" : "Evaluates true and uses its result.")
                return (q.id, q.choices.first { $0.text == text }!.id)
            })
        }
        let first = AppStore(); try await connect(first); await first.beginQuiz()
        let quiz = first.quiz!; await first.submitQuiz([:]); precondition(first.data.quizRecords.isEmpty)
        var wrong = rightAnswers(quiz); let q = quiz.questions[0]; wrong[q.id] = q.choices.first { $0.id != wrong[q.id] }!.id
        await first.submitQuiz(wrong)
        precondition(first.quizOutcome?.score == 2 && first.activeRecovery == nil && first.mood == .passenger && first.quizCooldown > 0)
        await first.beginQuiz(); precondition(first.quiz?.id == quiz.id, "Cooldown did not block immediate retry")
        // Advance the persisted fixture clock without waiting a minute or touching real app data.
        var saved = try JSONSerialization.jsonObject(with: Data(contentsOf: history.file)) as! [String: Any]
        var records = saved["quizRecords"] as! [[String: Any]]
        records[0]["completedAt"] = Date().addingTimeInterval(-61).ISO8601Format(); saved["quizRecords"] = records
        try JSONSerialization.data(withJSONObject: saved).write(to: history.file)
        let store = AppStore(); try await connect(store); await store.beginQuiz()
        let stale = store.quiz!; try Data((code + "\n// changed while answering\n").utf8).write(to: source)
        await store.submitQuiz(rightAnswers(stale))
        precondition(store.quiz == nil && store.quizError != nil && store.data.quizRecords.count == 1 && store.activeRecovery == nil)
        await store.beginQuiz(); await store.submitQuiz(rightAnswers(store.quiz!))
        precondition(store.quizOutcome?.passed == true && store.quizError == nil && store.mood == .driving && store.activeRecovery != nil && store.juiceLevel == 1)
        precondition(store.conversation?.mood == .passenger, "Recovery erased underlying chat evidence")
        let handle = try FileHandle(forWritingTo: log); try handle.seekToEnd()
        try handle.write(contentsOf: record("event_msg", ["type": "token_count", "info": ["total_token_usage": ["total_tokens": 150]]], date: Date().addingTimeInterval(2)))
        try handle.close(); await store.tick(); precondition(store.session?.usage.total == 50, "Quiz recovery stopped capture")
        store.previewColor(.red); precondition(store.petMood == .passenger && store.mood == .driving); store.endPreview()
        let more = try FileHandle(forWritingTo: log); try more.seekToEnd()
        for i in 4...6 { try more.write(contentsOf: user(i, date: Date().addingTimeInterval(Double(i)))) }
        try more.close(); await store.refreshConversation(force: true)
        precondition(store.activeRecovery == nil && store.mood == .passenger, "New conversation did not invalidate recovery")
        await store.beginQuiz(); await store.submitQuiz(rightAnswers(store.quiz!)); precondition(store.activeRecovery != nil)
        try Data((code + "\n// changed after passing\n").utf8).write(to: source)
        await store.refresh(forceGit: true); precondition(store.activeRecovery == nil && store.mood == .passenger)
        let restored = try history.load(); precondition(restored.quizRecords.count == 3 && restored.sessions[0].usage.total == 50)
        let savedText = String(decoding: try Data(contentsOf: history.file), as: UTF8.self)
        precondition(!savedText.contains("guard count") && !savedText.contains("choices"))
        print("Quiz integration passed: incomplete/incorrect answers blocked; cooldown persists; changed code rejects submission; 3/3 recovers green without rewriting chat; capture and demo continue; new messages and edits revoke recovery; only scores/hashes persist.")
    }
}
