import AppKit
import Foundation
import MeatcheckCore
import SwiftUI

actor FixtureQuizService: QuizGenerator {
    private var calls = 0
    private var last: AIQuizContext?
    private var failure: AIQuizError?
    func fail(with error: AIQuizError?) { failure = error }
    func count() -> Int { calls }
    func context() -> AIQuizContext? { last }
    func generate(context: AIQuizContext) async throws -> UnderstandingQuiz {
        calls += 1; last = context
        try await Task.sleep(nanoseconds: 200_000_000)
        if let failure { throw failure }
        let excerpt = context.code[0]
        let questions: [[String: Any]] = (1...3).map { index in
            ["prompt": "Question \(index): what behavior does this retry code guarantee?", "source_path": excerpt.path,
             "source_excerpt": excerpt.text, "options": ["Expected retry behavior.", "It deletes data.", "It retries forever.", "It changes unrelated files."],
             "correct_index": 0, "explanation": "The retry condition and return values implement the expected retry behavior."]
        }
        let output = try JSONSerialization.data(withJSONObject: ["topic": "Retry behavior", "insufficient_context": false, "questions": questions, "model": "fixture-model"])
        return try AIQuizOutput.validate(output, context: context, model: "fixture-model")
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
        let service = FixtureQuizService(), store = AppStore(quizService: service)
        store.resume()
        for _ in 0..<100 where store.conversation == nil { await store.refreshConversation(force: true); try await Task.sleep(nanoseconds: 30_000_000) }
        precondition(store.needsCodeCheck)
        // Nothing is sent before the person allows it.
        await store.startRecoveryTest()
        let beforeConsent = await service.count()
        precondition(beforeConsent == 0 && !store.quizSharingAccepted && store.quiz == nil, "The test must ask before sending excerpts")
        await store.prepareQuizContext(); precondition(store.quizContext?.code.first?.path == "retry.py")
        store.generateContextQuiz(); let initialCalls = await service.count(); precondition(initialCalls == 0 && store.quiz == nil, "Generated before consent")
        store.setQuizSharing(true)
        let savedConsent = try history.load().quizSharingAccepted; precondition(savedConsent, "Consent must persist")
        await store.prepareQuizContext()
        store.selectedQuizPaths = []; store.generateContextQuiz()
        let noSourceCalls = await service.count(); precondition(noSourceCalls == 0)
        store.selectedQuizPaths = ["retry.py"]
        store.selectedQuizChats = Set(store.quizContext!.chats.prefix(2).map(\.id))
        store.generateContextQuiz(); store.cancelQuizGeneration()
        for _ in 0..<100 where store.generatingQuiz { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(store.quiz == nil && store.data.quizRecords.isEmpty)
        store.generateContextQuiz()
        for _ in 0..<100 where store.generatingQuiz { try await Task.sleep(nanoseconds: 20_000_000) }
        let quiz = store.quiz!; let sent = await service.context()!
        precondition(sent.chats.count == 2 && sent.code.count == 1 && quiz.model == "fixture-model")
        let answers = Dictionary(uniqueKeysWithValues: quiz.questions.map { q in (q.id, q.choices.first { $0.text == "Expected retry behavior." }!.id) })
        await store.submitQuiz(answers)
        precondition(store.quizOutcome?.passed == true && store.juiceLevel == 1 && store.conversation?.mood == .passenger)
        let saved = String(decoding: try Data(contentsOf: history.file), as: UTF8.self)
        precondition(!saved.contains("def retry") && !saved.contains("Expected retry behavior"))
        // With consent already given, Get color back opens the test in one step and reopening never re-requests.
        var consented = fixture; consented.quizSharingAccepted = true
        try history.save(consented)
        let direct = AppStore(quizService: service)
        direct.resume()
        for _ in 0..<100 where direct.conversation == nil { await direct.refreshConversation(force: true); try await Task.sleep(nanoseconds: 20_000_000) }
        let beforeDirect = await service.count()
        await direct.startRecoveryTest()
        for _ in 0..<100 where direct.generatingQuiz { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(direct.quiz?.questions.count == 3, "Consented recovery must open the test directly")
        let afterDirect = await service.count()
        precondition(afterDirect == beforeDirect + 1, "One click should generate exactly one test")
        await direct.startRecoveryTest()
        let repeated = await service.count()
        precondition(repeated == afterDirect, "Reopening an existing test must not send another request")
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
        // Turning sharing off clears the open test and blocks further requests.
        direct.setQuizSharing(false)
        await direct.startRecoveryTest()
        let afterRevoke = await service.count()
        precondition(direct.quiz == nil && afterRevoke == repeated, "Revoked consent must stop requests")
        // A busy service shows a retryable message and applies no refill.
        try history.save(consented)
        await service.fail(with: .busy)
        let busy = AppStore(quizService: service)
        busy.resume()
        for _ in 0..<100 where busy.conversation == nil { await busy.refreshConversation(force: true); try await Task.sleep(nanoseconds: 20_000_000) }
        await busy.startRecoveryTest()
        for _ in 0..<100 where busy.generatingQuiz { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(busy.quiz == nil && busy.quizError == AIQuizError.busy.localizedDescription && busy.juiceLevel != 1, "Busy service must not refill")
        // A build without a question service says so instead of sending anything.
        let unconfigured = AppStore(quizService: nil)
        unconfigured.resume()
        for _ in 0..<100 where unconfigured.conversation == nil { await unconfigured.refreshConversation(force: true); try await Task.sleep(nanoseconds: 20_000_000) }
        await unconfigured.startRecoveryTest()
        precondition(!unconfigured.quizServiceAvailable && unconfigured.quizError == AIQuizError.notConfigured.localizedDescription && unconfigured.quiz == nil)
        print("AI quiz app flow passed: consent gate before any request, persisted consent, one-step test after consent, no duplicate generation, selected-context generation, cancellation, revoked consent stops requests, busy service applies no refill, unconfigured builds send nothing; source-grounded questions; existing refill rules; no chat/code in history.")
    }
}
