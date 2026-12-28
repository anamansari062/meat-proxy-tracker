import Foundation
import CryptoKit

public enum ConversationSignal: String, CaseIterable, Hashable {
    case hypothesis, investigation, constraint, decision, challenge, verification
    public var title: String {
        switch self {
        case .hypothesis: return "Hypothesis"
        case .investigation: return "Asking how or why"
        case .constraint: return "Setting constraints"
        case .decision: return "Reasoned decision"
        case .challenge: return "Challenging a suggestion"
        case .verification: return "Checking behavior"
        }
    }
    public var explanation: String {
        switch self {
        case .hypothesis: return "You stated a possible cause or an expected result."
        case .investigation: return "You asked for an explanation, a mechanism, or a comparison."
        case .constraint: return "You supplied a requirement or boundary."
        case .decision: return "You connected a choice to a reason or tradeoff."
        case .challenge: return "You questioned or corrected the suggested approach."
        case .verification: return "You discussed a test, edge case, or observed result."
        }
    }
}

public struct ConversationMessage: Identifiable, Equatable {
    public let id: String
    public let date: Date
    public let thread: String
    public let text: String
    public let signals: [ConversationSignal]
    public let contextualApproval: Bool
    public let substantive: Bool
    public let delegated: Bool
    public let agent: AgentKind
    public init(id: String, date: Date, thread: String, text: String, followsAssistant: Bool = false, agent: AgentKind = .codex) {
        self.id = id; self.date = date; self.thread = thread; self.text = text; self.agent = agent
        signals = ConversationRules.signals(in: text)
        contextualApproval = followsAssistant && ConversationRules.isBriefApproval(text)
        substantive = ConversationRules.isSubstantive(text, signals: signals)
        delegated = !substantive && ConversationRules.isDelegation(text)
    }
}

/// These English phrase rules find visible participation, never correctness or actual thought.
public enum ConversationRules {
    public static func clean(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.hasPrefix("# AGENTS.md"), !trimmed.hasPrefix("<permissions instructions>"),
              !trimmed.hasPrefix("<skills_instructions>"), !trimmed.hasPrefix("<subagent") else { return "" }
        var result = text
        // Codex wraps replies to in-app questions with the app's own question text.
        // Only the submitted answer belongs to the user.
        let replyPattern = #"(?s)<send_user_message_question_reply>\s*(.*?)\s*</send_user_message_question_reply>"#
        if let regex = try? NSRegularExpression(pattern: replyPattern) {
            let matches = regex.matches(in: result, range: NSRange(result.startIndex..., in: result))
            for match in matches.reversed() {
                guard let contentRange = Range(match.range(at: 1), in: result), let wholeRange = Range(match.range, in: result) else { continue }
                let payload = Data(result[contentRange].utf8)
                let replies = (try? JSONSerialization.jsonObject(with: payload)) as? [[String: Any]]
                result.replaceSubrange(wholeRange, with: replies?.compactMap { $0["answer"] as? String }.joined(separator: "\n") ?? "")
            }
        }
        // Codex and Claude Code wrap injected context, command output, and pastes in tags; none of it is the user's own prose.
        for tag in ["environment_context", "in-app-browser-context", "external_codex_apps_open_page", "user_instructions", "turn_aborted",
                    "system-reminder", "task-notification", "pasted_content", "command-name", "command-message", "command-args",
                    "local-command-stdout", "local-command-stderr", "local-command-caveat", "bash-input", "bash-stdout", "bash-stderr",
                    "user-prompt-submit-hook"] {
            result = result.replacingOccurrences(of: "(?s)<" + tag + "\\b[^>]*>.*?</" + tag + ">", with: "", options: .regularExpression)
        }
        var fenced = false
        result = result.components(separatedBy: .newlines).compactMap { line -> String? in
            let value = line.trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("```") || value.hasPrefix("~~~") { fenced.toggle(); return nil }
            if fenced || value.hasPrefix(">") || value == "## My request:" || value.hasPrefix("[Request interrupted by user") { return nil }
            return line
        }.joined(separator: "\n")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public static func signals(in text: String) -> [ConversationSignal] {
        let value = clean(text).lowercased().replacingOccurrences(of: "’", with: "'")
        guard value.count >= 18 else { return [] }
        func matches(_ pattern: String) -> Bool { value.range(of: pattern, options: .regularExpression) != nil }
        var result: [ConversationSignal] = []
        if matches(#"\b(i (think|suspect|expect|believe)|my hypothesis|the (cause|problem) (is|might be)|this (could|might) (be|happen)|i predict)\b"#) { result.append(.hypothesis) }
        if matches(#"\b(why (does|do|is|are|would|can't|can|should)|how (does|do|is|are|would|can|will)|help me understand|explain (why|how)|what (happens|would happen)|what('s| is) the (difference|tradeoff))\b"#) { result.append(.investigation) }
        if matches(#"\b(we (need|want|must|should)|i (want|don't want|need)|must (not|only)|keep .{1,45}(local|optional|private)|without (sending|uploading|access|collecting)|don't (use|add|send|collect))\b"#) { result.append(.constraint) }
        if matches(#"\b(because|so that|trade.?off|rather than|the reason|to avoid)\b"#) && matches(#"\b(i|we|let's|choose|use|prefer|keep|avoid|should)\b"#) { result.append(.decision) }
        if matches(#"\b(that (won't|doesn't|isn't)|this (won't|doesn't|isn't)|why (not|can't)|i disagree|i don't think|too (heavy|complex|slow|broad)|but what (if|about)|actually[,: ])\b"#) { result.append(.challenge) }
        if matches(#"\b(test (this|that|the|whether)|tests? (fail|pass)|verify (that|this|the|whether)|i (tested|checked|ran|predict|expect)|expected .{1,50}(but|got)|what if)\b"#) { result.append(.verification) }
        return result
    }
    public static func isSubstantive(_ text: String, signals: [ConversationSignal]) -> Bool {
        let value = clean(text).lowercased().replacingOccurrences(of: "’", with: "'")
        let strong: Set<ConversationSignal> = [.hypothesis, .decision, .verification]
        guard !Set(signals).isDisjoint(with: strong) else { return false }
        return value.range(of: #"\b(i (suspect|predict|expect|tested|checked|ran)|my hypothesis|the cause (is|might be)|because|so that|to avoid|tests? (pass|fail)|verify (that|whether)|test whether|expected .{1,60}but)\b"#, options: .regularExpression) != nil
    }
    public static func isDelegation(_ text: String) -> Bool {
        let value = clean(text).lowercased().replacingOccurrences(of: "’", with: "'")
        return value.range(of: #"^(please |just |okay[,]? |ok[,]? )*(can (you|we) |could you |let's |lets |i want you to )?(implement|build|create|make|fix|add|ship|deploy|write|refactor|do|set up|set it up|change|update|resume)\b"#, options: .regularExpression) != nil
    }
    public static func isBriefApproval(_ text: String) -> Bool {
        let value = clean(text).lowercased().replacingOccurrences(of: #"[.!?,\s]+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return ["yes", "yep", "yeah", "ok", "okay", "sure", "lgtm", "go ahead", "do it", "continue", "looks good", "ship it", "yes please", "sounds good", "proceed"].contains(value)
    }
}

public struct ConversationReport {
    public let messages: [ConversationMessage]
    public let complete: Bool
    public let scannedAt: Date
    public let excludedCount: Int
    public let warning: String?
    public init(messages: [ConversationMessage], complete: Bool = true, scannedAt: Date = Date(), excludedCount: Int = 0, warning: String? = nil) {
        self.messages = messages; self.complete = complete; self.scannedAt = scannedAt
        self.excludedCount = excludedCount; self.warning = warning
    }
    public var engagedCount: Int { messages.filter { !$0.signals.isEmpty }.count }
    public var categories: Set<ConversationSignal> { Set(messages.flatMap(\.signals)) }
    public var recent: [ConversationMessage] { Array(messages.suffix(6)) }
    public var substantiveCount: Int { Set(recent.filter(\.substantive).map { $0.text.lowercased().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines) }).count }
    public var handoffCount: Int { recent.filter { $0.contextualApproval || $0.delegated }.count }
    public var approvalStreak: Int { messages.reversed().prefix { $0.contextualApproval }.count }
    public var mood: BuddyMood {
        guard complete, messages.count >= 2 else { return .observing }
        if approvalStreak >= 2 || (handoffCount >= 3 && substantiveCount <= 1) { return .passenger }
        let strongCategories = Set(recent.filter(\.substantive).flatMap(\.signals))
        let strong: Set<ConversationSignal> = [.hypothesis, .decision, .verification]
        if substantiveCount >= 3 && substantiveCount * 2 >= recent.count &&
            strongCategories.intersection(strong).count >= 2 && strongCategories.count >= 3 &&
            recent.contains(where: { $0.substantive && $0.signals.contains(.verification) }) &&
            recent.suffix(2).contains(where: \.substantive) { return .driving }
        return engagedCount > 0 || handoffCount > 0 ? .cruise : .observing
    }
    /// A reserve, not a validated understanding percentage. Unobserved slots have a neutral prior.
    public var juiceLevel: Double? {
        guard complete, messages.count >= 2 else { return nil }
        let samples = recent.filter { $0.substantive || !$0.signals.isEmpty || $0.contextualApproval || $0.delegated }
        guard !samples.isEmpty else { return nil }
        var seen = Set<String>()
        let sum = samples.reduce(0.0) { value, message in
            let key = message.text.lowercased().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            if message.substantive && seen.insert(key).inserted { return value + 1 }
            if message.contextualApproval || message.delegated { return value }
            return value + 0.45
        }
        let reserve = (sum + Double(6 - samples.count) * 0.5) / 6
        // The existing strict participation gate still earns green; weak phrases cannot fill the bottle.
        return mood == .driving ? max(0.85, reserve) : min(0.70, reserve)
    }
    public var reason: String {
        guard complete else { return "History is incomplete; color stays neutral." }
        guard messages.count >= 2 else { return "At least two eligible messages are needed." }
        if approvalStreak >= 2 { return "Two or more consecutive brief approvals after assistant replies." }
        if handoffCount >= 3 && substantiveCount <= 1 { return "At least three handoffs in the last six messages, with at most one substantive contribution." }
        if mood == .driving { return "Repeated substantive contributions, varied reasoning, and verification in the latest six messages." }
        return "A full green reserve requires three distinct substantive messages in the latest six, at least half the window, varied reasoning plus verification, and a substantive contribution in the latest two." }

}

/// macOS TCC-protected user folders (`~/Documents`, `~/Desktop`, `~/Downloads`).
/// Passive tracking, project listing, and path normalization must never stat or open these folders
/// so Meatcheck never triggers a suspicious folder-access prompt unless the user explicitly runs Get color back.
public enum ProtectedFolders {
    private static let names = ["Documents", "Desktop", "Downloads"]

    public static func isProtected(_ path: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let normalized = URL(fileURLWithPath: path).standardized.path
        let homePath = URL(fileURLWithPath: home.path).standardized.path
        return names.contains { name in
            let folder = homePath + "/" + name
            return normalized == folder || normalized.hasPrefix(folder + "/")
        }
    }
}

public enum ProjectScope {
    public static func canonical(_ path: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let standardized = URL(fileURLWithPath: path).standardized.path
        // Avoid resolving symlinks inside macOS TCC-protected folders so passive chat parsing never triggers TCC prompts.
        if ProtectedFolders.isProtected(standardized, home: home) { return standardized }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardized.path
    }
    public static func contains(_ cwd: String, project: String) -> Bool {
        let path = canonical(cwd), root = canonical(project)
        return path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }
}


/// Incremental local-file adapter for Codex, Claude Code, and Gemini CLI histories.
/// Only scoped user prose is retained, in memory, for seven days. Agent files are never modified.
public actor ConversationHistoryReader {
    private struct Cursor {
        var agent: AgentKind = .codex
        var offset: UInt64 = 0
        var partial = Data()
        var discardLine = false
        var metadata = false
        var excluded = false
        var inProject = false
        var thread = ""
        var turn = ""
        var assistantSpoke = false
        var messages: [ConversationMessage] = []
        var seen: Set<String> = []
        var problematic = false
        var modified = Date.distantPast
    }
    private var cursors: [String: Cursor] = [:]
    private var project = ""
    public init() {}
    public func reset() { cursors = [:]; project = "" }

    /// Codex-only convenience.
    public func poll(directory: URL, projectPath: String, excluding: Set<String> = [], at now: Date = Date()) throws -> ConversationReport {
        try poll(sources: [ConversationSource(agent: .codex, directory: directory)], projectPath: projectPath, excluding: excluding, at: now)
    }

    /// Reads every selected source and merges their user messages in time order.
    public func poll(sources: [ConversationSource], projectPath: String, excluding: Set<String> = [], at now: Date = Date()) throws -> ConversationReport {
        let canonical = ProjectScope.canonical(projectPath)
        if canonical != project { cursors = [:]; project = canonical }
        let cutoff = now.addingTimeInterval(-7 * 86400)
        var visited = Set<String>(), complete = true
        for source in Set(sources).sorted(by: { $0.agent == $1.agent ? $0.directory.path < $1.directory.path : $0.agent < $1.agent }) {
            do {
                switch source.agent {
                case .codex:
                    let files = try Self.codexFiles(source.directory)
                    if try !scanLines(files, agent: .codex, budget: 64 << 20, fileBudget: 16 << 20, cutoff: cutoff, now: now, visited: &visited) { complete = false }
                case .claude:
                    // Claude transcripts also hold tool output and API records, so they are larger; non-message lines are skipped unparsed.
                    let files = try AgentSessionFiles.claude(root: source.directory, projectPath: projectPath)
                    if try !scanLines(files, agent: .claude, budget: 256 << 20, fileBudget: 128 << 20, cutoff: cutoff, now: now, visited: &visited) { complete = false }
                case .gemini:
                    let files = try AgentSessionFiles.gemini(root: source.directory, projectPath: projectPath)
                    if try !scanGemini(files, cutoff: cutoff, now: now, visited: &visited) { complete = false }
                }
            } catch { throw ConversationSourceError(agent: source.agent, underlying: error) }
        }
        cursors = cursors.filter { visited.contains($0.key) }
        var unique: [String: ConversationMessage] = [:]
        for cursor in cursors.values where !cursor.excluded {
            for message in cursor.messages where message.date >= cutoff { unique[message.id] = message }
        }
        let all = unique.values.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
        let excludedCount = all.filter { excluding.contains($0.id) }.count
        let recent = Array(all.filter { !excluding.contains($0.id) }.suffix(12))
        return ConversationReport(messages: recent, complete: complete, scannedAt: now, excludedCount: excludedCount,
                                  warning: complete ? nil : "History is still loading, incomplete, or contains an unsupported record. Color stays neutral until a complete scan is available.")
    }

    private static func codexFiles(_ directory: URL) throws -> [URL] {
        guard FileManager.default.isReadableFile(atPath: directory.path) else { throw CocoaError(.fileReadNoPermission) }
        var enumerationError: Error?
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey],
                                                         options: [.skipsHiddenFiles], errorHandler: { _, error in enumerationError = error; return false }) else { throw CocoaError(.fileReadUnknown) }
        let result = files.compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }
        if let enumerationError { throw enumerationError }
        return result
    }

    /// Appended JSONL transcripts (Codex, Claude Code), read incrementally from each file's last offset.
    private func scanLines(_ files: [URL], agent: AgentKind, budget total: Int, fileBudget perFile: Int, cutoff: Date, now: Date, visited: inout Set<String>) throws -> Bool {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
        var budget = total, complete = true
        for file in files {
            let values = try file.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  (values.contentModificationDate ?? .distantPast) >= cutoff else { continue }
            visited.insert(file.path)
            var cursor = cursors[file.path] ?? Cursor(agent: agent)
            let size = UInt64(values.fileSize ?? 0)
            let modified = values.contentModificationDate ?? .distantPast
            // Shrunk or rewritten files must not retain obsolete evidence.
            if size < cursor.offset || (size == cursor.offset && modified != cursor.modified) { cursor = Cursor(agent: agent) }
            // Claude Code has no session header; every record carries its own cwd.
            if agent == .claude { cursor.metadata = true }
            defer { cursors[file.path] = cursor }
            if cursor.excluded { continue }
            let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
            try handle.seek(toOffset: cursor.offset)
            var fileBudget = perFile
            reading: while cursor.offset < size, fileBudget > 0, budget > 0 {
                guard let chunk = try handle.read(upToCount: min(1 << 20, min(fileBudget, budget))), !chunk.isEmpty else { break }
                cursor.offset += UInt64(chunk.count); budget -= chunk.count; fileBudget -= chunk.count
                cursor.partial.append(chunk)
                var start = cursor.partial.startIndex
                while let newline = cursor.partial[start...].firstIndex(of: 10) {
                    let line = Data(cursor.partial[start..<newline]); start = cursor.partial.index(after: newline)
                    if cursor.discardLine { cursor.discardLine = false; continue }
                    if agent == .claude { consumeClaude(line, cursor: &cursor, cutoff: cutoff, now: now) }
                    else { consume(line, cursor: &cursor, cutoff: cutoff, now: now) }
                    if cursor.excluded { cursor.partial.removeAll(); break reading }
                }
                cursor.partial.removeSubrange(cursor.partial.startIndex..<start)
                if cursor.partial.count > 8 * 1024 * 1024 {
                    // An oversized Claude record is a tool result or pasted blob, never scoreable prose (capped at 12,000 characters).
                    cursor.partial.removeAll(); cursor.discardLine = true
                    if agent != .claude { cursor.problematic = true }
                }
            }
            cursor.modified = modified
            cursor.messages.removeAll { $0.date < cutoff }
            if !cursor.excluded && (cursor.offset < size || !cursor.partial.isEmpty || cursor.discardLine || cursor.problematic || !cursor.metadata) { complete = false }
        }
        return complete
    }

    /// Gemini CLI rewrites each session file; a changed file is parsed again in full.
    private func scanGemini(_ files: [URL], cutoff: Date, now: Date, visited: inout Set<String>) throws -> Bool {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
        var complete = true
        for file in files {
            let values = try file.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  (values.contentModificationDate ?? .distantPast) >= cutoff else { continue }
            visited.insert(file.path)
            let size = UInt64(values.fileSize ?? 0), modified = values.contentModificationDate ?? .distantPast
            if var cached = cursors[file.path], cached.offset == size, cached.modified == modified {
                cached.messages.removeAll { $0.date < cutoff }; cursors[file.path] = cached
                if cached.problematic { complete = false }
                continue
            }
            var cursor = Cursor(agent: .gemini); cursor.metadata = true; cursor.inProject = true
            cursor.offset = size; cursor.modified = modified
            defer { cursors[file.path] = cursor; if cursor.problematic { complete = false } }
            guard size <= 64 << 20 else { cursor.problematic = true; continue }
            let data = try Data(contentsOf: file)
            var records: [[String: Any]] = []
            if file.pathExtension == "jsonl" {
                for line in data.split(separator: 10) where !line.isEmpty {
                    if let record = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] { records.append(record) }
                    else { cursor.problematic = true }
                }
            } else if let session = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                records = [session] + ((session["messages"] as? [[String: Any]]) ?? [])
            } else { cursor.problematic = true }
            for record in records {
                if record["kind"] as? String == "subagent" { cursor.excluded = true; cursor.messages = []; break }
                if cursor.thread.isEmpty, let id = record["sessionId"] as? String { cursor.thread = id }
                switch record["type"] as? String {
                case "gemini":
                    if !Self.geminiText(record["content"]).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { cursor.assistantSpoke = true }
                case "user":
                    append(Self.geminiText(record["content"]), date: Self.date(record["timestamp"] as? String), turn: record["id"] as? String ?? "",
                           agent: .gemini, cursor: &cursor, cutoff: cutoff, now: now)
                default: continue
                }
            }
            cursor.messages.removeAll { $0.date < cutoff }
        }
        return complete
    }
    private static func geminiText(_ content: Any?) -> String {
        if let text = content as? String { return text }
        if let part = content as? [String: Any] { return part["text"] as? String ?? "" }
        if let parts = content as? [Any] { return parts.map(geminiText).filter { !$0.isEmpty }.joined(separator: "\n") }
        return ""
    }

    private func consume(_ line: Data, cursor: inout Cursor, cutoff: Date, now: Date) {
        guard !line.isEmpty else { return }
        guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let kind = record["type"] as? String, let payload = record["payload"] as? [String: Any] else { cursor.problematic = true; return }
        if kind == "session_meta" {
            cursor.metadata = true
            let source = payload["source"]
            let subagent = (source as? [String: Any])?["subagent"] != nil || (source as? String)?.lowercased().contains("subagent") == true
            guard let cwd = payload["cwd"] as? String, ProjectScope.contains(cwd, project: project), !subagent else { cursor.excluded = true; return }
            cursor.inProject = true; cursor.thread = payload["id"] as? String ?? payload["session_id"] as? String ?? "local chat"
            return
        }
        guard cursor.metadata, !cursor.excluded else { return }
        if kind == "turn_context" {
            if let cwd = payload["cwd"] as? String {
                let next = ProjectScope.contains(cwd, project: project)
                if next != cursor.inProject { cursor.assistantSpoke = false }
                cursor.inProject = next
            }
            if let turn = payload["turn_id"] as? String { cursor.turn = turn }
            return
        }
        if kind == "event_msg", payload["type"] as? String == "task_started" {
            cursor.turn = payload["turn_id"] as? String ?? ""; return
        }
        guard cursor.inProject else { return }
        var text: String?, isAssistant = false
        if kind == "response_item", payload["type"] as? String == "message" {
            let role = payload["role"] as? String
            guard role == "user" || role == "assistant" else { return }
            // Only public assistant replies establish context. Reasoning/tool records never enter the report.
            if role == "assistant" { isAssistant = true }
            if role == "user", let content = payload["content"] as? [[String: Any]] {
                text = content.filter { ["input_text", "text"].contains($0["type"] as? String ?? "") }.compactMap { $0["text"] as? String }.joined(separator: "\n")
            }
        } else if kind == "event_msg" {
            if payload["type"] as? String == "user_message" { text = payload["message"] as? String }
            if payload["type"] as? String == "agent_message" { isAssistant = true }
        }
        if isAssistant { cursor.assistantSpoke = true; return }
        guard let raw = text else { return }
        append(raw, date: Self.date(record["timestamp"] as? String), turn: cursor.turn, agent: .codex, cursor: &cursor, cutoff: cutoff, now: now)
    }

    /// Claude Code: only prompts a person typed count. Tool results, hook/system injections,
    /// task notifications, peer or synthetic turns, and subagent (sidechain) records are skipped.
    private func consumeClaude(_ line: Data, cursor: inout Cursor, cutoff: Date, now: Date) {
        let isUser = ByteSearch.contains(line, #""type":"user""#)
        guard isUser || (ByteSearch.contains(line, #""type":"assistant""#) && ByteSearch.contains(line, #""type":"text""#)) else { return }
        if isUser && ByteSearch.contains(line, #""type":"tool_result""#) { return }
        guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { cursor.problematic = true; return }
        guard let kind = record["type"] as? String, kind == "user" || kind == "assistant", record["isSidechain"] as? Bool != true else { return }
        if let cwd = record["cwd"] as? String {
            let next = ProjectScope.contains(cwd, project: project)
            if next != cursor.inProject { cursor.assistantSpoke = false }
            cursor.inProject = next
        }
        if let session = record["sessionId"] as? String { cursor.thread = session }
        guard cursor.inProject, let message = record["message"] as? [String: Any] else { return }
        if kind == "assistant" {
            let blocks = message["content"] as? [[String: Any]] ?? []
            if blocks.contains(where: { $0["type"] as? String == "text" && !(($0["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                cursor.assistantSpoke = true
            }
            return
        }
        guard record["isMeta"] as? Bool != true else { return }
        // Desktop/CLI typing is "human"; host apps embedding Claude Code (e.g. T3 Code) record typed prompts as "sdk".
        // Scripted SDK runs (entrypoint "sdk-cli", "sdk-ts", "sdk-py") are not a person at the keyboard.
        if let origin = record["turnOrigin"] as? String {
            let entrypoint = record["entrypoint"] as? String ?? ""
            guard origin == "human" || (origin == "sdk" && !entrypoint.isEmpty && !entrypoint.hasPrefix("sdk")) else { return }
        }
        else if record["promptSource"] as? String == "system" { return }
        var text: String?
        if let value = message["content"] as? String { text = value }
        else if let blocks = message["content"] as? [[String: Any]] {
            guard !blocks.contains(where: { $0["type"] as? String == "tool_result" }) else { return }
            text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        guard let raw = text else { return }
        append(raw, date: Self.date(record["timestamp"] as? String), turn: record["promptId"] as? String ?? record["uuid"] as? String ?? "",
               agent: .claude, cursor: &cursor, cutoff: cutoff, now: now)
    }

    private func append(_ raw: String, date: Date?, turn: String, agent: AgentKind, cursor: inout Cursor, cutoff: Date, now: Date) {
        guard let date, date >= cutoff, date <= now.addingTimeInterval(300) else { return }
        let clean = ConversationRules.clean(raw)
        guard !clean.isEmpty else { return }
        // Oversized prose is left unclassified instead of rewarding a truncated quotation or code dump.
        guard clean.count <= 12000 else { cursor.assistantSpoke = false; return }
        let normalized = clean.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        // Codex IDs keep their original form so saved exclusions and quiz records stay valid.
        let identity = (agent == .codex ? "" : agent.rawValue + "\n") + (turn.isEmpty ? date.ISO8601Format() : turn) + "\n" + normalized
        let id = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        guard cursor.seen.insert(id).inserted else { return }
        // Older logs can emit both user_message and response_item without turn IDs.
        if let last = cursor.messages.last, last.text == clean, abs(date.timeIntervalSince(last.date)) < 10, !cursor.assistantSpoke { return }
        cursor.messages.append(ConversationMessage(id: id, date: date, thread: cursor.thread.isEmpty ? "local chat" : cursor.thread, text: clean,
                                                   followsAssistant: cursor.assistantSpoke, agent: agent))
        cursor.assistantSpoke = false
        if cursor.messages.count > 32 { cursor.messages.removeFirst(cursor.messages.count - 32) }
        // IDs are bounded along with excerpts; duplicate records stay adjacent in supported log formats.
        if cursor.seen.count > 128 { cursor.seen = Set(cursor.messages.map(\.id)) }
    }
    private static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]; return formatter.date(from: value)
    }
}
