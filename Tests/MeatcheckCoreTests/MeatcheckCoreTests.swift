import Foundation
import XCTest
@testable import MeatcheckCore

final class MeatcheckCoreTests: XCTestCase {
    private let start = ISO8601DateFormatter().date(from: "2026-10-22T12:00:00Z")!
    private func line(_ type: String, payload: [String: Any], timestamp: String = "2026-10-22T12:01:00Z") -> Data {
        try! JSONSerialization.data(withJSONObject: ["type": type, "timestamp": timestamp, "payload": payload], options: .sortedKeys)
    }
    private func meta(_ cwd: String = "/project", created: String = "2026-10-22T11:00:00Z") -> Data {
        line("session_meta", payload: ["cwd": cwd, "timestamp": created])
    }
    private func usage(_ total: Int, input: Int = 0, output: Int = 0, cached: Int = 0, timestamp: String = "2026-10-22T12:01:00Z") -> Data {
        line("event_msg", payload: ["type": "token_count", "info": ["total_token_usage": ["total_tokens": total, "input_tokens": input, "output_tokens": output, "cached_input_tokens": cached]]], timestamp: timestamp)
    }
    private func temporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("meatcheck-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func append(_ data: Data, to file: URL, newline: Bool = true) throws {
        if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: file); defer { try? handle.close() }
        try handle.seekToEnd(); try handle.write(contentsOf: data)
        if newline { try handle.write(contentsOf: Data([10])) }
    }

    func testExistingSessionCountsOnlyNewUsageAndNeverDoubleCountsCache() {
        var parser = CodexEventAccumulator(projectPath: "/project", captureStartedAt: start)
        XCTAssertEqual(parser.consume(meta()), Usage())
        XCTAssertEqual(parser.consume(usage(100, input: 80, output: 20, cached: 40, timestamp: "2026-10-22T11:59:00Z")), Usage())
        XCTAssertEqual(parser.consume(usage(150, input: 120, output: 30, cached: 60)), Usage(input: 40, cachedInput: 20, output: 10, total: 50))
        XCTAssertEqual(parser.consume(usage(150, input: 120, output: 30, cached: 60)), Usage())
    }
    func testFirstCounterInOldSessionBecomesBaselineAndCounterResetIsSafe() {
        var parser = CodexEventAccumulator(projectPath: "/project", captureStartedAt: start)
        _ = parser.consume(meta())
        XCTAssertEqual(parser.consume(usage(1000)), Usage())
        XCTAssertEqual(parser.consume(usage(20)), Usage())
        XCTAssertEqual(parser.consume(usage(30)).total, 10)
    }
    func testNewSessionCountsInitialUsageButOtherProjectsAndSiblingPathsDoNot() {
        var parser = CodexEventAccumulator(projectPath: "/project", captureStartedAt: start)
        _ = parser.consume(meta("/project/src", created: "2026-10-22T12:00:01Z"))
        XCTAssertEqual(parser.consume(usage(50)).total, 50)
        var other = CodexEventAccumulator(projectPath: "/project", captureStartedAt: start)
        _ = other.consume(meta("/project-other", created: "2026-10-22T12:00:01Z"))
        XCTAssertEqual(other.consume(usage(50)), Usage())
    }
    func testTurnsAreDeduplicatedAndIgnorePreCaptureEvents() {
        var parser = CodexEventAccumulator(projectPath: "/project", captureStartedAt: start)
        _ = parser.consume(meta())
        let event = line("event_msg", payload: ["type": "task_started", "turn_id": "turn-1"])
        XCTAssertEqual(parser.consume(event).turns, 1)
        XCTAssertEqual(parser.consume(event).turns, 0)
        XCTAssertEqual(parser.consume(line("event_msg", payload: ["type": "task_started", "turn_id": "old"], timestamp: "2026-10-22T11:59:00Z")).turns, 0)
        XCTAssertEqual(parser.consume(Data("incomplete json".utf8)), Usage())
    }
    func testIncrementalMonitorKeepsPartialLinesAndDoesNotRecountOnPoll() async throws {
        let directory = try temporaryDirectory(); let file = directory.appendingPathComponent("session.jsonl")
        try append(meta(), to: file)
        try append(usage(100, timestamp: "2026-10-22T11:59:00Z"), to: file)
        let monitor = CodexUsageMonitor(); await monitor.reset(projectPath: "/project", at: start)
        let baseline = try await monitor.poll(directory: directory); XCTAssertEqual(baseline.total, 0)
        let newRecord = usage(125)
        let split = newRecord.count / 2
        try append(Data(newRecord.prefix(split)), to: file, newline: false)
        let partial = try await monitor.poll(directory: directory); XCTAssertEqual(partial.total, 0)
        try append(Data(newRecord.dropFirst(split)), to: file)
        let complete = try await monitor.poll(directory: directory); XCTAssertEqual(complete.total, 25)
        let again = try await monitor.poll(directory: directory); XCTAssertEqual(again.total, 0)
        await monitor.reset(projectPath: "/project", at: start.addingTimeInterval(600))
        let resumed = try await monitor.poll(directory: directory); XCTAssertEqual(resumed.total, 0)
        try append(usage(140, timestamp: "2026-10-22T12:11:00Z"), to: file)
        let afterResume = try await monitor.poll(directory: directory); XCTAssertEqual(afterResume.total, 15)
    }
    func testReviewIsInvalidatedByAChangedFingerprint() {
        var session = WorkSession(projectPath: "/project")
        let old = FileChange(path: "a.swift", patch: "old", fingerprint: "one")
        let new = FileChange(path: "a.swift", patch: "new", fingerprint: "two")
        session.markReviewed(old); session.markReviewed(old)
        XCTAssertEqual(session.reviews.count, 1)
        XCTAssertTrue(session.isReviewed(old)); XCTAssertFalse(session.isReviewed(new))
    }
    func testReminderWaitsForChangesDoesNotDuplicateAndSkipAllowsNext() {
        var session = WorkSession(projectPath: "/project")
        session.advanceReminder(by: 1000, interval: 60, hasChanges: false)
        XCTAssertNil(session.pendingCheck)
        session.advanceReminder(by: 59, interval: 60, hasChanges: true)
        XCTAssertNil(session.pendingCheck)
        session.advanceReminder(by: 1, interval: 60, hasChanges: true)
        XCTAssertNotNil(session.pendingCheck)
        session.advanceReminder(by: 1000, interval: 60, hasChanges: true)
        XCTAssertEqual(session.checks.count, 1)
        session.checks[0].skippedAt = Date(); session.reminderElapsed = 0
        session.advanceReminder(by: 60, interval: 60, hasChanges: true)
        XCTAssertEqual(session.checks.count, 2)
        session.advanceReminder(by: 1000, interval: 0, hasChanges: true)
        XCTAssertEqual(session.checks.count, 2)
    }
    func testMoodIsIndependentOfTokensReviewsAndReflections() {
        var session = WorkSession(projectPath: "/project")
        session.usage = Usage(total: 99_000_000, turns: 900)
        session.markReviewed(FileChange(path: "a", patch: "", fingerprint: "one"))
        session.requestCheck(); session.checks[0].answer = "My explanation"; session.checks[0].answeredAt = Date()
        XCTAssertEqual(BuddyMood.evaluate(session: session, paused: false), .observing)
        XCTAssertEqual(BuddyMood.evaluate(session: session, paused: true), .paused)
        XCTAssertEqual(BuddyMood.evaluate(session: nil, paused: false), .ready)
    }
    func testHistoryRoundTripAndCorruptDataIsPreserved() throws {
        let directory = try temporaryDirectory(); let file = directory.appendingPathComponent("history.json")
        let history = HistoryStore(file: file)
        XCTAssertTrue(try history.load().sessions.isEmpty)
        var data = AppData(); var session = WorkSession(projectPath: "/project")
        session.usage = Usage(input: 100, output: 10, total: 110)
        session.requestCheck(); session.checks[0].answer = "My explanation"; session.checks[0].answeredAt = Date()
        data.sessions = [session]; data.activeSessionID = session.id
        try history.save(data)
        let restored = try history.load()
        XCTAssertEqual(restored.sessions[0].usage.total, 110)
        XCTAssertEqual(restored.sessions[0].checks[0].answer, "My explanation")
        let corrupt = Data("broken history".utf8); try corrupt.write(to: file)
        XCTAssertThrowsError(try history.load())
        XCTAssertEqual(try Data(contentsOf: file), corrupt)
    }
    @discardableResult private func git(_ root: URL, _ args: [String]) throws -> Int32 {
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", root.path] + args
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit(); return process.terminationStatus
    }
    func testGitIncludesStagedUnstagedAndUntrackedChangesAndInvalidatesReviews() throws {
        let root = try temporaryDirectory(); XCTAssertEqual(try git(root, ["init", "-q"]), 0)
        let file = root.appendingPathComponent("file with spaces.swift")
        try Data("let value = 1\n".utf8).write(to: file)
        try git(root, ["add", "."])
        try git(root, ["-c", "user.name=Meatcheck Tests", "-c", "user.email=tests@localhost", "-c", "commit.gpgsign=false", "commit", "-qm", "baseline"])
        try Data("let value = 2\n".utf8).write(to: file)
        try git(root, ["add", "."])
        try Data("let value = 3\n".utf8).write(to: file)
        try Data("new file".utf8).write(to: root.appendingPathComponent("new.txt"))
        let first = try GitRepository.snapshot(at: root)
        XCTAssertEqual(first.totalCount, 2)
        let change = try XCTUnwrap(first.changes.first { $0.path == "file with spaces.swift" })
        XCTAssertTrue(change.patch.contains("+let value = 3"))
        var session = WorkSession(projectPath: root.path); session.markReviewed(change)
        try Data("let value = 4\n".utf8).write(to: file)
        let next = try GitRepository.snapshot(at: root)
        XCTAssertFalse(session.isReviewed(try XCTUnwrap(next.changes.first { $0.path == change.path })))
    }
    func testGitReadsSymlinkAsALinkWithoutReadingItsTarget() throws {
        let root = try temporaryDirectory(); try git(root, ["init", "-q"])
        let outside = try temporaryDirectory().appendingPathComponent("outside.txt")
        try Data("Contents outside this project".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("link").path, withDestinationPath: outside.path)
        let snapshot = try GitRepository.snapshot(at: root)
        XCTAssertEqual(snapshot.totalCount, 1)
        XCTAssertTrue(snapshot.changes[0].patch.contains("Symbolic link:"))
        XCTAssertFalse(snapshot.changes[0].patch.contains("Contents outside this project"))
    }
    func testGitWorksBeforeFirstCommitAndHashesBinaryChanges() throws {
        let root = try temporaryDirectory(); try git(root, ["init", "-q"])
        let file = root.appendingPathComponent("sample.bin")
        try Data([0, 1, 2]).write(to: file); try git(root, ["add", "."])
        let first = try GitRepository.snapshot(at: root)
        XCTAssertEqual(first.totalCount, 1)
        try Data([0, 1, 3]).write(to: file)
        let next = try GitRepository.snapshot(at: root)
        XCTAssertNotEqual(first.changes.first?.fingerprint, next.changes.first?.fingerprint)
    }
}
