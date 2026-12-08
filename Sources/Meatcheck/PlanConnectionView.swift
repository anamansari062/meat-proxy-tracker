import AppKit
import SwiftUI

struct PlanConnectionView: View {
    @ObservedObject var store: AppStore
    var body: some View {
        GroupBox("ChatGPT · optional") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Only needed for Get color back, which makes three questions with your ChatGPT plan. Colors work without it.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if store.planSessionOnly {
                    Text("Connection lasts until you quit Meatcheck. No Keychain access or Mac password; tracking stays saved.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let account = store.activePlanAccount {
                    Label(account.connected ? account.email : "Sign-in needed", systemImage: account.connected ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                        .font(.headline).textSelection(.enabled)
                    Text(account.sharing ? "ChatGPT plan usage is enabled." : "Enable ChatGPT plan usage in the browser to generate questions.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !store.planAccounts.isEmpty {
                    Picker("ChatGPT account", selection: Binding(get: { store.activePlanID ?? "" }, set: store.selectPlan)) {
                        Text("Choose account").tag("")
                        ForEach(store.planAccounts) { account in Text(account.label).tag(account.id) }
                    }.disabled(store.connectingPlan || store.disconnectingPlan || store.generatingQuiz)
                }
                if store.disconnectingPlan {
                    ProgressView("Disconnecting this app…").controlSize(.small)
                } else if store.connectingPlan {
                    HStack { ProgressView().controlSize(.small); Text("Finish sign-in in your browser…"); Button("Cancel", action: store.cancelPlanSignIn) }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Button("Continue with ChatGPT") {
                            let existing = store.activePlanID ?? (store.planAccounts.count == 1 ? store.planAccounts.first?.id : nil)
                            store.connectPlan(existingID: existing)
                        }.buttonStyle(.borderedProminent).tint(.primary)
                        HStack {
                            if !store.planAccounts.isEmpty { Button("Add account") { store.connectPlan() } }
                            if store.activePlanAccount != nil { Button("Disconnect", action: store.disconnectPlan) }
                            Button("Manage usage") { NSWorkspace.shared.open(URL(string: "https://chatgpt.com/settings/usage")!) }
                        }
                    }.disabled(store.generatingQuiz)
                }
                if let error = store.connectionError { Text(error).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
                Text("Meatcheck signs in with its own app connection, never Codex's credentials. Excerpts are sent only when you choose Get color back.")
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }
        .alert("You're using your ChatGPT plan", isPresented: $store.showPlanWelcome) {
            Button("Got it", role: .cancel) { }
            Button("Manage usage") { NSWorkspace.shared.open(URL(string: "https://chatgpt.com/settings/usage")!) }
        } message: {
            Text("AI questions use eligible usage in your ChatGPT plan or available credits. Review app access and usage limits in ChatGPT Settings. Tests send bounded excerpts from this project’s chat and code when you choose Get color back.")
        }
    }
}
