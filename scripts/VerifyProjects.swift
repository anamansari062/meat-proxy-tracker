import AppKit
import Foundation
import MeatcheckCore

@main struct VerifyProjects {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments, index = args.firstIndex(of: "--data-directory")!
        let directory = URL(fileURLWithPath: args[index + 1]).standardizedFileURL
        precondition(directory.path.hasPrefix(FileManager.default.currentDirectoryPath + "/.build/"))
        NSApplication.shared.setActivationPolicy(.prohibited)
        // Synthetic Codex homes only; the real ~/.codex is never consulted because a home is injected.
        let codexHome = directory.appendingPathComponent("codex-home"), emptyHome = directory.appendingPathComponent("empty-codex-home")
        try? FileManager.default.removeItem(at: emptyHome)
        let first = directory.appendingPathComponent("alpha"), second = directory.appendingPathComponent("beta"), logs = codexHome.appendingPathComponent("sessions")
        let gammaOne = directory.appendingPathComponent("gamma-one/app"), gammaTwo = directory.appendingPathComponent("gamma-two/app")
        for root in [first, second, logs, gammaOne, gammaTwo, emptyHome] { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        func record(_ type: String, _ payload: [String: Any]) throws -> Data {
            var data = try JSONSerialization.data(withJSONObject: ["type": type, "timestamp": Date().addingTimeInterval(-60).ISO8601Format(), "payload": payload]); data.append(10); return data
        }
        for (root, texts) in [(first, ["Please implement alpha.", "Just add the next alpha feature.", "Fix the alpha feature."]),
                              (second, ["I suspect retries overlap because the write is not atomic; I tested two simultaneous requests.", "We should reject missing keys because retries need a stable identity. I checked the boundary behavior.", "I expect the empty input to return no result. Verify that the guard rejects an empty identifier."])] {
            var log = try record("session_meta", ["cwd": root.path, "source": "cli"])
            for (i, text) in texts.enumerated() {
                log += try record("event_msg", ["type": "task_started", "turn_id": "\(root.lastPathComponent)-\(i)"])
                log += try record("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]])
            }
            try log.write(to: logs.appendingPathComponent(root.lastPathComponent + ".jsonl"))
        }
        let state = directory.appendingPathComponent("codex-projects.json")
        let catalog: [String: Any] = ["local-projects": [
            "a": ["id": "a", "name": "Alpha", "rootPaths": [first.path]], "b": ["id": "b", "name": "Beta", "rootPaths": [second.path]],
            "g": ["id": "g", "name": "Gamma", "rootPaths": [gammaOne.path, gammaTwo.path]],
            "c": ["id": "c", "name": "Unavailable", "rootPaths": [directory.appendingPathComponent("missing").path]]], "project-order": ["a", "b", "g", "c"]]
        try JSONSerialization.data(withJSONObject: catalog).write(to: state)
        // Fresh install: no saved sessions folder. Choosing a project must connect Codex without a Finder panel.
        let history = HistoryStore(file: directory.appendingPathComponent("history.json")); try history.save(AppData())
        let store = AppStore(projectStateFile: state, codexHome: codexHome)
        await store.refreshCodexProjects()
        func project(_ label: String) -> CodexProject { store.codexProjects.first { $0.label == label }! }
        precondition(store.codexProjects.map(\.label) == ["Alpha", "Beta", "Gamma · gamma-one/app", "Gamma · gamma-two/app", "Unavailable"], "Named projects need distinct labels")
        await store.selectCodexProject(project("Alpha"))
        precondition(store.data.codexDirectory == logs.path && store.codexSetupIssue == nil, "Choosing a project must connect the standard Codex sessions folder")
        precondition(store.session?.projectName == "Alpha" && store.conversationEnabled && !store.paused)
        precondition(store.conversation?.messages.allSatisfy { !$0.text.contains("retries") } == true)
        let firstID = store.session!.id
        store.pause(); await store.selectCodexProject(project("Alpha"))
        precondition(store.session?.id == firstID && store.data.sessions.count == 1 && !store.paused, "Same project should resume, not create a new session")
        store.chooseProject()
        precondition(store.session?.id == firstID && !store.paused, "Opening/cancelling the picker must preserve tracking")
        await store.selectCodexProject(project("Gamma · gamma-two/app"))
        precondition(store.session?.projectPath == ProjectScope.canonical(gammaTwo.path) && store.session?.projectName == "Gamma · gamma-two/app", "Multi-folder project must track exactly the chosen folder")
        await store.selectCodexProject(project("Beta"))
        precondition(store.session?.projectName == "Beta" && store.session?.id != firstID)
        precondition(store.data.sessions.first { $0.id == firstID }?.endedAt != nil)
        precondition(store.conversation?.messages.count == 3 && store.conversation?.mood == .driving)
        precondition(store.conversation?.messages.allSatisfy { !$0.text.contains("alpha") } == true, "Project switch leaked prior chat context")
        let secondID = store.session!.id
        await store.selectCodexProject(project("Unavailable"))
        precondition(store.session?.id == secondID && store.projectListError?.contains("no folder on this Mac") == true, "Unavailable folder must leave the active project intact and explain why")
        let saved = try history.load(); precondition(saved.sessions[0].projectName == "Beta" && saved.codexDirectory == logs.path)

        // A saved source that still exists is preserved over the conventional folder.
        let legacy = directory.appendingPathComponent("legacy-logs"); try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: logs.appendingPathComponent("beta.jsonl"), to: legacy.appendingPathComponent("beta-\(UUID().uuidString).jsonl"))
        var legacyData = AppData(); legacyData.codexDirectory = legacy.path; try history.save(legacyData)
        let kept = AppStore(projectStateFile: state, codexHome: codexHome)
        await kept.refreshCodexProjects(); await kept.selectCodexProject(kept.codexProjects.first { $0.label == "Beta" }!)
        precondition(kept.data.codexDirectory == legacy.path, "A previously saved compatible source must be preserved")

        // Missing Codex chats: the project is still chosen, the pet explains what to do, and Connect Codex recolors immediately.
        try history.save(AppData())
        let missing = AppStore(projectStateFile: state, codexHome: emptyHome)
        await missing.refreshCodexProjects(); await missing.selectCodexProject(missing.codexProjects.first { $0.label == "Beta" }!)
        precondition(missing.session?.projectName == "Beta" && !missing.codexConnected && missing.juiceLevel == nil, "No source must mean a clear waiting state, not a guessed color")
        precondition(missing.codexSetupIssue?.contains("Connect Codex") == true && missing.petMessage == missing.codexSetupIssue, "Missing setup must be actionable from the pet")
        try FileManager.default.copyItem(at: logs, to: emptyHome.appendingPathComponent("sessions"))
        missing.connectCodex()
        for _ in 0..<100 where missing.conversation == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(missing.codexConnected && missing.codexSetupIssue == nil && missing.conversation?.mood == .driving && missing.juiceLevel != nil, "Connecting Codex must update the selected project's color")
        print("Codex project selection passed: named catalog with distinct multi-folder labels, auto-connect to the conventional sessions folder, saved-source preservation, actionable missing setup, instant recolor on Connect Codex, same-session resume, cancellation safety, unavailable folders, persisted selection, and chat boundaries across project switches.")

        // Multi-agent: a synthetic home with Claude Code history only. Codex can be unchecked and a Claude-only project colors the pet.
        let agentHome = directory.appendingPathComponent("agent-home"); try? FileManager.default.removeItem(at: agentHome)
        let delta = directory.appendingPathComponent("delta"); try FileManager.default.createDirectory(at: delta, withIntermediateDirectories: true)
        let deltaPath = ProjectScope.canonical(delta.path)
        let claudeFolder = agentHome.appendingPathComponent(".claude/projects").appendingPathComponent(AgentSessionFiles.claudeSlug(deltaPath))
        try FileManager.default.createDirectory(at: claudeFolder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["projects": [deltaPath: [:], second.path: [:]]]).write(to: agentHome.appendingPathComponent(".claude.json"))
        var transcript = Data()
        for (i, text) in ["I suspect the cache misses because keys include the timestamp; I tested two requests.", "We should hash only the path because stable keys avoid duplicate writes. I checked the boundary.", "I expect an empty path to be rejected. Verify that the guard returns early."].enumerated() {
            transcript += try JSONSerialization.data(withJSONObject: ["type": "user", "cwd": deltaPath, "sessionId": "claude-delta", "promptId": "p\(i)", "turnOrigin": "human",
                                                                      "timestamp": Date().addingTimeInterval(-50 + Double(i)).ISO8601Format(), "message": ["role": "user", "content": text]])
            transcript.append(10)
        }
        try transcript.write(to: claudeFolder.appendingPathComponent("claude-delta.jsonl"))
        let multi = AppStore(projectStateFile: state, codexHome: codexHome, agentHome: agentHome)
        multi.setAgent(.claude, enabled: true)
        for _ in 0..<100 where !multi.codexProjects.contains(where: { $0.path == deltaPath }) { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(multi.selectedAgents == [.codex, .claude] && multi.codexProjects.first { $0.path == second.path }?.agents == [.codex, .claude], "Shared folders must list both agents")
        multi.setAgent(.codex, enabled: false)
        for _ in 0..<100 where multi.codexProjects.contains(where: { $0.label == "Alpha" }) { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(multi.selectedAgents == [.claude] && !multi.codexProjects.contains { $0.label == "Alpha" }, "Unchecked agents' projects must not be listed")
        multi.setAgent(.claude, enabled: false)
        precondition(multi.selectedAgents == [.claude], "At least one agent must stay selected")
        await multi.selectCodexProject(multi.codexProjects.first { $0.path == deltaPath }!)
        for _ in 0..<100 where multi.conversation == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(multi.sourcesConnected && multi.conversation?.messages.map(\.agent) == [.claude, .claude, .claude] && multi.conversation?.mood == .driving && multi.juiceLevel != nil,
                     "A Claude-only project must color the pet from Claude Code chats")
        let persisted = try history.load().selectedAgents; precondition(persisted == [.claude], "Agent selection must persist")
        print("Multi-agent selection passed: merged Codex/Claude project list with per-folder agents, unchecked agents hidden, one agent always selected, Claude-only project colored from Claude Code chats, selection persisted.")
    }
}
