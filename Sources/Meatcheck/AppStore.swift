import AppKit
import Combine
import Foundation
import MeatcheckCore

enum DetailTab: String, CaseIterable { case evidence = "Chat evidence", review = "Review", checks = "Checks", history = "History", settings = "Settings" }

@MainActor
final class AppStore: ObservableObject {
    @Published private(set) var data = AppData()
    @Published private(set) var snapshot: RepositorySnapshot?
    @Published private(set) var paused = true
    @Published private(set) var refreshing = false
    @Published private(set) var markingReview = false
    @Published private(set) var usageStatus = "Not connected"
    @Published private(set) var gitError: String?
    @Published private(set) var usageError: String?
    @Published private(set) var storageError: String?
    @Published private(set) var conversation: ConversationReport?
    @Published private(set) var analyzingConversation = false
    @Published private(set) var conversationError: String?
    @Published var notice: String?
    @Published var selectedTab: DetailTab = .review
    var onPinChanged: ((Bool) -> Void)?
    private let history: HistoryStore
    private let monitor = CodexUsageMonitor()
    private let conversationReader = ConversationHistoryReader()
    private var lastConversationRefresh = Date.distantPast
    private var generation = 0
    private var timer: Timer?
    private var lastTick = Date()
    private var lastGitRefresh = Date.distantPast
    private var sleepObserver: NSObjectProtocol?
    private var historyReadable = true

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        let directory: URL
        if let index = arguments.firstIndex(of: "--data-directory"), arguments.indices.contains(index + 1) {
            directory = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        } else {
            directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Meatcheck", isDirectory: true)
        }
        history = HistoryStore(file: directory.appendingPathComponent("history.json"))
        do { data = try history.load() }
        catch { historyReadable = false; storageError = "History could not be read. The original file has been preserved: \(error.localizedDescription)" }
        if data.codexDirectory != nil { usageStatus = "Paused · resume to capture" }
    }
    var session: WorkSession? { data.sessions.first { $0.id == data.activeSessionID } }
    var changes: [FileChange] { snapshot?.changes ?? [] }
    var reviewedCount: Int { guard let session else { return 0 }; return changes.filter { session.isReviewed($0) }.count }
    var totalChanges: Int { snapshot?.totalCount ?? 0 }
    var conversationEnabled: Bool {
        guard let session else { return false }
        return data.enabledConversationProjects.contains(ProjectScope.canonical(session.projectPath))
    }
    var mood: BuddyMood {
        guard storageError == nil else { return .observing }
        return BuddyMood.evaluate(session: session, paused: paused,
                                  conversation: conversationEnabled && conversationError == nil ? conversation : nil)
    }
    var caption: String {
        if storageError != nil { return "History needs attention. Open Settings." }
        switch mood {
        case .ready: return "A little more you, a little less autopilot."
        case .paused: return "Capture is paused. Your chat evidence is still available."
        case .observing:
            if !conversationEnabled { return "Enable local chat evidence for this project to color your pet." }
            if conversationError != nil { return "Chat history is unavailable. No judgment made." }
            if conversation?.complete == false { return "Reading local history. Color stays neutral." }
            return "Not enough recent conversation evidence. Quiet work counts too."
        case .driving: return "Your recent messages show questions, reasoning, and decisions."
        case .cruise: return "Some participation signals in your recent messages. Still a limited picture."
        case .passenger: return "Your last four or more replies were brief approvals. A cue to check in, not a verdict."
        }
    }
    func setConversationEnabled(_ enabled: Bool) {
        guard let session, canWrite else { return }
        let project = ProjectScope.canonical(session.projectPath)
        if enabled { data.enabledConversationProjects.insert(project) }
        else { data.enabledConversationProjects.remove(project) }
        conversation = nil; conversationError = nil; lastConversationRefresh = .distantPast
        generation += 1; persist()
        Task {
            await conversationReader.reset()
            if enabled { await refreshConversation(force: true) }
        }
    }
    func excludeConversationMessage(_ id: String) {
        data.excludedConversationMessages.insert(id); persist()
        Task { await refreshConversation(force: true) }
    }
    func restoreConversationMessages() {
        data.excludedConversationMessages.removeAll(); persist()
        Task { await refreshConversation(force: true) }
    }
    func refreshConversation(force: Bool = false) async {
        guard let session, conversationEnabled, let source = data.codexDirectory,
              !analyzingConversation, force || (!paused && Date().timeIntervalSince(lastConversationRefresh) >= 30) else { return }
        analyzingConversation = true; defer { analyzingConversation = false }
        let expected = generation
        do {
            let report = try await conversationReader.poll(directory: URL(fileURLWithPath: source), projectPath: session.projectPath,
                                                            excluding: data.excludedConversationMessages)
            guard generation == expected, conversationEnabled else { return }
            conversation = report; conversationError = nil; lastConversationRefresh = Date()
        } catch {
            guard generation == expected else { return }
            conversation = nil; conversationError = "Couldn't read local Codex history. Check the source folder in Settings. \(error.localizedDescription)"
            lastConversationRefresh = Date()
        }
    }
    var dataDirectory: URL { history.file.deletingLastPathComponent() }
    var canWrite: Bool { historyReadable }

    func startTimers() {
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.pause() }
        }
    }
    func persist() {
        guard historyReadable else { return }
        do { try history.save(data); storageError = nil }
        catch { storageError = "Couldn't save history: \(error.localizedDescription)"; paused = true }
    }
    private func updateSession(_ body: (inout WorkSession) -> Void) {
        guard let index = data.sessions.firstIndex(where: { $0.id == data.activeSessionID }) else { return }
        body(&data.sessions[index]); persist()
    }
    func chooseProject() {
        guard canWrite else { selectedTab = .settings; return }
        let picker = NSOpenPanel(); picker.canChooseDirectories = true; picker.canChooseFiles = false
        picker.allowsMultipleSelection = false; picker.prompt = "Start session"
        picker.message = "Choose a Git project. Meatcheck reads uncommitted changes and tracks the versions you mark reviewed."
        NSApp.activate(ignoringOtherApps: true)
        guard picker.runModal() == .OK, let folder = picker.url else { return }
        Task {
            do {
                let root = try await Task.detached(priority: .userInitiated) { try GitRepository.root(for: folder) }.value
                endSession()
                let newSession = WorkSession(projectPath: root.path)
                data.sessions.insert(newSession, at: 0); data.activeSessionID = newSession.id
                generation += 1; conversation = nil; conversationError = nil; lastConversationRefresh = .distantPast; paused = false; snapshot = nil; gitError = nil; lastGitRefresh = .distantPast; lastTick = Date()
                persist()
                await monitor.reset(projectPath: root.path)
                await conversationReader.reset()
                await refresh(forceGit: true)
                await refreshConversation(force: true)
            } catch { notice = error.localizedDescription }
        }
    }
    func connectCodex() {
        let picker = NSOpenPanel(); picker.canChooseDirectories = true; picker.canChooseFiles = false
        picker.allowsMultipleSelection = false; picker.showsHiddenFiles = true; picker.prompt = "Connect usage"
        picker.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")
        picker.message = "Choose Codex’s sessions folder. New usage is counted for your project. If you enable Chat evidence, recent user messages for this project are analyzed only on this Mac and never copied to history."
        NSApp.activate(ignoringOtherApps: true)
        guard picker.runModal() == .OK, let directory = picker.url else { return }
        data.codexDirectory = directory.path; conversation = nil; conversationError = nil; lastConversationRefresh = .distantPast; generation += 1; persist()
        usageStatus = paused ? "Paused · resume to capture" : "Waiting for new usage"
        if let session {
            Task { await monitor.reset(projectPath: session.projectPath); await refresh(); await refreshConversation(force: true) }
        }
    }
    func disconnectCodex() {
        data.codexDirectory = nil; conversation = nil; conversationError = nil; Task { await conversationReader.reset() }; generation += 1; usageError = nil; usageStatus = "Not connected"; persist()
    }
    func pause() {
        guard session != nil else { return }
        paused = true; generation += 1; usageStatus = data.codexDirectory == nil ? "Not connected" : "Paused · resume to capture"
        persist()
    }
    func resume() {
        guard let session, historyReadable else { return }
        generation += 1; paused = false; lastTick = Date(); persist()
        usageStatus = data.codexDirectory == nil ? "Not connected" : "Waiting for new usage"
        Task { await monitor.reset(projectPath: session.projectPath); await refresh(); await refreshConversation(force: true) }
    }
    func endSession() {
        if session != nil { updateSession { $0.endedAt = Date() } }
        data.activeSessionID = nil; conversation = nil; conversationError = nil; Task { await conversationReader.reset() }; generation += 1; paused = true; snapshot = nil; gitError = nil
        usageStatus = data.codexDirectory == nil ? "Not connected" : "Start a session to capture"
        persist()
    }
    func tick() async {
        let now = Date(); let elapsed = min(10, max(0, now.timeIntervalSince(lastTick))); lastTick = now
        guard !paused, session != nil else { return }
        if data.reminderMinutes > 0 && totalChanges > 0 && conversation?.mood != .driving {
            let interval = TimeInterval(data.reminderMinutes * 60)
            updateSession { $0.advanceReminder(by: elapsed, interval: interval, at: now, hasChanges: true) }
        }
        await refresh()
        await refreshConversation()
    }
    func refresh(forceGit: Bool = false) async {
        guard let session, !refreshing else { return }
        refreshing = true; defer { refreshing = false }
        let expectedGeneration = generation
        if forceGit || Date().timeIntervalSince(lastGitRefresh) >= 10 {
            do {
                let root = URL(fileURLWithPath: session.projectPath)
                let next = try await Task.detached(priority: .utility) { try GitRepository.snapshot(at: root) }.value
                guard expectedGeneration == generation else { return }
                snapshot = next; gitError = nil; lastGitRefresh = Date()
            } catch {
                guard expectedGeneration == generation else { return }
                gitError = error.localizedDescription; snapshot = nil
            }
        }
        guard !paused, let source = data.codexDirectory, expectedGeneration == generation else { return }
        do {
            let increment = try await monitor.poll(directory: URL(fileURLWithPath: source))
            guard expectedGeneration == generation else { return }
            if increment != Usage() { updateSession { $0.usage.add(increment) } }
            usageStatus = "Connected · project only"; usageError = nil
        } catch {
            guard expectedGeneration == generation else { return }
            usageStatus = "Usage unavailable"
            usageError = error.localizedDescription
        }
    }
    func markReviewed(_ change: FileChange) async {
        guard let session, !markingReview else { return }
        markingReview = true; defer { markingReview = false }
        let expectedGeneration = generation
        do {
            let root = URL(fileURLWithPath: session.projectPath)
            let fresh = try await Task.detached(priority: .userInitiated) { try GitRepository.snapshot(at: root) }.value
            guard expectedGeneration == generation else { return }
            snapshot = fresh; gitError = nil; lastGitRefresh = Date()
            guard let current = fresh.changes.first(where: { $0.path == change.path }), current.fingerprint == change.fingerprint else {
                notice = "This file changed while you were reviewing it. Read the updated version before marking it reviewed."
                return
            }
            updateSession { $0.markReviewed(current) }
        } catch { notice = error.localizedDescription }
    }
    func requestCheck(file: String? = nil) {
        updateSession { $0.requestCheck(file: file) }; selectedTab = .checks
    }
    func saveCheck(_ id: UUID, answer: String) {
        let clean = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        updateSession { session in
            guard let index = session.checks.firstIndex(where: { $0.id == id }) else { return }
            session.checks[index].answer = String(clean.prefix(4000)); session.checks[index].answeredAt = Date()
            session.reminderElapsed = 0
        }
    }
    func skipCheck(_ id: UUID) {
        updateSession { session in
            guard let index = session.checks.firstIndex(where: { $0.id == id }) else { return }
            session.checks[index].skippedAt = Date(); session.reminderElapsed = 0
        }
    }
    func setInterval(_ minutes: Int) { data.reminderMinutes = minutes; persist() }
    func setPin(_ pinned: Bool) { data.alwaysOnTop = pinned; persist(); onPinChanged?(pinned) }
}
