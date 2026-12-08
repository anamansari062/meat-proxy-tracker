import Foundation
import XCTest
@testable import MeatcheckCore

final class CodexProjectsTests: XCTestCase {
    private func parse(_ value: [String: Any]) throws -> [CodexProject] { try CodexProjectCatalog.parse(JSONSerialization.data(withJSONObject: value)) }
    func testModernProjectsUseNamesOrderAndMultipleRootsWithoutLegacyDuplicates() throws {
        let projects = try parse([
            "local-projects": ["a": ["id": "a", "name": "Backend", "rootPaths": ["/fixture/api", "/fixture/worker"]],
                               "b": ["id": "b", "name": "Website", "rootPaths": ["/fixture/web", "/fixture/api"]]],
            "project-order": ["b", "b", "a"], "electron-saved-workspace-roots": ["/removed"]])
        XCTAssertEqual(projects.map(\.name), ["Website", "Website", "Backend"])
        XCTAssertEqual(projects.map(\.path), ["/fixture/web", "/fixture/api", "/fixture/worker"])
        XCTAssertEqual(Set(projects.map(\.id)).count, 3)
        XCTAssertFalse(projects.contains { $0.path == "/removed" })
        // Several roots under one name are never shown as identical rows.
        XCTAssertEqual(projects.map(\.label), ["Website · web", "Website · api", "Backend"])
        XCTAssertEqual(projects.map(\.folderCount), [2, 2, 1])
    }
    func testSameFolderNamesUnderOneProjectStayDistinct() throws {
        let projects = try parse(["local-projects": ["p": ["id": "p", "name": "App", "rootPaths": ["/one/app", "/two/app"]],
                                                     "q": ["id": "q", "name": "Solo", "rootPaths": ["/solo"]]],
                                  "project-order": ["p", "q"]])
        XCTAssertEqual(projects.map(\.label), ["App · one/app", "App · two/app", "Solo"])
        XCTAssertEqual(Set(projects.map(\.label)).count, projects.count)
    }
    func testCodexHomeRespectsCodexHomeAndIgnoresRelativeValues() {
        let home = URL(fileURLWithPath: "/fixture/home")
        XCTAssertEqual(CodexHome.directory(home: home, environment: [:]).path, "/fixture/home/.codex")
        XCTAssertEqual(CodexHome.directory(home: home, environment: ["CODEX_HOME": "/fixture/custom"]).path, "/fixture/custom")
        XCTAssertEqual(CodexHome.directory(home: home, environment: ["CODEX_HOME": "relative"]).path, "/fixture/home/.codex")
        XCTAssertEqual(CodexProjectCatalog.stateFile(codexHome: URL(fileURLWithPath: "/fixture/custom")).path, "/fixture/custom/.codex-global-state.json")
    }
    func testSessionsUseStandardFolderAndPreserveSavedSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let codexHome = root.appendingPathComponent("codex"), saved = root.appendingPathComponent("saved-logs")
        let standard = codexHome.appendingPathComponent("sessions").path
        XCTAssertEqual(CodexHome.sessions(saved: nil, codexHome: codexHome), .missing(expected: standard))
        try FileManager.default.createDirectory(atPath: standard, withIntermediateDirectories: true)
        XCTAssertEqual(CodexHome.sessions(saved: nil, codexHome: codexHome), .found(standard))
        XCTAssertEqual(CodexHome.sessions(saved: saved.path, codexHome: codexHome), .found(standard), "A vanished saved folder falls back")
        try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: true)
        XCTAssertEqual(CodexHome.sessions(saved: saved.path, codexHome: codexHome), .found(saved.path), "An existing saved folder is kept")
        XCTAssertEqual(CodexHome.sessions(saved: "relative", codexHome: codexHome), .found(standard))
    }
    func testEmptyModernListDoesNotResurrectLegacyProjectsAndLegacyLabelsWork() throws {
        XCTAssertTrue(try parse(["local-projects": [:], "electron-saved-workspace-roots": ["/removed"]]).isEmpty)
        let legacy = try parse(["electron-saved-workspace-roots": ["/fixture/a", "/fixture/a/", "relative", "/"],
                                "electron-workspace-root-labels": ["/fixture/a": "My project"]])
        XCTAssertEqual(legacy.count, 1); XCTAssertEqual(legacy.first?.name, "My project")
        XCTAssertThrowsError(try parse(["unrelated-key": "not a project list"]))
        XCTAssertTrue(try parse(["local-projects": ["invalid": ["rootPaths": ["relative", "/", "https://example.com"]]]]).isEmpty)
    }
    func testProjectLabelMigratesWithoutChangingExistingHistory() throws {
        let session = WorkSession(projectPath: "/fixture/repo")
        let encoded = try JSONEncoder().encode(session)
        var object = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        object.removeValue(forKey: "projectLabel")
        var migrated = try JSONDecoder().decode(WorkSession.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(migrated.projectName, "repo"); XCTAssertEqual(migrated.id, session.id)
        migrated.projectLabel = "My Codex project"
        let saved = try JSONDecoder().decode(WorkSession.self, from: JSONEncoder().encode(migrated))
        XCTAssertEqual(saved.projectName, "My Codex project"); XCTAssertEqual(saved.projectPath, session.projectPath)
    }
    func testGitSnapshotOfProjectSubfolderCannotIncludeSiblingChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func git(_ arguments: [String]) throws {
            let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", root.path] + arguments; process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
            try process.run(); process.waitUntilExit(); XCTAssertEqual(process.terminationStatus, 0)
        }
        let selected = root.appendingPathComponent("selected"), sibling = root.appendingPathComponent("sibling")
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        try Data("old\n".utf8).write(to: selected.appendingPathComponent("logic.swift"))
        try Data("old\n".utf8).write(to: sibling.appendingPathComponent("private.swift"))
        try git(["init", "-q"]); try git(["add", "."])
        try git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "fixture"])
        try Data("selected change\n".utf8).write(to: selected.appendingPathComponent("logic.swift"))
        try Data("sibling secret\n".utf8).write(to: sibling.appendingPathComponent("private.swift"))
        try Data("new selected\n".utf8).write(to: selected.appendingPathComponent("new.swift"))
        let snapshot = try GitRepository.snapshot(at: selected)
        XCTAssertEqual(snapshot.changes.map(\.path), ["logic.swift", "new.swift"])
        XCTAssertFalse(snapshot.changes.contains { $0.patch.contains("sibling secret") })
        XCTAssertTrue(snapshot.changes.first?.patch.contains("selected change") == true)
    }
}
