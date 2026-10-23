import Foundation

/// Parses only metadata, timestamps, turn IDs and numeric counters. No messages are retained.
public struct CodexEventAccumulator {
    public let projectPath: String
    public let captureStartedAt: Date
    private var matchesProject = false
    public private(set) var isUnrelatedProject = false
    private var beganAfterCapture = false
    private var previous: Usage?
    private var seenTurns = Set<String>()
    public init(projectPath: String, captureStartedAt: Date) {
        self.projectPath = URL(fileURLWithPath: projectPath).resolvingSymlinksInPath().standardized.path
        self.captureStartedAt = captureStartedAt
    }
    public mutating func consume(_ line: Data) -> Usage {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let kind = object["type"] as? String,
              let payload = object["payload"] as? [String: Any] else { return Usage() }
        if kind == "session_meta" {
            if let cwd = payload["cwd"] as? String {
                let canonical = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().standardized.path
                matchesProject = canonical == projectPath || canonical.hasPrefix(projectPath + "/")
                isUnrelatedProject = !matchesProject
            }
            let stamp = Self.date(payload["timestamp"] as? String ?? object["timestamp"] as? String)
            beganAfterCapture = stamp.map { $0 >= captureStartedAt } ?? false
            return Usage()
        }
        guard matchesProject, kind == "event_msg" else { return Usage() }
        let isCurrent = Self.date(object["timestamp"] as? String).map { $0 >= captureStartedAt } ?? false
        if payload["type"] as? String == "task_started", let turn = payload["turn_id"] as? String {
            guard seenTurns.insert(turn).inserted, isCurrent else { return Usage() }
            return Usage(turns: 1)
        }
        guard payload["type"] as? String == "token_count",
              let info = payload["info"] as? [String: Any],
              let total = info["total_token_usage"] as? [String: Any] else { return Usage() }
        func count(_ key: String) -> Int { max(0, (total[key] as? NSNumber)?.intValue ?? 0) }
        let current = Usage(input: count("input_tokens"), cachedInput: count("cached_input_tokens"),
                            output: count("output_tokens"), reasoningOutput: count("reasoning_output_tokens"), total: count("total_tokens"))
        let old = previous
        previous = current
        guard isCurrent else { return Usage() }
        if let old { return current.increase(since: old) }
        return beganAfterCapture ? current : Usage()
    }
    private static func date(_ string: String?) -> Date? {
        guard let string else { return nil }
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }
}

public actor CodexUsageMonitor {
    private struct Cursor {
        var offset: UInt64 = 0
        var partial = Data()
        var accumulator: CodexEventAccumulator
    }
    private var cursors: [String: Cursor] = [:]
    private var captureStartedAt = Date()
    private var projectPath = ""
    public init() {}
    public func reset(projectPath: String, at now: Date = Date()) {
        self.projectPath = projectPath; captureStartedAt = now; cursors = [:]
    }
    public func poll(directory: URL) throws -> Usage {
        guard FileManager.default.isReadableFile(atPath: directory.path) else {
            throw NSError(domain: "Meatcheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "The selected Codex folder is unavailable. Reconnect it in Settings."])
        }
        var total = Usage()
        var nextCursors = cursors
        var enumerationError: Error?
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles], errorHandler: { _, error in
            enumerationError = error; return false
        }) else { throw CocoaError(.fileReadUnknown) }
        for case let file as URL in enumerator where file.pathExtension == "jsonl" {
            let values = try file.resourceValues(forKeys: Set(keys))
            guard values.isRegularFile == true else { continue }
            // Existing older sessions remain eligible when they receive new events.
            guard nextCursors[file.path] != nil || (values.contentModificationDate ?? .distantPast) >= captureStartedAt.addingTimeInterval(-86400) else { continue }
            var cursor = nextCursors[file.path] ?? Cursor(accumulator: CodexEventAccumulator(projectPath: projectPath, captureStartedAt: captureStartedAt))
            if cursor.accumulator.isUnrelatedProject { continue }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let size = UInt64(values.fileSize ?? 0)
            if size < cursor.offset { cursor = Cursor(accumulator: CodexEventAccumulator(projectPath: projectPath, captureStartedAt: Date())) }
            try handle.seek(toOffset: cursor.offset)
            readChunks: while let chunk = try handle.read(upToCount: 65536), !chunk.isEmpty {
                cursor.offset += UInt64(chunk.count); cursor.partial.append(chunk)
                while let newline = cursor.partial.firstIndex(of: 10) {
                    let line = Data(cursor.partial[..<newline])
                    cursor.partial.removeSubrange(...newline)
                    total.add(cursor.accumulator.consume(line))
                    if cursor.accumulator.isUnrelatedProject {
                        cursor.partial.removeAll(); cursor.offset = try handle.seekToEnd()
                        break readChunks
                    }
                }
                // Skip unusually large message records rather than retain prompt/code contents.
                if cursor.partial.count > 8_000_000 {
                    throw NSError(domain: "Meatcheck", code: 2, userInfo: [NSLocalizedDescriptionKey: "A Codex record is too large to read safely. Usage capture is paused; review tracking still works."])
                }
            }
            nextCursors[file.path] = cursor
        }
        if let enumerationError { throw enumerationError }
        cursors = nextCursors
        return total
    }
}
