import AppKit
import Foundation
import MeatcheckCore
import SwiftUI

actor FixtureQuizPlan: QuizPlanProvider {
    private var connected = false
    private var calls = 0
    private var last: AIQuizContext?
    private var blocked = false
    func blockSavedConnection() { blocked = true }
    func state(loadModels: Bool) throws -> PlanConnectionState {
        if loadModels && blocked && connected { connected = false; throw AIQuizError.reconnect }
        return PlanConnectionState(accounts: connected ? [PlanAccount(clientID: "fixture", subject: "synthetic-user", email: "fixture@example.invalid", connected: true, sharing: true)] : [],
                            activeID: connected ? "fixture" : nil, models: connected ? [PlanModel(slug: "fixture-model", name: "Fixture model")] : [], sessionOnly: true)
    }
    func signIn(existingID: String?, open: @Sendable @escaping (URL) async throws -> Void) throws -> PlanConnectionState { connected = true; blocked = false; return try state(loadModels: true) }
    func select(_ id: String) throws -> PlanConnectionState { try state(loadModels: true) }
    func disconnect() throws -> PlanConnectionState { connected = false; return try state(loadModels: false) }
    func cancelSignIn() { }
    func count() -> Int { calls }
    func context() -> AIQuizContext? { last }
    func generate(context: AIQuizContext, model: String) async throws -> UnderstandingQuiz {
        calls += 1; last = context
        try await Task.sleep(nanoseconds: 200_000_000)
        guard connected else { throw AIQuizError.connection("Fixture disconnected") }
        let excerpt = context.code[0]
        let questions: [[String: Any]] = (1...3).map { index in
            ["prompt": "Question \(index): what behavior does this retry code guarantee?", "source_path": excerpt.path,
             "source_excerpt": excerpt.text, "options": ["Expected retry behavior.", "It deletes data.", "It retries forever.", "It changes unrelated files."],
             "correct_index": 0, "explanation": "The retry condition and return values implement the expected retry behavior."]
        }
        let output = try JSONSerialization.data(withJSONObject: ["topic": "Retry behavior", "insufficient_context": false, "questions": questions])
        return try AIQuizOutput.validate(output, context: context, model: model)
    }
}
@main
struct VerifyAIQuiz {
    @MainActor static func main() async throws {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--data-directory"), args.indices.contains(i + 1) else { fatalError("Pass an isolated .build directory") }
        let directory = URL(fileURLWithPath: args[i + 1]).standardizedFileURL
        precondition(directory.path.hasPrefix(FileManager.default.currentDirectoryPath + "/.build/"))
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = directory.appendingPathComponent("project"), logs = directory.appendingPathComponent("logs")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let git = Process(); git.executableURL = URL(fileURLWithPath: "/usr/bin/git"); git.arguments = ["-C", root.path, "init", "-q"]
        git.standardOutput = FileHandle.nullDevice; git.standardError = FileHandle.nullDevice; try git.run(); git.waitUntilExit(); precondition(git.terminationStatus == 0)
        let source = root.appendingPathComponent("retry.py")
        let code = "def retry(attempts):\n    if attempts >= 3:\n        return False\n    return True\n"
        try Data(code.utf8).write(to: source)
        let old = Date().addingTimeInterval(-120), log = logs.appendingPathComponent("fixture.jsonl")
        func record(_ type: String, _ payload: [String: Any], date: Date) throws -> Data {
            var data = try JSONSerialization.data(withJSONObject: ["type": type, "timestamp": date.ISO8601Format(), "payload": payload]); data.append(10); return data
        }
        var data = try record("session_meta", ["cwd": root.path, "source": "cli", "id": "fixture", "timestamp": old.ISO8601Format()], date: old)
        for n in 1...3 {
            data += try record("event_msg", ["type": "task_started", "turn_id": "fixture-\(n)"], date: old.addingTimeInterval(Double(n)))
            data += try record("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": "Please implement retry feature \(n)."]]], date: old.addingTimeInterval(Double(n)))
        }
        try data.write(to: log)
        var fixture = AppData(); let session = WorkSession(projectPath: root.path)
        fixture.sessions = [session]; fixture.activeSessionID = session.id; fixture.codexDirectory = logs.path; fixture.enabledConversationProjects = [ProjectScope.canonical(root.path)]
        let history = HistoryStore(file: directory.appendingPathComponent("history.json")); try history.save(fixture)
        let plan = FixtureQuizPlan(), store = AppStore(quizPlan: plan)
        store.resume()
        for _ in 0..<100 where store.conversation == nil { await store.refreshConversation(force: true); try await Task.sleep(nanoseconds: 30_000_000) }
        precondition(store.needsCodeCheck)
        await store.startRecoveryTest()
        let beforeConnect = await plan.count()
        precondition(beforeConnect == 0 && !store.planReady && store.quiz == nil, "The direct recovery action must request connection first")
        await store.prepareQuizContext(); precondition(store.quizContext?.code.first?.path == "retry.py")
        store.generateContextQuiz(); let initialCalls = await plan.count(); precondition(initialCalls == 0 && store.quiz == nil, "Generated before connection")
        store.connectPlan()
        for _ in 0..<100 where store.connectingPlan { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(store.planReady && store.planSessionOnly && store.data.planWelcomeShown && !store.paused)
        await store.prepareQuizContext()
        store.selectedQuizPaths = []; store.generateContextQuiz()
        let noSourceCalls = await plan.count(); precondition(noSourceCalls == 0)
        store.selectedQuizPaths = ["retry.py"]
        store.selectedQuizChats = Set(store.quizContext!.chats.prefix(2).map(\.id))
        store.generateContextQuiz(); store.cancelQuizGeneration()
        for _ in 0..<100 where store.generatingQuiz { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(store.quiz == nil && store.data.quizRecords.isEmpty)
        store.generateContextQuiz()
        for _ in 0..<100 where store.generatingQuiz { try await Task.sleep(nanoseconds: 20_000_000) }
        let quiz = store.quiz!; let sent = await plan.context()!
        precondition(sent.chats.count == 2 && sent.code.count == 1 && quiz.model == "fixture-model")
        let answers = Dictionary(uniqueKeysWithValues: quiz.questions.map { q in (q.id, q.choices.first { $0.text == "Expected retry behavior." }!.id) })
        await store.submitQuiz(answers)
        precondition(store.quizOutcome?.passed == true && store.juiceLevel == 1 && store.conversation?.mood == .passenger)
        let saved = String(decoding: try Data(contentsOf: history.file), as: UTF8.self)
        precondition(!saved.contains("def retry") && !saved.contains("fixture-access") && !saved.contains("Expected retry behavior"))
        // An isolated second store exercises the simplified connected path end to end.
        // Its saved metadata has no passing recovery, so no real history or account is touched.
        try history.save(fixture)
        let direct = AppStore(quizPlan: plan)
        direct.resume()
        for _ in 0..<100 where direct.conversation == nil { await direct.refreshConversation(force: true); try await Task.sleep(nanoseconds: 20_000_000) }
        let beforeDirect = await plan.count()
        await direct.startRecoveryTest()
        for _ in 0..<100 where direct.generatingQuiz { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(direct.quiz?.questions.count == 3 && direct.planReady, "Connected recovery must open the test without a model/context dashboard")
        let afterDirect = await plan.count()
        precondition(afterDirect == beforeDirect + 1, "One click should generate exactly one test")
        await direct.startRecoveryTest()
        let repeated = await plan.count()
        precondition(repeated == afterDirect, "Reopening an existing test must not consume another request")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 540), styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: QuizView(store: direct).padding(22).background(Color(nsColor: .windowBackgroundColor)))
        window.appearance = NSAppearance(named: .darkAqua); window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 500, height: 540)
        window.orderFrontRegardless()
        try await Task.sleep(nanoseconds: 100_000_000)
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        if let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("outputs/meatcheck-simple-test.png"))
        }
        await plan.blockSavedConnection()
        let denied = AppStore(quizPlan: plan)
        denied.resume()
        for _ in 0..<100 where denied.conversation == nil { await denied.refreshConversation(force: true); try await Task.sleep(nanoseconds: 20_000_000) }
        await denied.startRecoveryTest()
        precondition(!denied.planReady && denied.quiz == nil && !denied.generatingQuiz && denied.connectionError?.contains("browser") == true, "A failed credential load must show reconnect, not keep retrying")
        let deniedCalls = await plan.count(); precondition(deniedCalls == repeated)
        denied.connectPlan()
        for _ in 0..<100 where denied.connectingPlan { try await Task.sleep(nanoseconds: 20_000_000) }
        await denied.startRecoveryTest()
        for _ in 0..<100 where denied.generatingQuiz { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(denied.quiz?.questions.count == 3, "Browser reconnect must recover the test flow")
        print("AI quiz app flow passed: blocked credential routes to reconnect and resumes after approval; direct connected test, connection permission gate, no duplicate generation; explicit connection and selected-context generation; cancellation; Python support; source-grounded questions; existing refill rules; no chat/code/credentials in history.")
    }
}
