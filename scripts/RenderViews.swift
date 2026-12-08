// Development-only renderer. It uses an isolated history directory and never captures the desktop.
import AppKit
import SwiftUI
import MeatcheckCore

@main
struct RenderViews {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let directory = root.appendingPathComponent(".build/render-qa")
        let history = HistoryStore(file: directory.appendingPathComponent("history.json"))
        let codeCheckMode = ProcessInfo.processInfo.arguments.contains("--code-check")
        var fixture = AppData()
        var session = WorkSession(projectPath: root.appendingPathComponent(codeCheckMode ? ".build/quiz-verification/project" : ".build/ui-project").path)
        session.usage = Usage(input: 18400, cachedInput: 3000, output: 5200, total: 23600, turns: 6)
        session.requestCheck(file: "checkout.swift")
        fixture.sessions = [session]; fixture.activeSessionID = session.id
        let logs = directory.appendingPathComponent("fixture-logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        func record(_ type: String, _ payload: [String: Any], minutesAgo: Int) throws -> Data {
            var data = try JSONSerialization.data(withJSONObject: ["type": type, "timestamp": Date().addingTimeInterval(Double(-minutesAgo * 60)).ISO8601Format(), "payload": payload])
            data.append(10); return data
        }
        var chat = try record("session_meta", ["cwd": session.projectPath, "id": "demo-only", "source": "cli"], minutesAgo: 5)
        let texts = codeCheckMode ? ["Please implement feature one.", "Can you fix the next feature?", "Just add the last feature."] : ["Why does this checkout operation need a lock?", "I suspect simultaneous retries can create duplicate orders. We should use an atomic write because two requests can overlap. I tested the empty-cart edge case.", "I expect two retries to leave one order. Verify that the existing result is returned.", "We should reject empty identifiers because retries need a stable key. I checked the validation path."]
        for (index, text) in texts.enumerated() {
            chat += try record("event_msg", ["type": "task_started", "turn_id": "demo-\(index)"], minutesAgo: 4-index)
            chat += try record("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]], minutesAgo: 4-index)
        }
        try chat.write(to: logs.appendingPathComponent("demo.jsonl"))
        fixture.codexDirectory = logs.path
        fixture.enabledConversationProjects = [ProjectScope.canonical(session.projectPath)]
        try history.save(fixture)
        let store = AppStore()
        let output = root.appendingPathComponent("outputs")
        store.resume()
        Task { @MainActor in
            await store.refresh(forceGit: true)
            await store.refreshConversation(force: true)
            if codeCheckMode { await store.prepareQuizContext(); precondition(store.quizContext != nil, "Context preview unavailable") }
            var windows: [NSWindow] = []
            @MainActor func prepare<V: View>(_ content: V, width: CGFloat, height: CGFloat) -> NSHostingView<V> {
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
                let host = NSHostingView(rootView: content)
                window.appearance = NSAppearance(named: .darkAqua)
                window.contentView = host; host.frame = NSRect(x: 0, y: 0, width: width, height: height)
                host.layoutSubtreeIfNeeded(); window.orderFrontRegardless(); windows.append(window)
                return host
            }
            let widget = prepare(PetView(store: store, toggleSummary: {}, contextMenu: { NSMenu() }), width: 120, height: 132)
            let petSummary = prepare(PetSummaryView(store: store, showDetails: { _ in }), width: 242, height: 118)
            let moods = prepare(HStack(spacing: 8) {
                ForEach(Array([1.0, 0.75, 0.5, 0.25, 0.0].enumerated()), id: \.offset) { index, level in
                    VStack(spacing: 8) {
                        BuddyFace(mood: level >= 0.75 ? .driving : (level <= 0.25 ? .passenger : .cruise), juiceLevel: level)
                        Text(["Full · green", "Draining", "Orange", "Running low", "Empty · red"][index]).font(.system(size: 11)).multilineTextAlignment(.center).frame(height: 30)
                    }.frame(width: 108)
                }
            }.padding(18).background(Color(nsColor: .windowBackgroundColor)), width: 608, height: 150)
            store.selectedTab = codeCheckMode ? .quiz : .evidence
            let detail = prepare(DetailsView(store: store), width: 500, height: 540)
            let fullQuiz = codeCheckMode ? prepare(QuizView(store: store).padding(20).background(Color(nsColor: .windowBackgroundColor)), width: 500, height: 540) : nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                var renders: [(NSView, String)] = [(widget as NSView, codeCheckMode ? "meatcheck-strict-widget.png" : "meatcheck-native-widget.png"), (detail as NSView, codeCheckMode ? "meatcheck-code-check.png" : "meatcheck-chat-evidence.png"), (petSummary as NSView, codeCheckMode ? "meatcheck-strict-pet-summary.png" : "meatcheck-pet-summary.png"), (moods as NSView, "meatcheck-pet-moods.png")]
                if let fullQuiz { renders.append((fullQuiz, "meatcheck-code-check-full.png")) }
                for (view, name) in renders {
                    view.layoutSubtreeIfNeeded(); view.displayIfNeeded()
                    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("Could not render native view") }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try! rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
                    print("Rendered \(name): \(rep.pixelsWide)x\(rep.pixelsHigh)")
                }
                _ = windows
                exit(0)
            }
        }
        app.run()
    }
}
