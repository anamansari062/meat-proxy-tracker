import Foundation
import CryptoKit

/// Snapshot of recent code excerpts extracted purely from local agent transcripts
/// (`~/.claude/projects`, `~/.codex/sessions`, `~/.gemini/tmp`), never touching macOS TCC-protected folders
/// (`~/Documents`, `~/Desktop`, `~/Downloads`).
public struct TranscriptCodeSnapshot: Equatable, Sendable {
    public let excerpts: [QuizCodeExcerpt]
    public let codeContext: String
    public init(excerpts: [QuizCodeExcerpt], codeContext: String) {
        self.excerpts = excerpts
        self.codeContext = codeContext
    }
}

/// Extracts recent code edits and snippets for a project strictly from local coding-agent logs.
/// Never reads or stats the project directory on disk, so macOS never prompts for Documents/Desktop/Downloads access.
public enum TranscriptCodeExtractor {
    private static let extensions: Set<String> = [
        "swift", "py", "js", "jsx", "ts", "tsx", "rs", "go", "java", "kt", "kts",
        "c", "h", "cpp", "hpp", "m", "mm", "rb", "php", "sql", "sh", "cs", "dart", "vue", "svelte",
    ]

    public static func extract(
        sources: [ConversationSource],
        projectPath: String,
        now: Date = Date(),
        maxAge: TimeInterval = 7 * 86400
    ) -> TranscriptCodeSnapshot {
        let cutoff = now.addingTimeInterval(-maxAge)
        let canonicalProject = ProjectScope.canonical(projectPath)
        var editsByPath: [String: (date: Date, text: String)] = [:]
        var fencedBlocks: [(date: Date, label: String, text: String)] = []

        func recordEdit(rawPath: String, content: String, date: Date) {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 30 else { return }
            let relative = relativeProjectPath(rawPath, project: canonicalProject)
            guard let relative, isAllowedCodePath(relative) else { return }
            let clipped = String(trimmed.prefix(2400))
            if let existing = editsByPath[relative], existing.date > date { return }
            editsByPath[relative] = (date, clipped)
        }

        func recordFenced(from text: String, agent: AgentKind, date: Date) {
            guard text.contains("```") else { return }
            let parts = text.components(separatedBy: "```")
            var index = 1
            while index < parts.count {
                let rawBlock = parts[index]
                index += 2
                let lines = rawBlock.components(separatedBy: .newlines)
                guard lines.count >= 4 else { continue }
                let lang = lines[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let code = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                guard code.count >= 60 else { continue }
                let ext = lang.isEmpty ? "txt" : String(lang.prefix(12).filter { $0.isLetter || $0.isNumber })
                let label = "chat/\(agent.rawValue)-snippet-\(fencedBlocks.count + 1).\(ext.isEmpty ? "txt" : ext)"
                fencedBlocks.append((date, label, String(code.prefix(2400))))
            }
        }

        for source in sources {
            switch source.agent {
            case .claude:
                scanClaude(directory: source.directory, project: canonicalProject, cutoff: cutoff, recordEdit: recordEdit, recordFenced: recordFenced)
            case .codex:
                scanCodex(directory: source.directory, project: canonicalProject, cutoff: cutoff, recordEdit: recordEdit, recordFenced: recordFenced)
            case .gemini:
                scanGemini(directory: source.directory, project: canonicalProject, cutoff: cutoff, recordEdit: recordEdit, recordFenced: recordFenced)
            }
        }

        var items: [QuizCodeExcerpt] = editsByPath
            .sorted { $0.value.date == $1.value.date ? $0.key < $1.key : $0.value.date > $1.value.date }
            .prefix(20)
            .map { QuizCodeExcerpt(path: $0.key, text: AIQuizContextBuilder.redact($0.value.text)) }

        if items.isEmpty {
            items = fencedBlocks
                .sorted { $0.date > $1.date }
                .prefix(8)
                .map { QuizCodeExcerpt(path: $0.label, text: AIQuizContextBuilder.redact($0.text)) }
        }

        var hash = SHA256()
        hash.update(data: Data("transcript:\(items.count)\n".utf8))
        for item in items {
            hash.update(data: Data("\(item.path)\0\(item.text)\0".utf8))
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        return TranscriptCodeSnapshot(excerpts: items, codeContext: "transcript:" + digest)
    }

    private static func relativeProjectPath(_ raw: String, project: String) -> String? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !cleaned.contains("\0") else { return nil }
        if cleaned.hasPrefix("/") {
            let canonical = ProjectScope.canonical(cleaned)
            let prefix = project.hasSuffix("/") ? project : project + "/"
            guard canonical.hasPrefix(prefix) else { return nil }
            return String(canonical.dropFirst(prefix.count))
        }
        let normalized = cleaned.hasPrefix("./") ? String(cleaned.dropFirst(2)) : cleaned
        guard !normalized.hasPrefix(".."), !normalized.contains("/../") else { return nil }
        return normalized
    }

    private static func isAllowedCodePath(_ relative: String) -> Bool {
        let lower = relative.lowercased()
        guard !lower.contains("node_modules/"), !lower.contains("vendor/"),
              !lower.hasPrefix("."), !lower.contains("/."),
              !lower.contains("lockfile"), !lower.contains("package-lock") else { return false }
        let ext = URL(fileURLWithPath: relative).pathExtension.lowercased()
        return extensions.contains(ext)
    }

    private static func readTail(_ file: URL, limit: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        if let size = try? handle.seekToEnd(), size > UInt64(limit) {
            try? handle.seek(toOffset: size - UInt64(limit))
        } else {
            try? handle.seek(toOffset: 0)
        }
        return try? handle.read(upToCount: limit)
    }

    private static func recentFiles(_ urls: [URL], cutoff: Date, limit: Int) -> [(URL, Date)] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        return urls.compactMap { url -> (URL, Date)? in
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let modified = values.contentModificationDate, modified >= cutoff else { return nil }
            return (url, modified)
        }
        .sorted { $0.1 > $1.1 }
        .prefix(limit)
        .map { $0 }
    }

    private static func scanClaude(
        directory: URL,
        project: String,
        cutoff: Date,
        recordEdit: (String, String, Date) -> Void,
        recordFenced: (String, AgentKind, Date) -> Void
    ) {
        guard let files = try? AgentSessionFiles.claude(root: directory, projectPath: project) else { return }
        for (file, modified) in recentFiles(files, cutoff: cutoff, limit: 8) {
            guard let data = readTail(file, limit: 4 << 20) else { continue }
            for line in data.split(separator: 10) where !line.isEmpty {
                let slice = Data(line)
                guard ByteSearch.contains(slice, #""type":"assistant""#) else { continue }
                guard let record = try? JSONSerialization.jsonObject(with: slice) as? [String: Any],
                      record["isSidechain"] as? Bool != true else { continue }
                if let cwd = record["cwd"] as? String, !ProjectScope.contains(cwd, project: project) { continue }
                guard let message = record["message"] as? [String: Any],
                      let blocks = message["content"] as? [[String: Any]] else { continue }
                let date = parseDate(record["timestamp"] as? String) ?? modified
                for block in blocks {
                    let type = block["type"] as? String
                    if type == "tool_use", let name = block["name"] as? String, let input = block["input"] as? [String: Any] {
                        switch name {
                        case "Write":
                            if let path = input["file_path"] as? String, let content = input["content"] as? String {
                                recordEdit(path, content, date)
                            }
                        case "Edit":
                            if let path = input["file_path"] as? String, let content = input["new_string"] as? String {
                                recordEdit(path, content, date)
                            }
                        case "MultiEdit":
                            if let path = input["file_path"] as? String, let edits = input["edits"] as? [[String: Any]] {
                                let joined = edits.compactMap { $0["new_string"] as? String }.joined(separator: "\n\n")
                                if !joined.isEmpty { recordEdit(path, joined, date) }
                            }
                        default:
                            break
                        }
                    } else if type == "text", let text = block["text"] as? String {
                        recordFenced(text, .claude, date)
                    }
                }
            }
        }
    }

    private static func scanCodex(
        directory: URL,
        project: String,
        cutoff: Date,
        recordEdit: (String, String, Date) -> Void,
        recordFenced: (String, AgentKind, Date) -> Void
    ) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
        let all = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }
        var matched = 0
        for (file, modified) in recentFiles(all, cutoff: cutoff, limit: 60) {
            guard matched < 8 else { break }
            guard let cwd = RecentProjectFinder.codexCwd(file), ProjectScope.contains(cwd, project: project) else { continue }
            matched += 1
            guard let data = readTail(file, limit: 4 << 20) else { continue }
            for line in data.split(separator: 10) where !line.isEmpty {
                let slice = Data(line)
                guard ByteSearch.contains(slice, #"apply_patch"#) || ByteSearch.contains(slice, #"```"#) else { continue }
                guard let record = try? JSONSerialization.jsonObject(with: slice) as? [String: Any],
                      let payload = record["payload"] as? [String: Any] else { continue }
                let date = parseDate(record["timestamp"] as? String) ?? modified
                let payloadType = payload["type"] as? String
                if payloadType == "custom_tool_call" || payloadType == "function_call",
                   let name = payload["name"] as? String, name == "apply_patch" {
                    let patchText = (payload["input"] as? String) ?? (payload["arguments"] as? String) ?? ""
                    extractApplyPatch(patchText, date: date, recordEdit: recordEdit)
                } else if payloadType == "message", payload["role"] as? String == "assistant",
                          let content = payload["content"] as? [[String: Any]] {
                    for part in content {
                        if let text = part["text"] as? String { recordFenced(text, .codex, date) }
                    }
                } else if payloadType == "agent_message", let text = payload["message"] as? String {
                    recordFenced(text, .codex, date)
                }
            }
        }
    }

    private static func extractApplyPatch(_ patch: String, date: Date, recordEdit: (String, String, Date) -> Void) {
        var currentPath: String?
        var buffer: [String] = []
        func flush() {
            if let path = currentPath, !buffer.isEmpty {
                recordEdit(path, buffer.joined(separator: "\n"), date)
            }
            buffer.removeAll()
        }
        for line in patch.components(separatedBy: .newlines) {
            if line.hasPrefix("*** Update File: ") {
                flush(); currentPath = String(line.dropFirst("*** Update File: ".count))
            } else if line.hasPrefix("*** Add File: ") {
                flush(); currentPath = String(line.dropFirst("*** Add File: ".count))
            } else if line.hasPrefix("*** Delete File: ") || line.hasPrefix("*** End Patch") {
                flush(); currentPath = nil
            } else if currentPath != nil {
                if line.hasPrefix("@@") || line.hasPrefix("*** ") { continue }
                if line.hasPrefix("+") || line.hasPrefix(" ") {
                    buffer.append(String(line.dropFirst()))
                }
            }
        }
        flush()
    }

    private static func scanGemini(
        directory: URL,
        project: String,
        cutoff: Date,
        recordEdit: (String, String, Date) -> Void,
        recordFenced: (String, AgentKind, Date) -> Void
    ) {
        guard let files = try? AgentSessionFiles.gemini(root: directory, projectPath: project) else { return }
        for (file, modified) in recentFiles(files, cutoff: cutoff, limit: 6) {
            guard let data = try? Data(contentsOf: file), data.count <= 8 << 20 else { continue }
            var records: [[String: Any]] = []
            if file.pathExtension == "jsonl" {
                for line in data.split(separator: 10) where !line.isEmpty {
                    if let rec = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] { records.append(rec) }
                }
            } else if let session = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                records = (session["messages"] as? [[String: Any]]) ?? []
            }
            for record in records where record["type"] as? String == "gemini" {
                let date = parseDate(record["timestamp"] as? String) ?? modified
                if let toolCalls = record["toolCalls"] as? [[String: Any]] {
                    for call in toolCalls {
                        let name = call["name"] as? String ?? ""
                        let args = call["args"] as? [String: Any] ?? [:]
                        if (name == "write_file" || name == "replace"),
                           let path = (args["file_path"] as? String) ?? (args["path"] as? String),
                           let content = (args["content"] as? String) ?? (args["new_string"] as? String) {
                            recordEdit(path, content, date)
                        }
                    }
                }
                if let text = record["content"] as? String {
                    recordFenced(text, .gemini, date)
                }
            }
        }
    }

    private static func parseDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
    }
}
