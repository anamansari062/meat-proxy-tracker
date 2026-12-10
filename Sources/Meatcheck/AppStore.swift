import AppKit
import Combine
import Foundation
import MeatcheckCore

enum DetailTab: String, CaseIterable { case setup = "Set up", projects = "Projects", evidence = "Chat evidence", review = "Review", checks = "Reflections", quiz = "Code check", history = "History", settings = "Settings" }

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
    @Published private(set) var planSessionOnly = false
    @Published private(set) var planAccounts: [PlanAccount] = []
    @Published private(set) var activePlanID: String?
    @Published private(set) var planModels: [PlanModel] = []
    @Published var selectedPlanModel = ""
    @Published private(set) var connectingPlan = false
    @Published private(set) var disconnectingPlan = false
    @Published private(set) var connectionError: String?
    @Published private(set) var quizContext: AIQuizContext?
    @Published var selectedQuizChats: Set<String> = []
    @Published var selectedQuizPaths: Set<String> = []
    @Published private(set) var generatingQuiz = false
    @Published private(set) var startingRecoveryTest = false
    @Published var showPlanWelcome = false
    @Published private(set) var quiz: UnderstandingQuiz?
    @Published private(set) var quizOutcome: QuizOutcome?
    @Published private(set) var quizError: String?
    @Published private(set) var preparingQuiz = false
    @Published private(set) var gradingQuiz = false
    @Published private(set) var clockNow = Date()
    @Published private(set) var demoJuice: Double?
    @Published var notice: String?
    @Published var selectedTab: DetailTab = .review
    @Published private(set) var codexProjects: [CodexProject] = []
    @Published private(set) var loadingProjects = false
    @Published private(set) var choosingProject = false
    @Published private(set) var projectListError: String?
    /// Actionable reason the Codex connection couldn't be made; nil when connected or not yet tried.
    @Published private(set) var codexSetupIssue: String?
    var onChooseProject: (() -> Void)?
    var onProjectChosen: (() -> Void)?
    var onShowDetails: ((DetailTab) -> Void)?
    private let projectStateFile: URL?
    private let injectedCodexHome: URL?
    /// Home folder for Claude Code and Gemini CLI histories. Fixtures inject an isolated one.
    private let agentHome: URL
    private let agentEnvironment: [String: String]
    /// Conventional Codex home (respects CODEX_HOME). Fixtures inject an isolated one.
    let codexHome: URL
    var codexConnected: Bool { data.codexDirectory != nil && codexSetupIssue == nil }
    var codexSourceLabel: String { ((data.codexDirectory ?? codexHome.appendingPathComponent("sessions").path) as NSString).abbreviatingWithTildeInPath }
    var selectedAgents: Set<AgentKind> { data.selectedAgents }
    var agentNames: String { AgentKind.names(selectedAgents) }
    var claudeProjectsDirectory: URL { AgentHome.claudeProjects(home: agentHome, environment: agentEnvironment) }
    var geminiDirectory: URL { AgentHome.geminiTmp(home: agentHome) }
    /// Whether this agent's local chat folder is available (Codex: connected without a setup issue).
    func agentFound(_ agent: AgentKind) -> Bool {
        switch agent {
        case .codex: return codexConnected
        case .claude: return AgentHome.isDirectory(claudeProjectsDirectory)
        case .gemini: return AgentHome.isDirectory(geminiDirectory)
        }
    }
    func agentDetail(_ agent: AgentKind) -> String {
        func label(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }
        switch agent {
        case .codex: return codexSetupIssue ?? (codexConnected ? "Reads local chats in \(codexSourceLabel)." : "Connect to read local Codex chats.")
        case .claude: return agentFound(.claude) ? "Reads local chats in \(label(claudeProjectsDirectory))." : "No Claude Code chats in \(label(claudeProjectsDirectory)) yet."
        case .gemini: return agentFound(.gemini) ? "Reads local chats in \(label(geminiDirectory))." : "No Gemini CLI chats in \(label(geminiDirectory)) yet."
        }
    }
    /// Selected agents whose chat folders are available. Messages from all of them are merged by time.
    var conversationSources: [ConversationSource] {
        selectedAgents.sorted().compactMap { agent in
            guard agentFound(agent) else { return nil }
            switch agent {
            case .codex: return data.codexDirectory.map { ConversationSource(agent: .codex, directory: URL(fileURLWithPath: $0)) }
            case .claude: return ConversationSource(agent: .claude, directory: claudeProjectsDirectory)
            case .gemini: return ConversationSource(agent: .gemini, directory: geminiDirectory)
            }
        }
    }
    var sourcesConnected: Bool { !conversationSources.isEmpty }
    private var codexOnly: Bool { selectedAgents == [.codex] }
    var onPinChanged: ((Bool) -> Void)?
    var onSummaryChanged: (() -> Void)?
    var juiceLevel: Double? {
        guard session != nil, storageError == nil, conversationEnabled, conversationError == nil else { return nil }
        if activeRecovery != nil { return 1 }
        return conversation?.juiceLevel
    }
    var petJuiceLevel: Double? { demoJuice ?? juiceLevel }
    var petMood: BuddyMood {
        guard let demoJuice else { return mood }
        return demoJuice >= 0.75 ? .driving : (demoJuice <= 0.25 ? .passenger : .cruise)
    }
    var juiceTitle: String {
        if session == nil { return "Pick a project" }
        if !sourcesConnected { return codexOnly ? "Codex not connected" : "No agent chats found" }
        if paused { return "Paused" }
        if !conversationEnabled { return "Chat coloring is off" }
        guard let level = juiceLevel else { return "Waiting for evidence" }
        if activeRecovery != nil { return "Refilled by a code check" }
        return level >= 0.75 ? "You're driving" : (level <= 0.25 ? "Take the wheel" : "Keep participating")
    }
    var petMessage: String {
        if demoJuice != nil { return "Previewing colors. Your real tracking is unchanged." }
        if storageError != nil { return "Tracking needs attention. Open Settings." }
        if session == nil { return "Choose a project to wake your pet." }
        if !sourcesConnected {
            if codexOnly { return codexSetupIssue ?? "Connect Codex to color your pet from this project's chats." }
            return "No local \(agentNames) chats found yet. Chat in this project, then refresh."
        }
        if paused { return "Tracking is paused. Resume to update your color." }
        if !conversationEnabled { return "Chat coloring is off for this project. Turn it on in Settings." }
        if conversationError != nil { return "Couldn't read \(agentNames) chats. Reconnect in Settings." }
        if activeRecovery != nil { return "You passed. Your color is back for a little while." }
        guard let level = juiceLevel else { return "Waiting for enough conversation to find your color." }
        if level >= 0.75 { return "You're thinking it through. Keep going." }
        if level <= 0.25 { return "A little too much autopilot. Show you know the code." }
        return "Stay involved. Share your reasoning or take a quick test."
    }
    func previewColor(_ preview: PetPreview) { previewJuice(preview.level) }
    func previewJuice(_ level: Double) { demoJuice = min(1, max(0, level.isFinite ? level : 0.5)); onSummaryChanged?() }
    func endPreview() { demoJuice = nil; onSummaryChanged?() }
    private let history: HistoryStore
    private let plan: any QuizPlanProvider
    private var connectTask: Task<Void, Never>?
    private var generateTask: Task<Void, Never>?
    private let monitor = CodexUsageMonitor()
    private let conversationReader = ConversationHistoryReader()
    private var lastConversationRefresh = Date.distantPast
    private var conversationRefreshTask: Task<Void, Never>?
    private var conversationRefreshQueued = false
    private var generation = 0
    private var quizRevision = 0
    private var timer: Timer?
    private var lastTick = Date()
    private var lastGitRefresh = Date.distantPast
    private var sleepObserver: NSObjectProtocol?
    private var historyReadable = true

    init(quizPlan: (any QuizPlanProvider)? = nil, projectStateFile: URL? = nil, codexHome: URL? = nil, agentHome: URL? = nil) {
        self.projectStateFile = projectStateFile
        injectedCodexHome = codexHome
        self.agentHome = agentHome ?? FileManager.default.homeDirectoryForCurrentUser
        agentEnvironment = agentHome == nil ? ProcessInfo.processInfo.environment : [:]
        self.codexHome = codexHome ?? CodexHome.directory()
        let arguments = ProcessInfo.processInfo.arguments
        let directory: URL
        if let index = arguments.firstIndex(of: "--data-directory"), arguments.indices.contains(index + 1) {
            directory = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        } else {
            directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Meatcheck", isDirectory: true)
        }
        history = HistoryStore(file: directory.appendingPathComponent("history.json"))
        plan = quizPlan ?? ChatGPTPlanConnection(directory: directory.appendingPathComponent("ChatGPT"))
        do { data = try history.load() }
        catch { historyReadable = false; storageError = "History could not be read. The original file has been preserved: \(error.localizedDescription)" }
        if data.codexDirectory != nil { usageStatus = "Paused · resume to capture" }
        Task { await refreshPlan(loadModels: false) }
    }
    var session: WorkSession? { data.sessions.first { $0.id == data.activeSessionID } }
    var changes: [FileChange] { snapshot?.changes ?? [] }
    var reviewedCount: Int { guard let session else { return 0 }; return changes.filter { session.isReviewed($0) }.count }
    var totalChanges: Int { snapshot?.totalCount ?? 0 }
    var conversationEnabled: Bool {
        guard let session else { return false }
        return data.enabledConversationProjects.contains(ProjectScope.canonical(session.projectPath))
    }
    var activeRecovery: QuizRecord? {
        guard storageError == nil, let session, conversationEnabled, conversationError == nil, gitError == nil,
              let report = conversation, let snapshot else { return nil }
        let context = QuizBuilder.context(changes: snapshot.changes, totalCount: snapshot.totalCount)
        return data.quizRecords.first { $0.isValid(sessionID: session.id, projectPath: session.projectPath, context: context, report: report, at: clockNow) }
    }
    var quizCooldown: Int {
        guard let session, let last = data.quizRecords.first(where: { $0.sessionID == session.id }), !last.passed else { return 0 }
        return max(0, Int(ceil(last.completedAt.addingTimeInterval(60).timeIntervalSince(clockNow))))
    }
    var needsCodeCheck: Bool {
        guard conversationEnabled, conversationError == nil, let report = conversation, report.complete else { return false }
        return [.cruise, .passenger].contains(report.mood) && activeRecovery == nil
    }
    var canStartQuiz: Bool { needsCodeCheck && canWrite && storageError == nil && demoJuice == nil && quizCooldown == 0 && !preparingQuiz && !gradingQuiz && !generatingQuiz && !connectingPlan && !disconnectingPlan }
    var activePlanAccount: PlanAccount? { planAccounts.first { $0.id == activePlanID } }
    var planReady: Bool { activePlanAccount?.connected == true && activePlanAccount?.sharing == true }
    private func applyPlan(_ state: PlanConnectionState, includesModels: Bool = true) {
        let previousID = activePlanID
        planAccounts = state.accounts; activePlanID = state.activeID; planSessionOnly = state.sessionOnly
        if includesModels || previousID != state.activeID || !planReady {
            planModels = state.models
            if !state.models.contains(where: { $0.slug == selectedPlanModel }) { selectedPlanModel = state.models.first?.slug ?? "" }
        }
    }
    @discardableResult
    func refreshPlan(loadModels: Bool = true) async -> Bool {
        do { applyPlan(try await plan.state(loadModels: loadModels), includesModels: loadModels); connectionError = nil; return true }
        catch {
            connectionError = error.localizedDescription
            if let state = try? await plan.state(loadModels: false) { applyPlan(state, includesModels: false) }
            return false
        }
    }
    private func presentPlanWelcomeIfNeeded() {
        if planReady && !data.planWelcomeShown { data.planWelcomeShown = true; persist(); showPlanWelcome = true }
    }
    func connectPlan(existingID: String? = nil) {
        guard !connectingPlan, !disconnectingPlan else { return }
        connectingPlan = true; connectionError = nil
        generateTask?.cancel(); clearQuiz()
        connectTask = Task { [weak self] in
            guard let self else { return }
            defer { connectingPlan = false }
            do {
                let state = try await plan.signIn(existingID: existingID, open: { url in
                    let opened = await MainActor.run { NSWorkspace.shared.open(url) }
                    if !opened { throw AIQuizError.connection("Couldn't open your browser. Try signing in again.") }
                })
                applyPlan(state)
                presentPlanWelcomeIfNeeded()
            } catch is CancellationError { connectionError = "Sign-in cancelled."; await refreshPlan(loadModels: false) }
            catch { connectionError = error.localizedDescription; if let state = try? await plan.state(loadModels: false) { applyPlan(state, includesModels: false); presentPlanWelcomeIfNeeded() } }
        }
    }
    func cancelPlanSignIn() { connectTask?.cancel(); Task { await plan.cancelSignIn() } }
    func selectPlan(_ id: String) {
        guard !connectingPlan, !disconnectingPlan, !generatingQuiz else { return }
        clearQuiz()
        Task { do { applyPlan(try await plan.select(id)); connectionError = nil } catch { connectionError = error.localizedDescription } }
    }
    func disconnectPlan() {
        guard !connectingPlan, !disconnectingPlan else { return }
        generateTask?.cancel(); connectTask?.cancel(); clearQuiz(); disconnectingPlan = true
        Task {
            defer { disconnectingPlan = false }
            do { applyPlan(try await plan.disconnect()); connectionError = nil }
            catch { connectionError = error.localizedDescription; if let state = try? await plan.state(loadModels: false) { applyPlan(state, includesModels: false) } }
        }
    }
    private func clearQuiz() { quizRevision += 1; quiz = nil; quizOutcome = nil; quizError = nil; quizContext = nil; selectedQuizChats = []; selectedQuizPaths = []; generateTask?.cancel() }
    func prepareQuizContext() async {
        guard let session, let report = conversation, canStartQuiz else { return }
        preparingQuiz = true; defer { preparingQuiz = false }
        clearQuiz(); let expected = generation, revision = quizRevision
        do {
            let root = URL(fileURLWithPath: session.projectPath)
            let (fresh, context) = try await Task.detached(priority: .userInitiated) {
                let fresh = try GitRepository.snapshot(at: root)
                return (fresh, try AIQuizContextBuilder.build(session: session, report: report, snapshot: fresh))
            }.value
            guard expected == generation, revision == quizRevision, conversationEnabled else { return }
            snapshot = fresh; gitError = nil; lastGitRefresh = Date(); clockNow = Date()
            quizContext = context; selectedQuizChats = Set(context.chats.map(\.id)); selectedQuizPaths = Set(context.code.map(\.path))
        } catch { if expected == generation, revision == quizRevision { quizError = error.localizedDescription } }
    }
    func generateContextQuiz() {
        guard canStartQuiz, planReady, !selectedPlanModel.isEmpty, let draft = quizContext else { return }
        let selected = draft.selecting(chats: selectedQuizChats, paths: selectedQuizPaths)
        guard !selected.chats.isEmpty, !selected.code.isEmpty else { quizError = "Select at least one chat excerpt and one code excerpt."; return }
        generatingQuiz = true; quizError = nil; quiz = nil; quizOutcome = nil
        let expected = generation, revision = quizRevision, model = selectedPlanModel
        generateTask = Task {
            defer { generatingQuiz = false }
            do {
                let before = try await Task.detached(priority: .utility) { try GitRepository.snapshot(at: URL(fileURLWithPath: selected.session.projectPath)) }.value
                guard generation == expected, revision == quizRevision else { return }
                guard QuizBuilder.context(changes: before.changes, totalCount: before.totalCount) == selected.codeContext,
                      let current = conversation, current.complete, current.messages.filter({ !selected.messageIDs.contains($0.id) }).count < 3 else {
                    quizContext = nil; quizError = "The code or chat changed since review. Refresh the context before generating questions."; return
                }
                try Task.checkCancellation()
                let generated = try await plan.generate(context: selected, model: model)
                let fresh = try await Task.detached(priority: .utility) { try GitRepository.snapshot(at: URL(fileURLWithPath: selected.session.projectPath)) }.value
                guard generation == expected, revision == quizRevision, conversationEnabled else { return }
                guard QuizBuilder.context(changes: fresh.changes, totalCount: fresh.totalCount) == selected.codeContext,
                      let current = conversation, current.complete, current.messages.filter({ !selected.messageIDs.contains($0.id) }).count < 3 else {
                    quizContext = nil; quizError = "The code or chat changed during generation. Refresh the context and generate a fresh check."; return
                }
                quiz = generated; snapshot = fresh; lastGitRefresh = Date(); onSummaryChanged?()
            } catch is CancellationError { if generation == expected, revision == quizRevision { quizError = "Generation cancelled. No refill was applied." } }
            catch {
                if generation == expected, revision == quizRevision {
                    quizError = error.localizedDescription
                    if let state = try? await plan.state(loadModels: false) { applyPlan(state, includesModels: false) }
                }
            }
        }
    }
    // Called only by the explicit Get color back flow, including its sign-in continuation.
    // Opening settings, reconnecting there, or background refresh never starts a paid request.
    func startRecoveryTest() async {
        guard !startingRecoveryTest, !generatingQuiz, quiz == nil, activeRecovery == nil, demoJuice == nil else { return }
        startingRecoveryTest = true; defer { startingRecoveryTest = false }
        await refreshConversation(force: true)
        guard !Task.isCancelled, needsCodeCheck else { return }
        guard await refreshPlan() else { quizError = connectionError; return }
        guard !Task.isCancelled, planReady, canStartQuiz else { return }
        guard !selectedPlanModel.isEmpty else { quizError = "No question model is available for this account. Try reconnecting in Settings."; return }
        await prepareQuizContext()
        guard quizContext != nil else { return }
        generateContextQuiz()
    }
    func retryRecoveryTest() async {
        guard canStartQuiz else { return }
        clearQuiz()
        await startRecoveryTest()
    }
    func cancelQuizGeneration() { generateTask?.cancel() }
    #if DEBUG
    // Local templates remain a fixture-only way to exercise grading and demo regression checks.
    func beginQuiz() async {
        guard let session, let report = conversation, canStartQuiz else { return }
        preparingQuiz = true; defer { preparingQuiz = false }
        clearQuiz(); let expected = generation, revision = quizRevision
        do {
            let root = URL(fileURLWithPath: session.projectPath)
            let (fresh, sources) = try await Task.detached(priority: .userInitiated) {
                let snapshot = try GitRepository.snapshot(at: root)
                return (snapshot, try QuizBuilder.readSources(projectPath: root.path, changes: snapshot.changes))
            }.value
            guard expected == generation, revision == quizRevision else { return }
            snapshot = fresh; gitError = nil; lastGitRefresh = Date(); clockNow = Date()
            quiz = QuizBuilder.build(changes: fresh.changes, sources: sources, totalCount: fresh.totalCount, session: session, report: report)
        } catch { quizError = error.localizedDescription }
    }
    #endif
    func submitQuiz(_ answers: [UUID: UUID]) async {
        guard let quiz, quizOutcome == nil, !gradingQuiz, let session, session.id == quiz.sessionID,
              conversationEnabled, conversation?.complete == true,
              let outcome = quiz.grade(answers) else { return }
        quizError = nil; gradingQuiz = true; defer { gradingQuiz = false }
        let expected = generation
        do {
            let fresh = try await Task.detached(priority: .userInitiated) { try GitRepository.snapshot(at: URL(fileURLWithPath: session.projectPath)) }.value
            guard expected == generation, self.quiz?.id == quiz.id else { return }
            clockNow = Date(); snapshot = fresh; gitError = nil; lastGitRefresh = Date()
            guard let currentReport = conversation, currentReport.complete, conversationError == nil else {
                quizError = "Chat evidence is unavailable. No color recovery was applied."; return
            }
            guard quiz.context == QuizBuilder.context(changes: fresh.changes, totalCount: fresh.totalCount),
                  clockNow >= quiz.createdAt, clockNow.timeIntervalSince(quiz.createdAt) < 15 * 60,
                  currentReport.messages.filter({ !quiz.messageIDs.contains($0.id) }).count < 3 else {
                clearQuiz(); quizError = "The code or conversation changed while this check was open. Start a fresh check."; return
            }
            quizOutcome = outcome
            data.quizRecords.insert(QuizRecord(quiz: quiz, outcome: outcome, messageIDs: Set(currentReport.messages.map(\.id)), at: clockNow), at: 0)
            if data.quizRecords.count > 200 { data.quizRecords.removeLast(data.quizRecords.count - 200) }
            persist(); onSummaryChanged?()
        } catch { if expected == generation { quizError = "Couldn't verify the code version. No color recovery was applied. \(error.localizedDescription)" } }
    }
    var mood: BuddyMood {
        guard storageError == nil else { return .observing }
        let base = BuddyMood.evaluate(session: session, paused: paused,
                                      conversation: conversationEnabled && conversationError == nil ? conversation : nil)
        if [.cruise, .passenger].contains(base), activeRecovery != nil { return .driving }
        return base
    }
    var caption: String {
        if storageError != nil { return "History needs attention. Open Settings." }
        if !paused, activeRecovery != nil, mood == .driving { return "3/3 on a code check. The refill lasts up to 15 minutes, until code changes or three new messages." }
        switch mood {
        case .ready: return "A little more you, a little less autopilot."
        case .paused: return "Capture is paused. Resume to refresh your juice."
        case .observing:
            if !conversationEnabled { return "Enable local chat evidence for this project to color your pet." }
            if conversationError != nil { return "Chat history is unavailable. No judgment made." }
            if conversation?.complete == false { return "Reading local history. Color stays neutral." }
            return "Not enough recent conversation evidence. Quiet work counts too."
        case .driving: return "Recent chats show sustained reasoning and verification."
        case .cruise: return "More of your reasoning is needed. Explain a decision, prediction, or test."
        case .passenger: return "Repeated approvals or handoffs with little reasoning. Take a code check or participate more."
        }
    }
    func setConversationEnabled(_ enabled: Bool) {
        guard let session, canWrite else { return }
        let project = ProjectScope.canonical(session.projectPath)
        if enabled { data.enabledConversationProjects.insert(project) }
        else { data.enabledConversationProjects.remove(project) }
        clearQuiz(); conversation = nil; conversationError = nil; lastConversationRefresh = .distantPast
        generation += 1; persist()
        Task {
            await conversationReader.reset()
            if enabled { await refreshConversation(force: true) }
        }
    }
    func excludeConversationMessage(_ id: String) {
        clearQuiz(); data.excludedConversationMessages.insert(id); persist()
        Task { await refreshConversation(force: true) }
    }
    func restoreConversationMessages() {
        clearQuiz(); data.excludedConversationMessages.removeAll(); persist()
        Task { await refreshConversation(force: true) }
    }
    func refreshConversation(force: Bool = false) async {
        guard session != nil, conversationEnabled, sourcesConnected else { return }
        if let pending = conversationRefreshTask {
            if force {
                // The running read could belong to a previous project or connection.
                conversationRefreshQueued = true
                await pending.value
            }
            return
        }
        guard force || (!paused && Date().timeIntervalSince(lastConversationRefresh) >= 30) else { return }
        analyzingConversation = true
        let task = Task {
            defer {
                conversationRefreshTask = nil
                analyzingConversation = false
            }
            repeat {
                conversationRefreshQueued = false
                await readConversation()
            } while conversationRefreshQueued
        }
        conversationRefreshTask = task
        await task.value
    }
    private func readConversation() async {
        let sources = conversationSources
        guard let session, conversationEnabled, !sources.isEmpty else { return }
        let expected = generation
        do {
            let report = try await conversationReader.poll(sources: sources, projectPath: session.projectPath,
                                                            excluding: data.excludedConversationMessages)
            guard generation == expected, conversationEnabled else { return }
            conversation = report; conversationError = nil; lastConversationRefresh = Date(); onSummaryChanged?()
        } catch {
            guard generation == expected else { return }
            conversation = nil; conversationError = "\(error.localizedDescription) Use Reconnect in Settings to retry."
            lastConversationRefresh = Date(); onSummaryChanged?()
        }
    }
    /// Small explicit action from the pet: re-read code and chats now, or reconnect agents if needed.
    func refreshColor() async {
        guard session != nil, demoJuice == nil else { return }
        if !sourcesConnected || conversationError != nil { connectAgents(); return }
        await refresh(forceGit: true); await refreshConversation(force: true)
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
        selectedTab = .projects; onChooseProject?()
        Task { await refreshCodexProjects() }
    }
    func showSetup() { if let onShowDetails { onShowDetails(.setup) } else { selectedTab = .setup } }
    private var projectCatalogFile: URL {
        if let projectStateFile { return projectStateFile }
        if let injectedCodexHome { return CodexProjectCatalog.stateFile(codexHome: injectedCodexHome) }
        return CodexProjectCatalog.stateFile(historyDirectory: data.codexDirectory)
    }
    func refreshCodexProjects() async {
        guard !loadingProjects else { return }
        loadingProjects = true; projectListError = nil; defer { loadingProjects = false }
        let file = projectCatalogFile, agents = selectedAgents, names = agentNames
        let claudeState = AgentHome.claudeState(home: agentHome, environment: agentEnvironment), gemini = geminiDirectory, home = agentHome
        let (merged, issue) = await Task.detached(priority: .userInitiated) { () -> ([CodexProject], String?) in
            var lists: [[CodexProject]] = [], issues: [String] = []
            if agents.contains(.codex) {
                if !FileManager.default.fileExists(atPath: file.path) {
                    if agents == [.codex] { issues.append("No Codex projects found yet. Open Codex, add a project, then refresh.") }
                } else {
                    do { lists.append(try CodexProjectCatalog.load(from: file)) }
                    catch { issues.append("Couldn't read the Codex project list. Open Codex, then refresh. " + error.localizedDescription) }
                }
            }
            if agents.contains(.claude) {
                do { lists.append(try AgentProjectCatalog.claude(stateFile: claudeState, home: home)) }
                catch { issues.append("Couldn't read Claude Code's project list. " + error.localizedDescription) }
            }
            if agents.contains(.gemini) { lists.append(AgentProjectCatalog.gemini(tmp: gemini, home: home)) }
            return (AgentProjectCatalog.merge(lists), issues.first)
        }.value
        codexProjects = merged
        projectListError = issue ?? (merged.isEmpty ? "No projects found yet. Chat in a project with \(names), then refresh." : nil)
    }
    /// Turns an agent's chats on or off as a color source. At least one agent stays selected.
    func setAgent(_ agent: AgentKind, enabled: Bool) {
        guard canWrite else { return }
        var next = data.selectedAgents
        if enabled { next.insert(agent) } else { next.remove(agent) }
        guard !next.isEmpty, next != data.selectedAgents else { return }
        data.selectedAgents = next
        clearQuiz(); conversation = nil; conversationError = nil; lastConversationRefresh = .distantPast; generation += 1
        if agent == .codex { if enabled { adoptCodexSessions() } else { codexSetupIssue = nil } }
        persist(); onSummaryChanged?()
        Task {
            await conversationReader.reset()
            await refreshCodexProjects()
            await refreshConversation(force: true)
        }
    }
    func selectCodexProject(_ project: CodexProject) async {
        // Only projects from the current Codex catalog can be tracked; no arbitrary folders.
        guard canWrite, !choosingProject, codexProjects.contains(where: { $0.id == project.id }) else { return }
        guard project.available else { projectListError = "\(project.label) has no folder on this Mac (remote, cloud-only, or moved). Pick another project."; return }
        choosingProject = true; defer { choosingProject = false }
        let path = ProjectScope.canonical(project.path)
        // Picking a project is the one-step setup: connect the standard Codex chats folder if needed.
        let sourceChanged = selectedAgents.contains(.codex) ? adoptCodexSessions() : false
        // Selecting the same root resumes its existing session without erasing evidence.
        if session?.projectPath == path {
            updateSession { $0.projectLabel = project.label }
            if !conversationEnabled { setConversationEnabled(true) }
            else if sourceChanged { lastConversationRefresh = .distantPast; await conversationReader.reset() }
            resume(); onProjectChosen?(); return
        }
        endSession()
        var newSession = WorkSession(projectPath: path); newSession.projectLabel = project.label
        data.sessions.insert(newSession, at: 0); data.activeSessionID = newSession.id
        data.enabledConversationProjects.insert(path)
        clearQuiz(); generation += 1; conversation = nil; conversationError = nil; lastConversationRefresh = .distantPast
        paused = false; snapshot = nil; gitError = nil; lastGitRefresh = .distantPast; lastTick = Date()
        usageStatus = codexConnected ? "Waiting for new usage" : "Not connected"
        persist()
        await monitor.reset(projectPath: path); await conversationReader.reset()
        await refresh(forceGit: true); await refreshConversation(force: true)
        onProjectChosen?()
    }
    /// Points at the saved sessions folder if it still exists, else `<Codex home>/sessions`.
    /// Returns true when the source changed. Never opens a Finder panel.
    @discardableResult
    private func adoptCodexSessions() -> Bool {
        switch CodexHome.sessions(saved: data.codexDirectory, codexHome: codexHome) {
        case .missing(let expected):
            codexSetupIssue = "No Codex chats found in \((expected as NSString).abbreviatingWithTildeInPath). Open Codex and chat in a project, then choose Connect Codex."
            if conversation != nil || analyzingConversation {
                clearQuiz(); conversation = nil; conversationError = nil; generation += 1
            }
            return false
        case .found(let path):
            codexSetupIssue = nil
            guard data.codexDirectory != path else { return false }
            clearQuiz(); data.codexDirectory = path; conversation = nil; conversationError = nil
            lastConversationRefresh = .distantPast; generation += 1; persist()
            return true
        }
    }
    func connectCodex() { connectAgents() }
    /// Connects (or retries) the selected agents and immediately recolors the selected project.
    func connectAgents() {
        guard canWrite else { codexSetupIssue = "Meatcheck can't save settings right now. See Settings."; return }
        let changed = selectedAgents.contains(.codex) ? adoptCodexSessions() : false
        guard sourcesConnected else { onSummaryChanged?(); return }
        let retry = conversationError != nil
        conversationError = nil
        usageStatus = paused ? "Paused · resume to capture" : "Waiting for new usage"
        onSummaryChanged?()
        if changed { Task { await refreshCodexProjects() } }
        guard let session else { return }
        let expected = generation
        Task {
            if changed || retry { await conversationReader.reset() }
            if changed { await monitor.reset(projectPath: session.projectPath) }
            guard expected == generation else { return }
            await refresh(); await refreshConversation(force: true)
        }
    }
    func disconnectCodex() {
        clearQuiz(); data.codexDirectory = nil; codexSetupIssue = nil; conversation = nil; conversationError = nil; Task { await conversationReader.reset() }; generation += 1; usageError = nil; usageStatus = "Not connected"; persist(); onSummaryChanged?()
    }
    func pause() {
        guard session != nil else { return }
        paused = true; generation += 1; usageStatus = data.codexDirectory == nil ? "Not connected" : "Paused · resume to capture"
        persist()
    }
    func resume() {
        guard let session, historyReadable else { return }
        generation += 1; let expected = generation
        paused = false; lastTick = Date(); persist()
        usageStatus = data.codexDirectory == nil ? "Not connected" : "Waiting for new usage"
        Task {
            guard generation == expected else { return }
            await monitor.reset(projectPath: session.projectPath)
            guard generation == expected else { return }
            await refresh(); await refreshConversation(force: true)
        }
    }
    func endSession() {
        if session != nil { updateSession { $0.endedAt = Date() } }
        clearQuiz(); data.activeSessionID = nil; conversation = nil; conversationError = nil; Task { await conversationReader.reset() }; generation += 1; paused = true; snapshot = nil; gitError = nil
        usageStatus = data.codexDirectory == nil ? "Not connected" : "Start a session to capture"
        persist()
    }
    func tick() async {
        let priorMood = mood
        let now = Date(); clockNow = now
        if mood != priorMood { onSummaryChanged?() }
        let elapsed = min(10, max(0, now.timeIntervalSince(lastTick))); lastTick = now
        guard !paused, session != nil else { return }
        if data.reminderMinutes > 0 && totalChanges > 0 && mood != .driving {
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
                snapshot = next; gitError = nil; lastGitRefresh = Date(); onSummaryChanged?()
            } catch {
                guard expectedGeneration == generation else { return }
                gitError = error.localizedDescription; snapshot = nil; onSummaryChanged?()
            }
        }
        guard !paused, selectedAgents.contains(.codex), let source = data.codexDirectory, expectedGeneration == generation else { return }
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
