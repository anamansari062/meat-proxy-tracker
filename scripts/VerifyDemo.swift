// Native integration check. Use only an isolated directory under this project's .build folder.
import AppKit
import Foundation
import MeatcheckCore

@main
struct VerifyDemo {
    @MainActor static func main() async throws {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--data-directory"), arguments.indices.contains(index + 1) else {
            fatalError("Pass --data-directory with an isolated .build path")
        }
        let directory = URL(fileURLWithPath: arguments[index + 1]).standardizedFileURL
        let project = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        precondition(directory.path.hasPrefix(project.appendingPathComponent(".build").path + "/"))
        NSApplication.shared.setActivationPolicy(.prohibited)
        let logs = directory.appendingPathComponent("logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let log = logs.appendingPathComponent("fixture.jsonl")
        func record(_ type: String, _ payload: [String: Any], date: Date) throws -> Data {
            var data = try JSONSerialization.data(withJSONObject: ["type": type, "timestamp": date.ISO8601Format(), "payload": payload])
            data.append(10); return data
        }
        let old = Date().addingTimeInterval(-120)
        var contents = try record("session_meta", ["cwd": project.path, "id": "demo-verification", "source": "cli", "timestamp": old.ISO8601Format()], date: old)
        for (i, text) in ["Why does this code need a lock?", "I suspect overlapping requests. We should keep the lock because retries can overlap. I tested the empty input edge case.", "I expect two retries to leave one order. Verify that the existing result is returned.", "We should reject empty identifiers because retries need a stable key. I checked the validation path."].enumerated() {
            contents += try record("event_msg", ["type": "task_started", "turn_id": "fixture-\(i)"], date: old.addingTimeInterval(Double(i)))
            contents += try record("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]], date: old.addingTimeInterval(Double(i)))
        }
        contents += try record("event_msg", ["type": "token_count", "info": ["total_token_usage": ["total_tokens": 100]]], date: old)
        try contents.write(to: log)
        var fixture = AppData()
        let session = WorkSession(projectPath: project.path)
        fixture.sessions = [session]; fixture.activeSessionID = session.id; fixture.codexDirectory = logs.path
        fixture.enabledConversationProjects = [ProjectScope.canonical(project.path)]
        let history = HistoryStore(file: directory.appendingPathComponent("history.json"))
        try history.save(fixture)
        let store = AppStore()
        store.resume()
        for _ in 0..<100 where !store.usageStatus.hasPrefix("Connected") {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        precondition(store.usageStatus.hasPrefix("Connected"), "Fixture capture failed to connect")
        await store.refreshConversation(force: true)
        precondition(store.conversation?.mood == .driving, "Fixture evidence missing")
        let before = try Data(contentsOf: history.file)
        let realMood = store.mood, messages = store.conversation?.messages
        for preview in PetPreview.allCases {
            store.previewColor(preview)
            precondition(store.petMood == preview.mood)
            precondition(!store.paused && store.mood == realMood, "Preview changed actual tracking")
            precondition(store.conversation?.messages == messages, "Preview changed actual evidence")
            let saved = try Data(contentsOf: history.file)
            precondition(saved == before, "Preview wrote to history")
        }
        for level in [0.13, 0.31, 0.57, 0.89] {
            store.previewJuice(level)
            precondition(store.petJuiceLevel == level && store.mood == realMood && !store.paused)
            let saved = try Data(contentsOf: history.file)
            precondition(saved == before, "Slider preview wrote to history")
        }
        precondition(AppStore().demoJuice == nil, "Preview was persisted")
        store.previewColor(.red)
        let increment = try record("event_msg", ["type": "token_count", "info": ["total_token_usage": ["total_tokens": 150]]], date: Date().addingTimeInterval(2))
        let handle = try FileHandle(forWritingTo: log)
        try handle.seekToEnd(); try handle.write(contentsOf: increment); try handle.close()
        await store.tick()
        precondition(store.session?.usage.total == 50, "Tracking stopped during demo")
        precondition(store.demoJuice == 0 && store.petMood == .passenger, "Tracking changed demo selection")
        precondition(store.mood == realMood, "Demo changed evidence mood")
        store.endPreview()
        precondition(store.petMood == store.mood && !store.paused, "Exit failed to restore real state")
        let savedUsage = try history.load().sessions[0].usage.total
        precondition(savedUsage == 50, "Real usage did not persist")
        print("Demo integration passed: juice endpoints and slider; no preview history writes; evidence unchanged; capture continues; exit restores live color; demo never persists.")
    }
}
