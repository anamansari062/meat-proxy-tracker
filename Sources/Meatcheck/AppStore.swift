import AppKit
import Combine
import Foundation
import MeatcheckCore

enum DetailTab: String, CaseIterable { case setup = "Set up", projects = "Projects", evidence = "Chat evidence", review = "Review", checks = "Reflections", quiz = "Code check", history = "History", settings = "Settings" }

@MainActor
final class AppStore: ObservableObject {
    @Published private(set) var data = AppData()
    @Published private(set) var snapshot: RepositorySnapshot?
    private var transcriptCodeContext: String?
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
    @Published private(set) var quizContext: AIQuizContext?
    @Published var selectedQuizChats: Set<String> = []
    @Published var selectedQuizPaths: Set<String> = []
    @Published private(set) var generatingQuiz = false
    @Published private(set) var startingRecoveryTest = false
    @Published private(set) var quiz: UnderstandingQuiz?
    @Published private(set) var quizOutcome: QuizOutcome?
    @Published private(set) var quizError: String?
    @Published private(set) var quizKeyRejected = false
    @Published private(set) var ownAPIKeyHint: String?
    @Published private(set) var preparingQuiz = false
    @Published private(set) var gradingQuiz = false
    @Published private(set) var clockNow = Date()
    @Published private(set) var demoJuice: Double?
    @Published var notice: String?
    @Published var selectedTab: DetailTab = .review
    /// The pet's popover is expanded to show the Get color back test inline.
    @Published var quizExpanded = false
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
    /// Agents whose chat folders exist on this Mac. Every one found is read; there is nothing to connect.
    var detectedAgents: Set<AgentKind> { Set(AgentKind.allCases.filter(agentFound)) }
    var agentNames: String { detectedAgents.isEmpty ? "Codex, Claude Code, or Gemini CLI" : AgentKind.names(detectedAgents) }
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
        case .codex: return codexConnected ? "Reads local chats in \(codexSourceLabel)." : "No Codex chats in \(codexSourceLabel) yet."
        case .claude: return agentFound(.claude) ? "Reads local chats in \(label(claudeProjectsDirectory))." : "No Claude Code chats in \(label(claudeProjectsDirectory)) yet."
        case .gemini: return agentFound(.gemini) ? "Reads local chats in \(label(geminiDirectory))." : "No Gemini CLI chats in \(label(geminiDirectory)) yet."
        }
    }
    /// Every agent whose chat folder is available. Messages from all of them are merged by time.
    var conversationSources: [ConversationSource] {
        AgentKind.allCases.compactMap { agent in
            guard agentFound(agent) else { return nil }
            switch agent {
            case .codex: return data.codexDirectory.map { ConversationSource(agent: .codex, directory: URL(fileURLWithPath: $0)) }
            case .claude: return ConversationSource(agent: .claude, directory: claudeProjectsDirectory)
            case .gemini: return ConversationSource(agent: .gemini, directory: geminiDirectory)
            }
        }
    }
    var sourcesConnected: Bool { !conversationSources.isEmpty }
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
        if !sourcesConnected { return "No agent chats found" }
        if paused { return "Paused" }
        if !conversationEnabled { return "Chat coloring is off" }
        guard let level = juiceLevel else { return "Waiting for evidence" }
        if activeRecovery != nil { return "Refilled by a code check" }
        return level >= 0.75 ? "You're driving" : (level <= 0.25 ? "Take the wheel" : "Keep participating")
    }
    var petMessage: String {
        if demoJuice != nil { return "Previewing colors. Your real tracking is unchanged." }
        if storageError != nil { return "Tracking needs attention. Open Settings." }
        if session == nil {
            return data.followLatestProject ? "Chat with \(agentNames) in a project and your pet will follow it." : "Choose a project to wake your pet."
        }
        if !sourcesConnected { return "No \(agentNames) chats on this Mac yet. Chat in this project and your pet will color itself." }
        if paused { return "Tracking is paused. Resume to update your color." }
        if !conversationEnabled { return "Chat coloring is off for this project. Turn it on in Settings." }
        if conversationError != nil { return "Couldn't read your \(agentNames) chats. Click Refresh color to retry." }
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
    /// Local storage (macOS Keychain in production, in-memory in isolated tests) for the user's own Claude API key.
    private let apiKeyStore: any APIKeyStore
    private let directQuizServiceFactory: @Sendable (String) -> any QuizGenerator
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
    private var wakeObserver: NSObjectProtocol?
    private var historyReadable = true
    private var pausedForSleep = false
    private var lastFollowCheck = Date.distantPast
    private var following = false

    init(
        apiKeyStore: (any APIKeyStore)? = nil,
        directQuizServiceFactory: @escaping @Sendable (String) -> any QuizGenerator = { DirectAnthropicQuizService(apiKey: $0) },
        projectStateFile: URL? = nil,
        codexHome: URL? = nil,
        agentHome: URL? = nil
    ) {
        self.projectStateFile = projectStateFile
        let arguments = ProcessInfo.processInfo.arguments
        // `--agent-home <dir>` stands in for the home folder, so fixture runs never read real agent chats.
        let isolatedHome = arguments.firstIndex(of: "--agent-home").flatMap { arguments.indices.contains($0 + 1) ? URL(fileURLWithPath: arguments[$0 + 1], isDirectory: true) : nil }
        injectedCodexHome = codexHome ?? isolatedHome?.appendingPathComponent(".codex", isDirectory: true)
        self.agentHome = agentHome ?? isolatedHome ?? FileManager.default.homeDirectoryForCurrentUser
        agentEnvironment = (agentHome ?? isolatedHome) == nil ? ProcessInfo.processInfo.environment : [:]
        self.codexHome = injectedCodexHome ?? CodexHome.directory()
        let directory: URL
        let isolatedDataDirectory: Bool
        if let index = arguments.firstIndex(of: "--data-directory"), arguments.indices.contains(index + 1) {
            directory = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
            isolatedDataDirectory = true
        } else {
            directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Meatcheck", isDirectory: true)
            isolatedDataDirectory = false
        }
        history = HistoryStore(file: directory.appendingPathComponent("history.json"))
        self.apiKeyStore = apiKeyStore ?? (isolatedDataDirectory ? MemoryAPIKeyStore() : KeychainAPIKeyStore())
        self.directQuizServiceFactory = directQuizServiceFactory
        ownAPIKeyHint = self.apiKeyStore.load().map(AnthropicAPIKey.mask)
        do { data = try history.load() }
        catch { historyReadable = false; storageError = "History could not be read. The original file has been preserved: \(error.localizedDescription)" }
        // Find Codex's chats folder up front so every agent present counts from the first moment.
        if historyReadable { adoptCodexSessions() }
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
    /// Projects inside ~/Documents, ~/Desktop, or ~/Downloads never trigger macOS folder prompts;
    /// code checks read recent edits from local agent transcripts instead of running `git` there.
    private func usesTranscriptCode(for projectPath: String) -> Bool {
        ProtectedFolders.isProtected(projectPath, home: agentHome)
    }
    private var currentCodeContext: String? {
        if let snapshot { return QuizBuilder.context(changes: snapshot.changes, totalCount: snapshot.totalCount) }
        return transcriptCodeContext
    }
    var activeRecovery: QuizRecord? {
        guard storageError == nil, let session, conversationEnabled, conversationError == nil, gitError == nil,
              let report = conversation, let context = currentCodeContext else { return nil }
        return data.quizRecords.first { $0.isValid(sessionID: session.id, projectPath: session.projectPath, context: context, report: report, at: clockNow) }
    }
    /// True only while a recently passed Get color back refill could still be active (up to 15 minutes).
    /// Outside that window, background refreshes never run `git` or touch project files on disk.
    private var hasActiveRecoveryCandidate: Bool {
        guard let session else { return false }
        return data.quizRecords.contains {
            $0.passed && $0.sessionID == session.id && $0.projectPath == session.projectPath &&
            clockNow >= $0.completedAt && clockNow.timeIntervalSince($0.completedAt) < 15 * 60
        }
    }
    func isProjectAvailable(_ project: CodexProject) -> Bool {
        project.isAvailable(home: agentHome)
    }
    var quizCooldown: Int {
        guard let session, let last = data.quizRecords.first(where: { $0.sessionID == session.id }), !last.passed else { return 0 }
        return max(0, Int(ceil(last.completedAt.addingTimeInterval(60).timeIntervalSince(clockNow))))
    }
    var needsCodeCheck: Bool {
        guard conversationEnabled, conversationError == nil, let report = conversation, report.complete else { return false }
        return [.cruise, .passenger].contains(report.mood) && activeRecovery == nil
    }
    var canStartQuiz: Bool { needsCodeCheck && canWrite && storageError == nil && demoJuice == nil && quizCooldown == 0 && !preparingQuiz && !gradingQuiz && !generatingQuiz }
    var usingOwnAPIKey: Bool { ownAPIKeyHint != nil }
    /// Tests need the user's own Claude API key; there is no hosted service.
    var quizServiceAvailable: Bool { usingOwnAPIKey }
    var quizSharingAccepted: Bool { data.quizSharingAccepted }
    /// One-time consent before any chat or code excerpt leaves this Mac. Turning it off stops future requests.
    func setQuizSharing(_ accepted: Bool) {
        guard canWrite, data.quizSharingAccepted != accepted else { return }
        if !accepted { generateTask?.cancel(); clearQuiz() }
        data.quizSharingAccepted = accepted; persist()
    }
    /// Saves the user's own Claude API key in this Mac's Keychain. It is sent only to Anthropic, when a test starts.
    @discardableResult
    func saveOwnAPIKey(_ raw: String) -> String? {
        do {
            try apiKeyStore.save(raw)
            ownAPIKeyHint = apiKeyStore.load().map(AnthropicAPIKey.mask)
            quizKeyRejected = false
            quizError = nil
            return nil
        } catch {
            return error.localizedDescription
        }
    }
    /// Removes the user's Claude API key from Keychain. Tests are unavailable until a key is added again.
    @discardableResult
    func removeOwnAPIKey() -> String? {
        do {
            try apiKeyStore.delete()
            ownAPIKeyHint = nil
            quizKeyRejected = false
            clearQuiz()
            return nil
        } catch {
            return error.localizedDescription
        }
    }
    /// The kind chosen by hand for the current project, or nil when it follows detection.
    var chosenProjectKind: ProjectKind? { session.flatMap { data.projectKinds[$0.projectPath] } }
    /// The kind the next (or current) test focuses on.
    var projectKind: ProjectKind? { chosenProjectKind ?? quizContext?.guess?.kind }
    /// Sets the project kind by hand (nil goes back to detection). A test that isn't answered yet is remade for the new focus.
    func setProjectKind(_ kind: ProjectKind?) {
        guard canWrite, let path = session?.projectPath, data.projectKinds[path] != kind else { return }
        data.projectKinds[path] = kind; persist()
        if let context = quizContext { quizContext = context.with(kind: kind ?? context.guess?.kind ?? context.kind) }
        let unanswered = quiz != nil && quizOutcome == nil
        guard activeRecovery == nil, unanswered || generatingQuiz || quizError != nil else { return }
        let running = generateTask
        running?.cancel()
        Task {
            await running?.value
            await retryRecoveryTest()
        }
    }
    private func quizGenerator() -> (any QuizGenerator)? { apiKeyStore.load().map(directQuizServiceFactory) }
    private func clearQuiz() {
        quizRevision += 1; quiz = nil; quizOutcome = nil; quizError = nil
        quizKeyRejected = false
        quizContext = nil; selectedQuizChats = []; selectedQuizPaths = []; generateTask?.cancel()
    }
    func prepareQuizContext() async {
        guard let session, let report = conversation, canStartQuiz else { return }
        preparingQuiz = true; defer { preparingQuiz = false }
        clearQuiz(); let expected = generation, revision = quizRevision
        let sources = conversationSources
        let useTranscript = usesTranscriptCode(for: session.projectPath)
        let chosenKind = data.projectKinds[session.projectPath]
        do {
            if useTranscript {
                let (transcript, context) = try await Task.detached(priority: .userInitiated) {
                    let transcript = TranscriptCodeExtractor.extract(sources: sources, projectPath: session.projectPath)
                    return (transcript, try AIQuizContextBuilder.build(session: session, report: report, transcript: transcript, kind: chosenKind))
                }.value
                guard expected == generation, revision == quizRevision, conversationEnabled else { return }
                snapshot = nil; transcriptCodeContext = transcript.codeContext; gitError = nil; lastGitRefresh = Date(); clockNow = Date()
                quizContext = context; selectedQuizChats = Set(context.chats.map(\.id)); selectedQuizPaths = Set(context.code.map(\.path))
            } else {
                let root = URL(fileURLWithPath: session.projectPath)
                let (fresh, transcript, context) = try await Task.detached(priority: .userInitiated) { () -> (RepositorySnapshot?, TranscriptCodeSnapshot?, AIQuizContext) in
                    let files = GitRepository.trackedFiles(at: root)
                    if let fresh = try? GitRepository.snapshot(at: root),
                       let gitContext = try? AIQuizContextBuilder.build(session: session, report: report, snapshot: fresh, projectFiles: files, kind: chosenKind) {
                        return (fresh, nil, gitContext)
                    }
                    let transcript = TranscriptCodeExtractor.extract(sources: sources, projectPath: session.projectPath)
                    if !transcript.excerpts.isEmpty {
                        return (nil, transcript, try AIQuizContextBuilder.build(session: session, report: report, transcript: transcript, kind: chosenKind))
                    }
                    let fresh = try GitRepository.snapshot(at: root)
                    return (fresh, nil, try AIQuizContextBuilder.build(session: session, report: report, snapshot: fresh, projectFiles: files, kind: chosenKind))
                }.value
                guard expected == generation, revision == quizRevision, conversationEnabled else { return }
                snapshot = fresh; transcriptCodeContext = transcript?.codeContext; gitError = nil; lastGitRefresh = Date(); clockNow = Date()
                quizContext = context; selectedQuizChats = Set(context.chats.map(\.id)); selectedQuizPaths = Set(context.code.map(\.path))
            }
        } catch { if expected == generation, revision == quizRevision { quizError = error.localizedDescription } }
    }
    func generateContextQuiz() {
        guard canStartQuiz, let generator = quizGenerator(), data.quizSharingAccepted, let draft = quizContext else { return }
        let selected = draft.selecting(chats: selectedQuizChats, paths: selectedQuizPaths)
        guard !selected.chats.isEmpty, !selected.code.isEmpty else { quizError = "Select at least one chat excerpt and one code excerpt."; return }
        generatingQuiz = true; quizError = nil; quizKeyRejected = false; quiz = nil; quizOutcome = nil
        let expected = generation, revision = quizRevision
        let isTranscriptBacked = selected.codeContext.hasPrefix("transcript:")
        let sources = conversationSources
        generateTask = Task {
            defer { generatingQuiz = false }
            do {
                let beforeContext: String
                if isTranscriptBacked {
                    beforeContext = await Task.detached(priority: .utility) {
                        TranscriptCodeExtractor.extract(sources: sources, projectPath: selected.session.projectPath).codeContext
                    }.value
                } else {
                    let before = try await Task.detached(priority: .utility) { try GitRepository.snapshot(at: URL(fileURLWithPath: selected.session.projectPath)) }.value
                    beforeContext = QuizBuilder.context(changes: before.changes, totalCount: before.totalCount)
                }
                guard generation == expected, revision == quizRevision else { return }
                guard beforeContext == selected.codeContext,
                      let current = conversation, current.complete, current.messages.filter({ !selected.messageIDs.contains($0.id) }).count < 3 else {
                    quizContext = nil; quizError = "The code or chat changed since review. Refresh the context before generating questions."; return
                }
                try Task.checkCancellation()
                let generated = try await generator.generate(context: selected)
                let afterContext: String
                var freshSnapshot: RepositorySnapshot? = nil
                if isTranscriptBacked {
                    afterContext = await Task.detached(priority: .utility) {
                        TranscriptCodeExtractor.extract(sources: sources, projectPath: selected.session.projectPath).codeContext
                    }.value
                } else {
                    let fresh = try await Task.detached(priority: .utility) { try GitRepository.snapshot(at: URL(fileURLWithPath: selected.session.projectPath)) }.value
                    freshSnapshot = fresh
                    afterContext = QuizBuilder.context(changes: fresh.changes, totalCount: fresh.totalCount)
                }
                guard generation == expected, revision == quizRevision, conversationEnabled else { return }
                guard afterContext == selected.codeContext,
                      let current = conversation, current.complete, current.messages.filter({ !selected.messageIDs.contains($0.id) }).count < 3 else {
                    quizContext = nil; quizError = "The code or chat changed during generation. Refresh the context and generate a fresh check."; return
                }
                quiz = generated
                if let freshSnapshot { snapshot = freshSnapshot; transcriptCodeContext = nil } else { snapshot = nil; transcriptCodeContext = afterContext }
                lastGitRefresh = Date(); onSummaryChanged?()
            } catch is CancellationError { if generation == expected, revision == quizRevision { quizError = "Generation cancelled. No refill was applied." } }
            catch let error as AIQuizError {
                guard generation == expected, revision == quizRevision else { return }
                if error == .invalidAPIKey { quizKeyRejected = true }
                quizError = error.localizedDescription
            } catch {
                if generation == expected, revision == quizRevision {
                    quizError = error.localizedDescription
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
        guard quizServiceAvailable else { quizError = AIQuizError.notConfigured.localizedDescription; return }
        // The test view asks for consent first; nothing is sent until then.
        guard !Task.isCancelled, data.quizSharingAccepted, canStartQuiz else { return }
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
        let isTranscriptBacked = quiz.context.hasPrefix("transcript:")
        let sources = conversationSources
        do {
            let freshContext: String
            if isTranscriptBacked {
                freshContext = await Task.detached(priority: .userInitiated) {
                    TranscriptCodeExtractor.extract(sources: sources, projectPath: session.projectPath).codeContext
                }.value
                guard expected == generation, self.quiz?.id == quiz.id else { return }
                clockNow = Date(); snapshot = nil; transcriptCodeContext = freshContext; gitError = nil; lastGitRefresh = Date()
            } else {
                let fresh = try await Task.detached(priority: .userInitiated) { try GitRepository.snapshot(at: URL(fileURLWithPath: session.projectPath)) }.value
                guard expected == generation, self.quiz?.id == quiz.id else { return }
                clockNow = Date(); snapshot = fresh; transcriptCodeContext = nil; gitError = nil; lastGitRefresh = Date()
                freshContext = QuizBuilder.context(changes: fresh.changes, totalCount: fresh.totalCount)
            }
            guard let currentReport = conversation, currentReport.complete, conversationError == nil else {
                quizError = "Chat evidence is unavailable. No color recovery was applied."; return
            }
            guard quiz.context == freshContext,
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
            conversation = nil; conversationError = "\(error.localizedDescription) Click Refresh color to retry."
            lastConversationRefresh = Date(); onSummaryChanged?()
        }
    }
    /// Small explicit action from the pet: re-read chats now (and Git only if an active refill needs checking).
    func refreshColor() async {
        guard session != nil, demoJuice == nil else { return }
        if !sourcesConnected || conversationError != nil { reconnectAgents(); return }
        await refresh(forceGit: hasActiveRecoveryCandidate); await refreshConversation(force: true)
    }
    var dataDirectory: URL { history.file.deletingLastPathComponent() }
    var canWrite: Bool { historyReadable }

    /// Starts tracking with no setup: finds agent folders, resumes the last project, then follows new activity.
    func startTimers() {
        if session != nil { resume() }
        Task { await followLatestProject(force: true) }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
        let center = NSWorkspace.shared.notificationCenter
        sleepObserver = center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.paused else { return }
                self.pause(); self.pausedForSleep = true
            }
        }
        wakeObserver = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.pausedForSleep else { return }
                self.pausedForSleep = false; self.resume()
            }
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
    /// Opens the test inside the pet's popover, which grows to fit it.
    func showQuizInline() {
        quizExpanded = true
        if let onShowDetails { onShowDetails(.quiz) } else { selectedTab = .quiz }
    }
    /// Collapses the popover when it closes, unless a test is still being made or answered.
    func popoverClosed() {
        let inProgress = (quiz != nil && quizOutcome == nil) || generatingQuiz || preparingQuiz || startingRecoveryTest
        if !inProgress { quizExpanded = false }
    }
    func showSettings() { if let onShowDetails { onShowDetails(.settings) } else { selectedTab = .settings } }
    private var projectCatalogFile: URL {
        if let projectStateFile { return projectStateFile }
        if let injectedCodexHome { return CodexProjectCatalog.stateFile(codexHome: injectedCodexHome) }
        return CodexProjectCatalog.stateFile(historyDirectory: data.codexDirectory)
    }
    func refreshCodexProjects() async {
        guard !loadingProjects else { return }
        loadingProjects = true; projectListError = nil; defer { loadingProjects = false }
        let file = projectCatalogFile, names = agentNames, roots = recentRoots
        let claudeState = AgentHome.claudeState(home: agentHome, environment: agentEnvironment), gemini = geminiDirectory, home = agentHome
        let (merged, issue) = await Task.detached(priority: .userInitiated) { () -> ([CodexProject], String?) in
            // Every agent's list is read when present; a missing one just contributes nothing.
            var lists: [[CodexProject]] = [], issues: [String] = []
            if FileManager.default.fileExists(atPath: file.path) {
                do { lists.append(try CodexProjectCatalog.load(from: file)) }
                catch { issues.append("Couldn't read the Codex project list. Open Codex, then refresh. " + error.localizedDescription) }
            }
            do { lists.append(try AgentProjectCatalog.claude(stateFile: claudeState, home: home)) }
            catch { issues.append("Couldn't read Claude Code's project list. " + error.localizedDescription) }
            lists.append(AgentProjectCatalog.gemini(tmp: gemini, home: home))
            // Folders you chatted in recently are listed even when no agent saved them (for example T3 Code projects),
            // and recently used projects come first.
            let saved = AgentProjectCatalog.merge(lists).map(\.path)
            let recent = RecentProjectFinder.activity(roots: roots, home: home, knownProjects: saved)
            let rank = Dictionary(recent.enumerated().map { ($1.path, $0) }, uniquingKeysWith: min)
            let merged = AgentProjectCatalog.merge(lists + [AgentProjectCatalog.recent(recent)]).enumerated()
                .sorted { (rank[$0.element.path] ?? Int.max, $0.offset) < (rank[$1.element.path] ?? Int.max, $1.offset) }.map(\.element)
            return (merged, issues.first)
        }.value
        codexProjects = merged
        projectListError = issue ?? (merged.isEmpty ? "No projects found yet. Chat in a project with \(names), then refresh." : nil)
    }
    /// Manual choice from the project list. It pins that project, so the pet stops following new activity.
    func selectCodexProject(_ project: CodexProject) async {
        // Only projects from the agents' saved lists can be tracked; no arbitrary folders.
        guard canWrite, !choosingProject, codexProjects.contains(where: { $0.id == project.id }) else { return }
        guard isProjectAvailable(project) else { projectListError = "\(project.label) has no folder on this Mac (remote, cloud-only, or moved). Pick another project."; return }
        choosingProject = true; defer { choosingProject = false }
        if data.followLatestProject { data.followLatestProject = false; persist() }
        await activate(path: ProjectScope.canonical(project.path), label: project.label)
        onProjectChosen?()
    }
    /// Turns following back on and jumps to the project you last chatted in.
    func setFollowLatestProject(_ follow: Bool) {
        guard canWrite, data.followLatestProject != follow else { return }
        data.followLatestProject = follow; persist(); onSummaryChanged?()
        if follow { Task { await followLatestProject(force: true) } }
    }
    /// Picks up agents installed since launch, then switches to the project of your newest agent chat
    /// unless you pinned one or paused. Runs at most every 30 seconds; reads file dates and a small slice of the newest transcripts.
    func followLatestProject(force: Bool = false) async {
        guard canWrite, demoJuice == nil, !choosingProject, !following, session == nil || !paused else { return }
        guard force || Date().timeIntervalSince(lastFollowCheck) >= 30 else { return }
        following = true; defer { following = false }
        lastFollowCheck = Date()
        // Codex may be installed after Meatcheck starts; pick up its folder without a Connect step.
        if !codexConnected, adoptCodexSessions(), session != nil {
            await conversationReader.reset(); await refreshConversation(force: true)
        }
        guard data.followLatestProject else { return }
        if codexProjects.isEmpty { await refreshCodexProjects() }
        let roots = recentRoots
        let known = codexProjects.map(\.path), home = agentHome
        let found = await Task.detached(priority: .utility) { RecentProjectFinder.latest(roots: roots, home: home, knownProjects: known) }.value
        guard let found, data.followLatestProject, !choosingProject, found.path != session?.projectPath else { return }
        if !codexProjects.contains(where: { $0.path == found.path }) { await refreshCodexProjects() }
        let label = codexProjects.first { $0.path == found.path }?.label ?? URL(fileURLWithPath: found.path).lastPathComponent
        await activate(path: found.path, label: label)
    }
    private var recentRoots: RecentProjectFinder.Roots {
        RecentProjectFinder.Roots(codexSessions: codexConnected ? data.codexDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) } : nil,
                                  claudeProjects: claudeProjectsDirectory, geminiTmp: geminiDirectory)
    }
    /// Makes `path` the tracked project and starts tracking it right away.
    private func activate(path: String, label: String) async {
        let sourceChanged = adoptCodexSessions()
        // Selecting the same root resumes its existing session without erasing evidence.
        if session?.projectPath == path {
            updateSession { $0.projectLabel = label }
            if !conversationEnabled { setConversationEnabled(true) }
            else if sourceChanged { lastConversationRefresh = .distantPast; await conversationReader.reset() }
            resume(); return
        }
        endSession()
        if let index = data.sessions.firstIndex(where: { $0.projectPath == path }) {
            // Returning to a project picks its session back up, so its history and a recent refill stay attached.
            var existing = data.sessions.remove(at: index)
            existing.endedAt = nil; existing.projectLabel = label
            data.sessions.insert(existing, at: 0); data.activeSessionID = existing.id
        } else {
            var newSession = WorkSession(projectPath: path); newSession.projectLabel = label
            data.sessions.insert(newSession, at: 0); data.activeSessionID = newSession.id
        }
        data.enabledConversationProjects.insert(path)
        clearQuiz(); generation += 1; conversation = nil; conversationError = nil; lastConversationRefresh = .distantPast
        paused = false; pausedForSleep = false; snapshot = nil; transcriptCodeContext = nil; gitError = nil; lastGitRefresh = .distantPast; lastTick = Date()
        usageStatus = codexConnected ? "Waiting for new usage" : "Not connected"
        persist(); onSummaryChanged?()
        await monitor.reset(projectPath: path); await conversationReader.reset()
        await refresh(forceGit: false); await refreshConversation(force: true)
    }
    /// Points at the saved sessions folder if it still exists, else `<Codex home>/sessions`.
    /// Returns true when the source changed. Never opens a Finder panel.
    @discardableResult
    private func adoptCodexSessions() -> Bool {
        switch CodexHome.sessions(saved: data.codexDirectory, codexHome: codexHome) {
        case .missing(let expected):
            codexSetupIssue = "No Codex chats found in \((expected as NSString).abbreviatingWithTildeInPath) yet."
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
    /// Looks for agent folders again (for example after an install or a read error) and recolors the project.
    func reconnectAgents() {
        guard canWrite else { return }
        let changed = adoptCodexSessions()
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
    func pause() {
        guard session != nil else { return }
        paused = true; pausedForSleep = false; generation += 1; usageStatus = data.codexDirectory == nil ? "Not connected" : "Paused · resume to capture"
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
        clearQuiz(); data.activeSessionID = nil; conversation = nil; conversationError = nil; Task { await conversationReader.reset() }; generation += 1; paused = true; snapshot = nil; transcriptCodeContext = nil; gitError = nil
        usageStatus = data.codexDirectory == nil ? "Not connected" : "Start a session to capture"
        persist()
    }
    func tick() async {
        let priorMood = mood
        let now = Date(); clockNow = now
        if mood != priorMood { onSummaryChanged?() }
        let elapsed = min(10, max(0, now.timeIntervalSince(lastTick))); lastTick = now
        await followLatestProject()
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
        // Only inspect the project's Git working tree when explicitly requested (e.g. Get color back)
        // or while an active 15-minute quiz refill needs change detection. Normal pet coloring never touches project files.
        let needsGit = forceGit || hasActiveRecoveryCandidate
        if needsGit && (forceGit || Date().timeIntervalSince(lastGitRefresh) >= 10) {
            if usesTranscriptCode(for: session.projectPath) {
                let sources = conversationSources
                let nextContext = await Task.detached(priority: .utility) {
                    TranscriptCodeExtractor.extract(sources: sources, projectPath: session.projectPath).codeContext
                }.value
                guard expectedGeneration == generation else { return }
                snapshot = nil; transcriptCodeContext = nextContext; gitError = nil; lastGitRefresh = Date(); onSummaryChanged?()
            } else {
                do {
                    let root = URL(fileURLWithPath: session.projectPath)
                    let next = try await Task.detached(priority: .utility) { try GitRepository.snapshot(at: root) }.value
                    guard expectedGeneration == generation else { return }
                    snapshot = next; transcriptCodeContext = nil; gitError = nil; lastGitRefresh = Date(); onSummaryChanged?()
                } catch {
                    guard expectedGeneration == generation else { return }
                    gitError = error.localizedDescription; snapshot = nil; onSummaryChanged?()
                }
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
