import Foundation

public struct Usage: Codable, Equatable {
    public var input: Int = 0
    public var cachedInput: Int = 0
    public var output: Int = 0
    public var reasoningOutput: Int = 0
    public var total: Int = 0
    public var turns: Int = 0
    public init(input: Int = 0, cachedInput: Int = 0, output: Int = 0,
                reasoningOutput: Int = 0, total: Int = 0, turns: Int = 0) {
        self.input = input; self.cachedInput = cachedInput; self.output = output
        self.reasoningOutput = reasoningOutput; self.total = total; self.turns = turns
    }
    public mutating func add(_ other: Usage) {
        input += other.input; cachedInput += other.cachedInput; output += other.output
        reasoningOutput += other.reasoningOutput; total += other.total; turns += other.turns
    }
    public func increase(since old: Usage) -> Usage {
        // A decreasing cumulative counter becomes a new baseline, never negative usage.
        guard total >= old.total else { return Usage() }
        return Usage(input: max(0, input - old.input), cachedInput: max(0, cachedInput - old.cachedInput),
                     output: max(0, output - old.output), reasoningOutput: max(0, reasoningOutput - old.reasoningOutput),
                     total: max(0, total - old.total))
    }
}

public struct FileChange: Identifiable, Equatable {
    public var id: String { path }
    public let path: String
    public let patch: String
    public let fingerprint: String
    public let isUntracked: Bool
    public let truncated: Bool
    public init(path: String, patch: String, fingerprint: String, isUntracked: Bool = false, truncated: Bool = false) {
        self.path = path; self.patch = patch; self.fingerprint = fingerprint
        self.isUntracked = isUntracked; self.truncated = truncated
    }
}

public struct Review: Codable, Identifiable, Equatable {
    public let id: UUID
    public let path: String
    public let fingerprint: String
    public let reviewedAt: Date
    public init(path: String, fingerprint: String, reviewedAt: Date = Date()) {
        id = UUID(); self.path = path; self.fingerprint = fingerprint; self.reviewedAt = reviewedAt
    }
}

public struct UnderstandingCheck: Codable, Identifiable, Equatable {
    public let id: UUID
    public let createdAt: Date
    public let prompt: String
    public var answer: String
    public var answeredAt: Date?
    public var skippedAt: Date?
    public var isAnswered: Bool { answeredAt != nil && !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    public init(prompt: String, createdAt: Date = Date()) {
        id = UUID(); self.createdAt = createdAt; self.prompt = prompt; answer = ""
    }
}

public struct WorkSession: Codable, Identifiable {
    public let id: UUID
    public let startedAt: Date
    public var endedAt: Date?
    public let projectPath: String
    public var projectLabel: String?
    public var projectName: String { projectLabel ?? URL(fileURLWithPath: projectPath).lastPathComponent }
    public var usage = Usage()
    public var reviews: [Review] = []
    public var checks: [UnderstandingCheck] = []
    public var reminderElapsed: TimeInterval = 0
    public init(projectPath: String, startedAt: Date = Date()) {
        id = UUID(); self.projectPath = projectPath; self.startedAt = startedAt
    }
    public func isReviewed(_ change: FileChange) -> Bool {
        reviews.contains { $0.path == change.path && $0.fingerprint == change.fingerprint }
    }
    public var answeredCheckCount: Int { checks.filter(\.isAnswered).count }
    public var pendingCheck: UnderstandingCheck? { checks.last { !$0.isAnswered && $0.skippedAt == nil } }
    public mutating func markReviewed(_ change: FileChange, at now: Date = Date()) {
        guard !isReviewed(change) else { return }
        reviews.append(Review(path: change.path, fingerprint: change.fingerprint, reviewedAt: now))
    }
    public mutating func requestCheck(at now: Date = Date(), file: String? = nil) {
        guard pendingCheck == nil else { return }
        let prompts = [
            "What behavior did this change fix, and what would still break if it were wrong?",
            "Predict one edge case before running it. What result do you expect, and why?",
            "What assumption does this code rely on? How would you test that assumption?",
            "If the requirements changed slightly, which part would you modify first, and why?"
        ]
        let context = file.map { "For \($0):\n\n" } ?? ""
        checks.append(UnderstandingCheck(prompt: context + prompts[checks.count % prompts.count], createdAt: now))
        reminderElapsed = 0
    }
    public mutating func advanceReminder(by seconds: TimeInterval, interval: TimeInterval, at now: Date = Date(), hasChanges: Bool) {
        guard interval > 0, hasChanges, pendingCheck == nil else { return }
        reminderElapsed += max(0, seconds)
        if reminderElapsed >= interval { requestCheck(at: now) }
    }
}

public enum BuddyMood: String {
    case ready, observing, driving, cruise, passenger, paused
    public var title: String {
        switch self {
        case .ready: return "Ready when you are"
        case .observing: return "Getting context"
        case .driving: return "You're driving"
        case .cruise: return "More participation"
        case .passenger: return "Passenger mode"
        case .paused: return "Taking a breather"
        }
    }
    public static func evaluate(session: WorkSession?, paused: Bool, conversation: ConversationReport? = nil) -> BuddyMood {
        guard session != nil else { return .ready }
        if paused { return .paused }
        return conversation?.mood ?? .observing
    }
}

public struct AppData: Codable {
    public var schemaVersion = 1
    public var sessions: [WorkSession] = []
    public var activeSessionID: UUID?
    public var codexDirectory: String?
    public var reminderMinutes = 20
    public var alwaysOnTop = true
    /// The person agreed to send bounded chat and code excerpts to make a test.
    public var quizSharingAccepted = false
    public var quizRecords: [QuizRecord] = []
    public var enabledConversationProjects: Set<String> = []
    public var excludedConversationMessages: Set<String> = []
    /// The pet tracks whichever project you last chatted in. Choosing a project by hand turns this off.
    public var followLatestProject = true
    /// Project kinds the person chose by hand, by project path. Projects not listed use the detected kind.
    public var projectKinds: [String: ProjectKind] = [:]
    public init() {}
    private enum CodingKeys: String, CodingKey {
        case schemaVersion, sessions, activeSessionID, codexDirectory, reminderMinutes, alwaysOnTop
        case enabledConversationProjects, excludedConversationMessages, quizRecords, quizSharingAccepted, followLatestProject, projectKinds
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Consent given for the old ChatGPT flow named a different recipient, so it isn't carried over.
        quizSharingAccepted = try values.decodeIfPresent(Bool.self, forKey: .quizSharingAccepted) ?? false
        quizRecords = try values.decodeIfPresent([QuizRecord].self, forKey: .quizRecords) ?? []
        schemaVersion = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        sessions = try values.decodeIfPresent([WorkSession].self, forKey: .sessions) ?? []
        activeSessionID = try values.decodeIfPresent(UUID.self, forKey: .activeSessionID)
        codexDirectory = try values.decodeIfPresent(String.self, forKey: .codexDirectory)
        reminderMinutes = try values.decodeIfPresent(Int.self, forKey: .reminderMinutes) ?? 20
        alwaysOnTop = try values.decodeIfPresent(Bool.self, forKey: .alwaysOnTop) ?? true
        enabledConversationProjects = try values.decodeIfPresent(Set<String>.self, forKey: .enabledConversationProjects) ?? []
        excludedConversationMessages = try values.decodeIfPresent(Set<String>.self, forKey: .excludedConversationMessages) ?? []
        // Older files (which stored an agent selection instead) start following the latest project.
        followLatestProject = try values.decodeIfPresent(Bool.self, forKey: .followLatestProject) ?? true
        // Unknown kinds from a newer version are dropped rather than failing the whole file.
        let kinds = try values.decodeIfPresent([String: String].self, forKey: .projectKinds) ?? [:]
        projectKinds = kinds.compactMapValues(ProjectKind.init(rawValue:))
    }
}

public struct HistoryStore {
    public let file: URL
    public init(file: URL) { self.file = file }
    public func load() throws -> AppData {
        guard FileManager.default.fileExists(atPath: file.path) else { return AppData() }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let result = try decoder.decode(AppData.self, from: Data(contentsOf: file))
        guard result.schemaVersion == 1 else { throw CocoaError(.coderReadCorrupt) }
        return result
    }
    public func save(_ value: AppData) throws {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(value).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
