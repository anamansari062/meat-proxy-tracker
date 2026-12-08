// Runs inside an ad-hoc signed app bundle. Only synthetic public metadata is used.
import AppKit
import Foundation
import MeatcheckCore

@main struct VerifySessionConnection {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--data-directory"), args.indices.contains(index + 1) else { fatalError("Pass isolated metadata directory") }
        let directory = URL(fileURLWithPath: args[index + 1]).standardizedFileURL
        precondition(directory.path.hasPrefix(FileManager.default.currentDirectoryPath + "/.build/"))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let account = PlanAccount(clientID: "synthetic-client", subject: "synthetic-user", email: "fixture@example.invalid", connected: true, sharing: true)
        let value: [String: Any] = ["hostID": "urn:uuid:fixture", "activeID": "synthetic-client", "accounts": [try JSONSerialization.jsonObject(with: JSONEncoder().encode(account))], "secretIDs": ["synthetic-client": "older-protected-item"]]
        let file = directory.appendingPathComponent("accounts.json")
        try JSONSerialization.data(withJSONObject: value).write(to: file)
        let provider = ChatGPTPlanConnection(directory: directory)
        let state = try await provider.state(loadModels: false)
        precondition(state.sessionOnly, "The packaged local app must select memory-only credentials")
        precondition(state.accounts.first?.connected == false && state.models.isEmpty, "Old saved metadata must require browser sign-in")
        print("Native app-bundle check passed: memory-only connection, stale saved state cleared, no model request")
    }
}
