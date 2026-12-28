import Foundation
import CryptoKit

public struct RepositorySnapshot {
    public let changes: [FileChange]
    public let totalCount: Int
    public let branch: String
}

public enum GitRepository {
    private struct Result { let text: Data; let code: Int32; let truncated: Bool }
    private static func run(_ directory: URL, _ arguments: [String], limit: Int = 1_000_000) throws -> Result {
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path] + arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["GIT_OPTIONAL_LOCKS": "0", "LC_ALL": "C"]) { _, new in new }
        let pipe = Pipe(); process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
        try process.run()
        var data = Data(); var truncated = false
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
            let available = max(0, limit - data.count)
            data.append(chunk.prefix(available)); if chunk.count > available { truncated = true }
        }
        process.waitUntilExit()
        return Result(text: data, code: process.terminationStatus, truncated: truncated)
    }
    public static func root(for directory: URL) throws -> URL {
        let result = try run(directory, ["rev-parse", "--show-toplevel"])
        guard result.code == 0, let path = String(data: result.text, encoding: .utf8)?.trimmingCharacters(in: .newlines), !path.isEmpty else {
            throw NSError(domain: "Meatcheck", code: 3, userInfo: [NSLocalizedDescriptionKey: "Choose a folder inside a Git repository. Meatcheck uses Git to track the exact code version you reviewed."])
        }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath()
    }
    /// Up to `limit` tracked file paths, used only to guess the kind of project locally.
    public static func trackedFiles(at directory: URL, limit: Int = 5000) -> [String] {
        guard let result = try? run(directory, ["ls-files", "-z"], limit: 1_000_000), result.code == 0 else { return [] }
        return Array(result.text.split(separator: 0).prefix(limit).compactMap { String(data: $0, encoding: .utf8) })
    }
    public static func snapshot(at directory: URL) throws -> RepositorySnapshot {
        let head = try run(directory, ["rev-parse", "--verify", "HEAD"])
        let reference: String
        if head.code == 0 { reference = "HEAD" }
        else {
            let emptyTree = try run(directory, ["hash-object", "-t", "tree", "/dev/null"])
            guard emptyTree.code == 0 else { throw CocoaError(.fileReadUnknown) }
            reference = String(decoding: emptyTree.text, as: UTF8.self).trimmingCharacters(in: .newlines)
        }
        let tracked = try run(directory, ["diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--relative", "--name-only", "-z", reference, "--", "."], limit: 2_000_000)
        let untracked = try run(directory, ["ls-files", "--others", "--exclude-standard", "-z"], limit: 2_000_000)
        guard tracked.code == 0, untracked.code == 0, !tracked.truncated, !untracked.truncated else {
            throw NSError(domain: "Meatcheck", code: 4, userInfo: [NSLocalizedDescriptionKey: "Could not read the complete list of Git changes. Review coverage is unavailable."])
        }
        func paths(_ data: Data) -> [String] { data.split(separator: 0).compactMap { String(data: $0, encoding: .utf8) } }
        let newPaths = Set(paths(untracked.text))
        let allPaths = Array(Set(paths(tracked.text)).union(newPaths)).sorted()
        var changes: [FileChange] = []
        for path in allPaths.prefix(200) {
            let file = directory.appendingPathComponent(path)
            var patch: String; var truncated = false
            let symlink = try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)
            if let symlink {
                patch = "Symbolic link: \(path) -> \(symlink)\nReview the link target, not the linked file contents."
            } else if newPaths.contains(path) {
                if let handle = try? FileHandle(forReadingFrom: file) {
                    defer { try? handle.close() }
                    let contents = try handle.read(upToCount: 131073) ?? Data()
                    truncated = contents.count > 131072
                    patch = String(data: contents.prefix(131072), encoding: .utf8) ?? "Binary file — review this file in your editor."
                    patch = "New file: \(path)\n\n" + patch
                } else { patch = "New file — open it in your editor to review." }
            } else {
                let result = try run(directory, ["diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--relative", reference, "--", path], limit: 131072)
                guard result.code == 0 else { throw CocoaError(.fileReadUnknown) }
                patch = String(decoding: result.text, as: UTF8.self); truncated = result.truncated
            }
            var hash = SHA256()
            hash.update(data: Data(patch.utf8))
            // Hash the complete current file so edits outside a truncated/binary preview invalidate reviews.
            if symlink == nil, let handle = try? FileHandle(forReadingFrom: file) {
                defer { try? handle.close() }
                while let data = try handle.read(upToCount: 65536), !data.isEmpty { hash.update(data: data) }
            }
            let fingerprint = hash.finalize().map { String(format: "%02x", $0) }.joined()
            changes.append(FileChange(path: path, patch: patch, fingerprint: fingerprint, isUntracked: newPaths.contains(path), truncated: truncated))
        }
        let branchResult = try run(directory, ["branch", "--show-current"])
        let branch = String(decoding: branchResult.text, as: UTF8.self).trimmingCharacters(in: .newlines)
        return RepositorySnapshot(changes: changes, totalCount: allPaths.count, branch: branch.isEmpty ? "Detached HEAD" : branch)
    }
}
