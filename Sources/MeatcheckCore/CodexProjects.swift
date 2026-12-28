import Foundation

/// A local project folder and the agents that have chatted in it.
public struct AgentProject: Identifiable, Equatable {
    public let projectID: String
    public let name: String
    public let path: String
    /// Unique, user-facing name. Equals `name` unless several local folders share it,
    /// in which case the folder is appended so the tracked root is never ambiguous.
    public internal(set) var label: String
    /// Number of distinct local folders saved under this Codex project.
    public internal(set) var folderCount = 1
    /// Agents whose saved project list includes this folder.
    public internal(set) var agents: Set<AgentKind> = [.codex]
    init(projectID: String, name: String, path: String) {
        self.projectID = projectID; self.name = name; self.path = path; label = name
    }
    public var id: String { projectID + ":" + path }
    public var folderName: String { URL(fileURLWithPath: path).lastPathComponent }
    public var available: Bool { isAvailable() }
    public func isAvailable(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        // Never stat ~/Documents, ~/Desktop, or ~/Downloads just to render the project list.
        if ProtectedFolders.isProtected(path, home: home) { return true }
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }
}

/// Locates Codex's conventional local home and its chat sessions folder. Only checks that
/// directories exist; it never reads transcripts, credentials, or writes to Codex.
public enum CodexHome {
    public static func directory(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                 environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["CODEX_HOME"], custom.hasPrefix("/"), !custom.contains("\0") {
            return URL(fileURLWithPath: custom, isDirectory: true).standardizedFileURL
        }
        return home.appendingPathComponent(".codex", isDirectory: true)
    }
    public enum Sessions: Equatable {
        case found(String)
        case missing(expected: String)
        public var path: String? { if case .found(let path) = self { return path }; return nil }
    }
    /// A previously saved folder that still exists is preserved; otherwise the standard
    /// `<codex home>/sessions` folder is used when present.
    public static func sessions(saved: String?, codexHome: URL) -> Sessions {
        func isDirectory(_ path: String) -> Bool {
            var directory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
        }
        if let saved, saved.hasPrefix("/"), isDirectory(saved) { return .found(saved) }
        let standard = codexHome.appendingPathComponent("sessions", isDirectory: true).path
        return isDirectory(standard) ? .found(standard) : .missing(expected: standard)
    }
}

/// Read-only adapter for Codex's saved local project metadata. Never reads token
/// files, session transcripts, or writes back to Codex. The format is not a public API.
public enum CodexProjectCatalog {
    private struct LocalProject: Decodable {
        let id: String?
        let name: String?
        let rootPaths: [String]?
        let updatedAt: Double?
    }
    private struct State: Decodable {
        let projects: [String: LocalProject]?
        let order: [String]?
        let legacyRoots: [String]?
        let legacyNames: [String: String]?
        enum CodingKeys: String, CodingKey {
            case projects = "local-projects", order = "project-order"
            case legacyRoots = "electron-saved-workspace-roots"
            case legacyNames = "electron-workspace-root-labels"
        }
    }
    public static func stateFile(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                 environment: [String: String] = ProcessInfo.processInfo.environment,
                                 historyDirectory: String? = nil) -> URL {
        if let custom = environment["CODEX_HOME"], custom.hasPrefix("/") {
            return URL(fileURLWithPath: custom).appendingPathComponent(".codex-global-state.json")
        }
        if let historyDirectory {
            let sessions = URL(fileURLWithPath: historyDirectory)
            let candidate = sessions.deletingLastPathComponent().appendingPathComponent(".codex-global-state.json")
            if sessions.lastPathComponent == "sessions", FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return home.appendingPathComponent(".codex/.codex-global-state.json")
    }
    /// Project list for an explicitly supplied Codex home (tests and fixtures).
    public static func stateFile(codexHome: URL) -> URL { codexHome.appendingPathComponent(".codex-global-state.json") }
    public static func load(from file: URL) throws -> [CodexProject] {
        let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
        let data = try handle.read(upToCount: 10_000_001) ?? Data()
        guard data.count <= 10_000_000 else { throw CatalogError.tooLarge }
        return try parse(data)
    }
    public static func parse(_ data: Data) throws -> [CodexProject] {
        let state = try JSONDecoder().decode(State.self, from: data)
        var result: [CodexProject] = [], seen = Set<String>()
        func append(_ id: String, _ name: String?, _ rawPath: String) {
            guard rawPath.hasPrefix("/"), !rawPath.contains("\0"), rawPath.count < 4096 else { return }
            let path = ProjectScope.canonical(rawPath)
            guard path != "/", seen.insert(path).inserted else { return }
            let title = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            result.append(CodexProject(projectID: id, name: title.isEmpty ? URL(fileURLWithPath: path).lastPathComponent : String(title.prefix(200)), path: path))
        }
        if let projects = state.projects {
            let order = state.order ?? []
            let rank = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
            let keys = projects.keys.sorted {
                let left = rank[$0] ?? Int.max, right = rank[$1] ?? Int.max
                if left != right { return left < right }
                let l = projects[$0]?.updatedAt ?? 0, r = projects[$1]?.updatedAt ?? 0
                return l == r ? $0 < $1 : l > r
            }
            // An explicitly empty modern list must not resurrect removed legacy projects.
            for key in keys.prefix(2000) {
                guard let project = projects[key] else { continue }
                for path in (project.rootPaths ?? []).prefix(50) { append(project.id ?? key, project.name, path) }
            }
        } else if let roots = state.legacyRoots {
            for root in roots.prefix(2000) { append(root, state.legacyNames?[root], root) }
        } else { throw CatalogError.unsupported }
        return labeled(result)
    }
    /// Gives every row a distinct label: shared names get the folder name, then the parent folder.
    static func labeled(_ projects: [CodexProject]) -> [CodexProject] {
        let folders = Dictionary(grouping: projects, by: \.projectID).mapValues(\.count)
        let names = Dictionary(grouping: projects, by: \.name).mapValues(\.count)
        var result = projects.map { project -> CodexProject in
            var copy = project; copy.folderCount = folders[project.projectID] ?? 1
            if (names[project.name] ?? 1) > 1 { copy.label = "\(project.name) · \(project.folderName)" }
            return copy
        }
        let labels = Dictionary(grouping: result, by: \.label).mapValues(\.count)
        for index in result.indices where (labels[result[index].label] ?? 1) > 1 {
            let url = URL(fileURLWithPath: result[index].path)
            result[index].label = "\(result[index].name) · \(url.deletingLastPathComponent().lastPathComponent)/\(url.lastPathComponent)"
        }
        return result
    }
    public enum CatalogError: LocalizedError {
        case unsupported, tooLarge
        public var errorDescription: String? {
            switch self {
            case .unsupported: return "Codex's project list format has changed. Refresh after updating Meatcheck."
            case .tooLarge: return "Codex's saved project list is too large to read safely."
            }
        }
    }
}
