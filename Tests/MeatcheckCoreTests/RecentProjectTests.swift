import Foundation
import XCTest
@testable import MeatcheckCore

final class RecentProjectTests: XCTestCase {
    let now = ISO8601DateFormatter().date(from: "2026-12-10T13:00:00Z")!
    var home: URL!
    var roots: RecentProjectFinder.Roots!

    override func setUpWithError() throws {
        home = URL(fileURLWithPath: ProjectScope.canonical(FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path))
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        roots = .init(codexSessions: home.appendingPathComponent(".codex/sessions"), claudeProjects: home.appendingPathComponent(".claude/projects"),
                      geminiTmp: home.appendingPathComponent(".gemini/tmp"))
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    func folder(_ relative: String) throws -> String {
        let url = home.appendingPathComponent(relative, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return ProjectScope.canonical(url.path)
    }
    func write(_ records: [[String: Any]], to url: URL, minutesAgo: Double) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = records.reduce(into: Data()) { $0.append(try! JSONSerialization.data(withJSONObject: $1)); $0.append(10) }
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-minutesAgo * 60)], ofItemAtPath: url.path)
    }
    func codex(_ cwd: String, name: String, minutesAgo: Double, source: Any = "cli") throws {
        try write([["type": "session_meta", "payload": ["cwd": cwd, "source": source]]],
                  to: roots.codexSessions!.appendingPathComponent("2026/12/10/\(name).jsonl"), minutesAgo: minutesAgo)
    }
    func claude(_ cwd: String, name: String, minutesAgo: Double, extra: [[String: Any]] = []) throws {
        try write([["type": "user", "cwd": cwd, "sessionId": name]] + extra,
                  to: roots.claudeProjects!.appendingPathComponent(AgentSessionFiles.claudeSlug(cwd)).appendingPathComponent("\(name).jsonl"), minutesAgo: minutesAgo)
    }
    func latest(known: [String] = []) -> RecentActivity? { RecentProjectFinder.latest(roots: roots, home: home, knownProjects: known, now: now) }

    func testNewestChatAcrossAgentsWins() throws {
        let alpha = try folder("code/alpha"), beta = try folder("code/beta")
        try codex(alpha, name: "a", minutesAgo: 30)
        try claude(beta, name: "b", minutesAgo: 5)
        XCTAssertEqual(latest(), RecentActivity(path: beta, agent: .claude, date: now.addingTimeInterval(-5 * 60)))
        try codex(alpha, name: "a2", minutesAgo: 1)
        XCTAssertEqual(latest()?.path, alpha)
        XCTAssertEqual(latest()?.agent, .codex)
    }

    func testScratchFoldersAndSubagentsAreSkipped() throws {
        let alpha = try folder("code/alpha"), scratch = try folder(".t3/scratch/task"), library = try folder("Library/Application Support/x")
        try codex(alpha, name: "real", minutesAgo: 20)
        try claude(scratch, name: "scratch", minutesAgo: 2)
        try claude(library, name: "library", minutesAgo: 3)
        try codex(try folder("code/other"), name: "sub", minutesAgo: 1, source: ["subagent": ["thread": "x"]])
        XCTAssertEqual(latest()?.path, alpha)
    }

    func testGitRepositoriesInHiddenFoldersCountButAgentFoldersDont() throws {
        let fly = try folder(".t3/scratch/2026-12-09-task/fly"), worktree = try folder(".codex/worktrees/abc/app")
        for repo in [fly, worktree] { try FileManager.default.createDirectory(at: URL(fileURLWithPath: repo).appendingPathComponent(".git"), withIntermediateDirectories: true) }
        try claude(worktree, name: "worktree", minutesAgo: 1)
        try codex(fly, name: "fly", minutesAgo: 2)
        XCTAssertEqual(latest()?.path, fly, "A Git repo in T3 Code's scratch area is a project; a Codex worktree copy is not")
    }

    func testActivityListsEachProjectOnceNewestFirstWithAllAgents() throws {
        let alpha = try folder("code/alpha"), beta = try folder("code/beta")
        try codex(alpha, name: "a1", minutesAgo: 1)
        try claude(beta, name: "b", minutesAgo: 2)
        try claude(alpha, name: "a2", minutesAgo: 3)
        try codex(alpha, name: "a3", minutesAgo: 4)
        let activity = RecentProjectFinder.activity(roots: roots, home: home, now: now)
        XCTAssertEqual(activity.map(\.path), [alpha, beta])
        XCTAssertEqual(activity.first?.agents, [.codex, .claude])
        XCTAssertEqual(activity.first?.agent, .codex)
        XCTAssertEqual(RecentProjectFinder.activity(roots: roots, home: home, now: now, limit: 1).map(\.path), [alpha])
        let projects = AgentProjectCatalog.recent(activity)
        XCTAssertEqual(projects.map(\.name), ["alpha", "beta"])
        XCTAssertEqual(projects.last?.agents, [.claude])
    }

    func testClaudeUsesNewestMainThreadCwd() throws {
        let alpha = try folder("code/alpha"), beta = try folder("code/beta")
        // The session moved from alpha to beta; a trailing subagent record must not count.
        try claude(alpha, name: "moved", minutesAgo: 1, extra: [["type": "user", "cwd": beta], ["type": "user", "cwd": alpha, "isSidechain": true]])
        XCTAssertEqual(latest()?.path, beta)
    }

    func testSubfolderMapsToSavedProjectThenGitRoot() throws {
        let repo = try folder("code/repo"), nested = try folder("code/repo/packages/web/src")
        try codex(nested, name: "n", minutesAgo: 1)
        XCTAssertEqual(latest(known: [repo])?.path, repo, "Saved project containing the folder wins")
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: repo).appendingPathComponent(".git"), withIntermediateDirectories: true)
        XCTAssertEqual(latest()?.path, repo, "Otherwise the enclosing Git repository")
        try FileManager.default.removeItem(at: URL(fileURLWithPath: repo).appendingPathComponent(".git"))
        XCTAssertEqual(latest()?.path, nested, "Otherwise the folder itself")
    }

    func testGeminiNeedsRecordedRoot() throws {
        let gamma = try folder("code/gamma")
        let session = roots.geminiTmp!.appendingPathComponent("abc123/chats/session-1.json")
        try write([["sessionId": "s"]], to: session, minutesAgo: 1)
        XCTAssertNil(latest(), "A hashed folder can't be mapped back without a recorded root")
        try Data((gamma + "\n").utf8).write(to: roots.geminiTmp!.appendingPathComponent("abc123/.project_root"))
        XCTAssertEqual(latest(), RecentActivity(path: gamma, agent: .gemini, date: now.addingTimeInterval(-60)))
    }

    func testOldOrMissingHistoryFindsNothing() throws {
        XCTAssertNil(latest())
        try codex(try folder("code/alpha"), name: "old", minutesAgo: 8 * 24 * 60)
        XCTAssertNil(latest(), "Chats older than a week are ignored")
        try codex(try folder("code/gone"), name: "gone", minutesAgo: 1)
        try FileManager.default.removeItem(at: home.appendingPathComponent("code/gone"))
        XCTAssertNil(latest(), "Deleted folders are not projects")
    }

    func testProtectedUserFoldersAreResolvedFromMetadataWithoutProbingDisk() throws {
        // Paths under ~/Documents, ~/Desktop, ~/Downloads must never be probed on disk during passive discovery or listing,
        // so macOS never prompts for Documents/Desktop/Downloads access on launch.
        let docsRoot = home.appendingPathComponent("Documents/my-app").path
        let docsSub = home.appendingPathComponent("Documents/my-app/Sources").path
        let desktopPath = home.appendingPathComponent("Desktop/scratch").path
        XCTAssertTrue(ProtectedFolders.isProtected(docsRoot, home: home))
        XCTAssertTrue(ProtectedFolders.isProtected(desktopPath, home: home))
        XCTAssertFalse(ProtectedFolders.isProtected(home.appendingPathComponent("code/alpha").path, home: home))

        // Neither directory exists on disk, yet passive discovery resolves them cleanly from chat metadata + known roots without statting Documents.
        try codex(docsSub, name: "docs", minutesAgo: 1)
        XCTAssertEqual(latest(known: [docsRoot])?.path, docsRoot)
        XCTAssertEqual(latest()?.path, docsSub)

        let project = AgentProject(projectID: "p", name: "my-app", path: docsRoot)
        XCTAssertTrue(project.isAvailable(home: home), "Protected paths must not be statted just to render the project list")
    }
}
