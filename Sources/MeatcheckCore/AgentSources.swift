import Foundation
import CryptoKit

/// Coding agents whose local chat history can color the pet. Every adapter is read-only.
public enum AgentKind: String, Codable, CaseIterable, Hashable, Identifiable, Comparable, Sendable {
    case codex, claude, gemini
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .gemini: return "Gemini CLI"
        }
    }
    public static func < (lhs: AgentKind, rhs: AgentKind) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
    public static func names(_ agents: Set<AgentKind>) -> String {
        let titles = agents.sorted().map(\.title)
        switch titles.count {
        case 0: return "no agent"
        case 1: return titles[0]
        case 2: return titles.joined(separator: " or ")
        default: return titles.dropLast().joined(separator: ", ") + ", or " + titles.last!
        }
    }
}

/// One local chat-history folder for one agent.
public struct ConversationSource: Hashable, Sendable {
    public let agent: AgentKind
    public let directory: URL
    public init(agent: AgentKind, directory: URL) { self.agent = agent; self.directory = directory }
}

public struct ConversationSourceError: LocalizedError {
    public let agent: AgentKind
    public let underlying: Error
    public var errorDescription: String? { "Couldn't read \(agent.title) chats. \(underlying.localizedDescription)" }
}

/// Conventional local folders for Claude Code and Gemini CLI. Only checks paths; never reads credentials.
public enum AgentHome {
    public static func claudeConfig(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                    environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["CLAUDE_CONFIG_DIR"], custom.hasPrefix("/"), !custom.contains("\0") {
            return URL(fileURLWithPath: custom, isDirectory: true).standardizedFileURL
        }
        return home.appendingPathComponent(".claude", isDirectory: true)
    }
    /// Claude Code transcripts: `<config>/projects/<path slug>/<session>.jsonl`.
    public static func claudeProjects(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                      environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        claudeConfig(home: home, environment: environment).appendingPathComponent("projects", isDirectory: true)
    }
    /// Claude Code's global state, whose `projects` keys are the folders Claude has been opened in.
    public static func claudeState(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                   environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["CLAUDE_CONFIG_DIR"], custom.hasPrefix("/"), !custom.contains("\0") {
            return URL(fileURLWithPath: custom, isDirectory: true).appendingPathComponent(".claude.json")
        }
        return home.appendingPathComponent(".claude.json")
    }
    /// Gemini CLI chats: `~/.gemini/tmp/<project id>/chats/session-*.json`.
    public static func geminiTmp(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".gemini/tmp", isDirectory: true)
    }
    public static func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }
}

/// Locates the per-project chat files of Claude Code and Gemini CLI without opening other projects' folders.
public enum AgentSessionFiles {
    /// Claude Code names project folders by replacing every non-alphanumeric character of the path with `-`.
    public static func claudeSlug(_ path: String) -> String {
        String(path.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-" })
    }
    /// Folders whose slug starts with the project's slug (covers subfolders). Records are still scoped by `cwd`.
    public static func claude(root: URL, projectPath: String) throws -> [URL] {
        guard FileManager.default.isReadableFile(atPath: root.path) else { throw CocoaError(.fileReadNoPermission) }
        // Long paths are truncated by Claude Code, so only a bounded prefix is compared.
        let prefixes = Set([projectPath, ProjectScope.canonical(projectPath)].map { String(claudeSlug($0).prefix(180)) })
        let directories = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        var files: [URL] = []
        for directory in directories where prefixes.contains(where: { directory.lastPathComponent.hasPrefix($0) }) && AgentHome.isDirectory(directory) {
            // Top-level session files only; `<session>/subagents/` transcripts are not the user's own messages.
            let contents = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            files += contents.filter { $0.pathExtension == "jsonl" }
        }
        return files
    }
    /// Gemini CLI keys a project's temp folder by the SHA-256 of its root path; newer versions also
    /// record the root in `.project_root` or in `~/.gemini/projects.json`.
    public static func geminiProjectDirectories(root: URL, projectPath: String) throws -> [URL] {
        guard FileManager.default.isReadableFile(atPath: root.path) else { throw CocoaError(.fileReadNoPermission) }
        let canonical = ProjectScope.canonical(projectPath)
        let hashes = Set([projectPath, canonical].map(sha256))
        var result: [URL] = [], seen = Set<String>()
        func add(_ url: URL) { if AgentHome.isDirectory(url), seen.insert(url.path).inserted { result.append(url) } }
        for directory in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: []) {
            if hashes.contains(directory.lastPathComponent) { add(directory); continue }
            if let recorded = projectRoot(in: directory), ProjectScope.contains(recorded, project: canonical) { add(directory) }
        }
        for (path, id) in geminiRegistry(root.deletingLastPathComponent()) where ProjectScope.contains(path, project: canonical) {
            add(root.appendingPathComponent(id, isDirectory: true))
        }
        return result
    }
    public static func gemini(root: URL, projectPath: String) throws -> [URL] {
        try geminiProjectDirectories(root: root, projectPath: projectPath).flatMap { directory -> [URL] in
            let chats = directory.appendingPathComponent("chats", isDirectory: true)
            let contents = (try? FileManager.default.contentsOfDirectory(at: chats, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            return contents.filter { $0.lastPathComponent.hasPrefix("session-") && ["json", "jsonl"].contains($0.pathExtension) }
        }
    }
    static func projectRoot(in directory: URL) -> String? {
        let file = directory.appendingPathComponent(".project_root")
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4096), let text = String(data: data, encoding: .utf8) else { return nil }
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.hasPrefix("/") && !path.contains("\0") ? path : nil
    }
    /// `{"projects": {"/abs/path": "short-id"}}`, if present. Unknown shapes are ignored.
    static func geminiRegistry(_ geminiHome: URL) -> [(String, String)] {
        let file = geminiHome.appendingPathComponent("projects.json")
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4_000_001), data.count <= 4_000_000,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let projects = object["projects"] as? [String: Any] else { return [] }
        return projects.compactMap { path, id in
            guard path.hasPrefix("/"), let id = id as? String, !id.isEmpty, !id.contains("/"), !id.hasPrefix(".") else { return nil }
            return (path, id)
        }
    }
    static func sha256(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

public typealias CodexProject = AgentProject

/// Read-only project lists from Claude Code and Gemini CLI, merged with Codex's by folder.
public enum AgentProjectCatalog {
    /// Folders Claude Code has been opened in. Tool folders hidden in the home folder (`~/.codex/worktrees`,
    /// scratch spaces) and `Library` app-support folders are skipped.
    public static func claude(stateFile: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> [AgentProject] {
        guard FileManager.default.fileExists(atPath: stateFile.path) else { return [] }
        let handle = try FileHandle(forReadingFrom: stateFile); defer { try? handle.close() }
        let data = try handle.read(upToCount: 64_000_001) ?? Data()
        guard data.count <= 64_000_000 else { throw CodexProjectCatalog.CatalogError.tooLarge }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let paths = ((object["projects"] as? [String: Any]) ?? [:]).keys.sorted()
        return paths.prefix(2000).compactMap { project($0, agent: .claude, home: home) }
    }
    public static func gemini(tmp: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [AgentProject] {
        var paths: [String] = []
        if let directories = try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil, options: []) {
            paths += directories.compactMap(AgentSessionFiles.projectRoot(in:))
        }
        paths += AgentSessionFiles.geminiRegistry(tmp.deletingLastPathComponent()).map(\.0)
        return Array(Set(paths)).sorted().prefix(2000).compactMap { project($0, agent: .gemini, home: home) }
    }
    private static func project(_ raw: String, agent: AgentKind, home: URL) -> AgentProject? {
        guard raw.hasPrefix("/"), !raw.contains("\0"), raw.count < 4096 else { return nil }
        let path = ProjectScope.canonical(raw)
        guard isListable(path, home: home) else { return nil }
        var result = AgentProject(projectID: agent.rawValue + ":" + path, name: URL(fileURLWithPath: path).lastPathComponent, path: path)
        result.agents = [agent]
        return result
    }
    /// Agents' own folders, including Codex's worktree copies of real repositories. Never projects.
    static let agentFolders = [".codex", ".claude", ".gemini"]
    /// Not the home folder itself, `~/Library`, or an agent's own folder. Inside other hidden home folders
    /// (such as T3 Code's `~/.t3/scratch`), only Git repositories count, so throwaway scratch chats stay out. Expects a canonical path.
    static func isListable(_ path: String, home: URL) -> Bool {
        let homePath = ProjectScope.canonical(home.path)
        guard path != "/", path != homePath, !path.hasPrefix(homePath + "/Library/") else { return false }
        guard path.hasPrefix(homePath + "/.") else { return true }
        let relative = path.dropFirst(homePath.count + 1)
        if agentFolders.contains(where: { relative == $0 || relative.hasPrefix($0 + "/") }) { return false }
        return isInsideRepository(path, stoppingAt: homePath)
    }
    static func isInsideRepository(_ path: String, stoppingAt stop: String) -> Bool {
        var folder = URL(fileURLWithPath: path)
        while folder.path != "/" && folder.path != stop {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { return true }
            folder.deleteLastPathComponent()
        }
        return false
    }
    /// Projects you chatted in recently, newest first, for folders no agent saved in its project list.
    public static func recent(_ activity: [RecentActivity]) -> [AgentProject] {
        activity.map { item in
            var project = AgentProject(projectID: "recent:" + item.path, name: URL(fileURLWithPath: item.path).lastPathComponent, path: item.path)
            project.agents = item.agents
            return project
        }
    }
    /// One row per folder. Earlier lists win the name and order (Codex first); agents are combined.
    public static func merge(_ lists: [[AgentProject]]) -> [AgentProject] {
        var order: [String] = [], byPath: [String: AgentProject] = [:]
        for project in lists.joined() {
            if var existing = byPath[project.path] { existing.agents.formUnion(project.agents); byPath[project.path] = existing }
            else { byPath[project.path] = project; order.append(project.path) }
        }
        return CodexProjectCatalog.labeled(order.compactMap { byPath[$0] })
    }
}

enum ByteSearch {
    static func contains(_ data: Data, _ needle: String) -> Bool {
        let pattern = Array(needle.utf8)
        return data.withUnsafeBytes { haystack in
            pattern.withUnsafeBytes { memmem(haystack.baseAddress, haystack.count, $0.baseAddress, $0.count) != nil }
        }
    }
}
