import Foundation

/// The project folder of the newest local agent chat.
public struct RecentActivity: Equatable, Sendable {
    public let path: String
    /// The agent of the newest chat in this project.
    public let agent: AgentKind
    public let date: Date
    /// Every agent with a recent chat in this project.
    public var agents: Set<AgentKind>
    public init(path: String, agent: AgentKind, date: Date, agents: Set<AgentKind>? = nil) {
        self.path = path; self.agent = agent; self.date = date; self.agents = agents ?? [agent]
    }
}

/// Finds which project you last chatted in, across every agent, so the pet can follow you without setup.
/// Reads file dates plus a bounded slice of the few newest transcripts; never modifies agent files.
public enum RecentProjectFinder {
    public struct Roots: Sendable {
        public var codexSessions: URL?
        public var claudeProjects: URL?
        public var geminiTmp: URL?
        public init(codexSessions: URL? = nil, claudeProjects: URL? = nil, geminiTmp: URL? = nil) {
            self.codexSessions = codexSessions; self.claudeProjects = claudeProjects; self.geminiTmp = geminiTmp
        }
    }

    /// - Parameter knownProjects: saved project roots; a chat in a subfolder maps to the deepest one containing it.
    public static func latest(roots: Roots, home: URL, knownProjects: [String] = [], now: Date = Date(), maxAge: TimeInterval = 7 * 86400) -> RecentActivity? {
        activity(roots: roots, home: home, knownProjects: knownProjects, now: now, maxAge: maxAge, limit: 1).first.map {
            RecentActivity(path: $0.path, agent: $0.agent, date: $0.date)
        }
    }

    /// Projects with recent chats, newest first, one entry per project. Looks at up to `scan` of the newest transcripts.
    public static func activity(roots: Roots, home: URL, knownProjects: [String] = [], now: Date = Date(), maxAge: TimeInterval = 7 * 86400,
                                limit: Int = 50, scan: Int = 200) -> [RecentActivity] {
        let cutoff = now.addingTimeInterval(-maxAge)
        var candidates: [(file: URL, agent: AgentKind, date: Date)] = []
        if let root = roots.codexSessions { candidates += files(in: root, recursive: true, cutoff: cutoff, now: now) { $0.pathExtension == "jsonl" }.map { ($0.0, .codex, $0.1) } }
        if let root = roots.claudeProjects {
            // One folder per project path, so its newest transcript stands for it.
            for folder in subfolders(root) {
                if let newest = files(in: folder, recursive: false, cutoff: cutoff, now: now, where: { $0.pathExtension == "jsonl" }).max(by: { $0.1 < $1.1 }) {
                    candidates.append((newest.0, .claude, newest.1))
                }
            }
        }
        if let root = roots.geminiTmp {
            for folder in subfolders(root) {
                candidates += files(in: folder.appendingPathComponent("chats", isDirectory: true), recursive: false, cutoff: cutoff, now: now) {
                    $0.lastPathComponent.hasPrefix("session-") && ["json", "jsonl"].contains($0.pathExtension)
                }.map { ($0.0, .gemini, $0.1) }
            }
        }
        let known = knownProjects.map { ProjectScope.canonical($0, home: home) }
        var result: [RecentActivity] = [], index: [String: Int] = [:], resolved: [String: String?] = [:]
        // Newest first; chats in tool scratch folders are skipped.
        for candidate in candidates.sorted(by: { $0.date > $1.date }).prefix(scan) {
            let cwd: String?
            switch candidate.agent {
            case .codex: cwd = codexCwd(candidate.file)
            case .claude: cwd = claudeCwd(candidate.file)
            case .gemini: cwd = geminiRoot(candidate.file, tmp: roots.geminiTmp)
            }
            guard let cwd else { continue }
            let project: String?
            if let cached = resolved[cwd] { project = cached } else { project = projectRoot(for: cwd, known: known, home: home); resolved[cwd] = project }
            guard let project else { continue }
            if let position = index[project] { result[position].agents.insert(candidate.agent); continue }
            guard result.count < limit else { continue }
            index[project] = result.count
            result.append(RecentActivity(path: project, agent: candidate.agent, date: candidate.date))
        }
        return result
    }

    /// Deepest saved project containing the folder, else the enclosing Git repository, else the folder itself.
    /// Home, hidden tool folders in the home folder, and `~/Library` are never projects.
    /// Never probes macOS TCC-protected folders (`~/Documents`, `~/Desktop`, `~/Downloads`) on disk.
    static func projectRoot(for cwd: String, known: [String], home: URL) -> String? {
        guard cwd.hasPrefix("/"), !cwd.contains("\0"), cwd.count < 4096 else { return nil }
        let path = ProjectScope.canonical(cwd, home: home)
        guard AgentProjectCatalog.isListable(path, home: home) else { return nil }
        if ProtectedFolders.isProtected(path, home: home) {
            if let match = known.filter({ ProjectScope.contains(path, project: $0) }).max(by: { $0.count < $1.count }),
               AgentProjectCatalog.isListable(match, home: home) { return match }
            return path
        }
        guard AgentHome.isDirectory(URL(fileURLWithPath: path)) else { return nil }
        if let match = known.filter({ ProjectScope.contains(path, project: $0) }).max(by: { $0.count < $1.count }),
           AgentProjectCatalog.isListable(match, home: home) { return match }
        let homePath = ProjectScope.canonical(home.path, home: home)
        var folder = URL(fileURLWithPath: path)
        while folder.path != "/" && folder.path != homePath {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { return folder.path }
            folder.deleteLastPathComponent()
        }
        return path
    }

    private static func subfolders(_ root: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
            .filter(AgentHome.isDirectory)
    }

    private static func files(in folder: URL, recursive: Bool, cutoff: Date, now: Date, where keep: (URL) -> Bool) -> [(URL, Date)] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        let urls: [URL]
        if recursive {
            guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
            urls = enumerator.compactMap { $0 as? URL }
        } else {
            urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        }
        return urls.compactMap { url in
            guard keep(url), let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true, values.isSymbolicLink != true,
                  let date = values.contentModificationDate, date >= cutoff, date <= now.addingTimeInterval(300) else { return nil }
            return (url, date)
        }
    }

    private static func read(_ file: URL, fromEnd: Bool, limit: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        if fromEnd, let size = try? handle.seekToEnd(), size > UInt64(limit) { try? handle.seek(toOffset: size - UInt64(limit)) }
        else { try? handle.seek(toOffset: 0) }
        return try? handle.read(upToCount: limit)
    }

    /// Codex starts each session file with `session_meta`, which records the working folder. Subagent sessions are skipped.
    static func codexCwd(_ file: URL) -> String? {
        // The first line is usually small but can carry long instructions, so read more only when needed.
        var data = Data(), end: Data.Index?
        for limit in [16 << 10, 256 << 10] {
            guard let chunk = read(file, fromEnd: false, limit: limit) else { return nil }
            data = chunk; end = data.firstIndex(of: 10) ?? (data.count < limit ? data.endIndex : nil)
            if end != nil { break }
        }
        guard let end, let record = try? JSONSerialization.jsonObject(with: data[data.startIndex..<end]) as? [String: Any],
              record["type"] as? String == "session_meta", let payload = record["payload"] as? [String: Any] else { return nil }
        let source = payload["source"]
        if (source as? [String: Any])?["subagent"] != nil || (source as? String)?.lowercased().contains("subagent") == true { return nil }
        return payload["cwd"] as? String
    }

    /// Claude Code records `cwd` on every message; the newest non-subagent record wins.
    static func claudeCwd(_ file: URL) -> String? {
        guard let data = read(file, fromEnd: true, limit: 512 << 10) else { return nil }
        for line in data.split(separator: 10).reversed() where ByteSearch.contains(Data(line), #""cwd""#) {
            guard let record = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  record["isSidechain"] as? Bool != true, let cwd = record["cwd"] as? String else { continue }
            return cwd
        }
        return nil
    }

    /// Gemini CLI folders are named by a hash of the project path, so only a recorded root can be mapped back.
    static func geminiRoot(_ file: URL, tmp: URL?) -> String? {
        let folder = file.deletingLastPathComponent().deletingLastPathComponent()
        if let root = AgentSessionFiles.projectRoot(in: folder) { return root }
        guard let tmp else { return nil }
        return AgentSessionFiles.geminiRegistry(tmp.deletingLastPathComponent()).first { $0.1 == folder.lastPathComponent }?.0
    }
}
