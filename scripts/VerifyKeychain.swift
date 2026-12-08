// Uses only synthetic items in a randomly scoped test service, never account credentials.
import Foundation
@testable import MeatcheckCore

let arguments = CommandLine.arguments
precondition(arguments.count == 3)
let store = PlanKeychain(scope: "Meatcheck-verification-" + arguments[1])
let original = "synthetic-original", fresh = "synthetic-reconnected"
let payload = Data("synthetic-test-value-not-a-token".utf8)
#if KEYCHAIN_WRITER
if arguments[2] == "cleanup" {
    try store.remove(original)
} else {
    try store.save(payload, id: original)
    let readBack = try store.read(original); precondition(readBack == payload)
    print("Synthetic item created by first build")
}
#else
let started = Date()
do {
    _ = try store.read(original)
    fatalError("Different ad-hoc build unexpectedly read the protected synthetic item")
} catch {
    precondition(error.localizedDescription == AIQuizError.reconnect.localizedDescription)
}
precondition(Date().timeIntervalSince(started) < 5, "A blocked item must return without waiting for a password")
try store.save(payload, id: fresh)
let readBack = try store.read(fresh); precondition(readBack == payload)
try store.remove(fresh)
print("Keychain native check passed: cross-build access fails without UI; a fresh protected item saves and reads normally")
#endif
