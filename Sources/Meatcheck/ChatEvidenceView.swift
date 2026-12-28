import SwiftUI
import MeatcheckCore

struct ChatEvidenceView: View {
    @ObservedObject var store: AppStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Your side of the conversation").font(.title3.weight(.semibold))
                        Text("Latest 12 messages · past 7 days · this project only")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { Task { await store.refreshConversation(force: true) } } label: {
                        Label(store.analyzingConversation ? "Reading…" : "Refresh", systemImage: "arrow.clockwise")
                    }.disabled(!store.conversationEnabled || !store.sourcesConnected || store.analyzingConversation)
                }
                Toggle("Analyze this project locally", isOn: Binding(get: { store.conversationEnabled }, set: store.setConversationEnabled))
                    .disabled(store.session == nil || !store.canWrite)
                Text("Finds visible participation using English phrase rules. Questions and decisions are evidence of engagement, not proof you understand the code. Quiet work, non-English conversation, and work outside Codex, Claude Code, and Gemini CLI may be missed. No screen access or uploads.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !store.sourcesConnected {
                    Text("No \(store.agentNames) chats on this Mac yet. They're picked up automatically once you chat.").font(.callout).foregroundStyle(.secondary)
                }
                if let error = store.conversationError { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
                if store.conversationEnabled, let report = store.conversation {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            Circle().fill(PetColors.juice(report.juiceLevel)).frame(width: 10, height: 10)
                            Text("Participation juice").font(.headline)
                            Spacer()
                            Text(report.scannedAt, style: .time).font(.caption).foregroundStyle(.secondary)
                        }
                        Text("\(report.engagedCount) of \(report.messages.count) messages with participation signals · \(report.categories.count) signal types")
                            .font(.callout)
                        Text("\(report.substantiveCount) substantive messages · \(report.handoffCount) handoffs in the latest \(report.recent.count)").font(.callout)
                        Text(report.reason).font(.caption).foregroundStyle(.secondary)
                        if store.activeRecovery != nil { Label("Pet refilled by a 3/3 code check", systemImage: "checkmark.seal.fill").font(.callout).foregroundStyle(.green) }
                        if store.needsCodeCheck { Button("Take a 3-question code check") { store.showQuizInline() } }
                        if report.excludedCount > 0 {
                            Text("\(report.excludedCount) excluded message\(report.excludedCount == 1 ? "" : "s") omitted from the evidence.").font(.caption).foregroundStyle(.secondary)
                        }
                        if report.approvalStreak > 0 {
                            Text("\(report.approvalStreak) recent brief approval\(report.approvalStreak == 1 ? "" : "s") following assistant replies.").font(.caption).foregroundStyle(.secondary)
                        }
                        if let warning = report.warning { Text(warning).font(.caption).foregroundStyle(.orange) }
                        Text("Green to orange to red: the reserve drains with repeated handoffs and refills with substantive participation. Unknown evidence is unscored; pause is labeled separately. Idle time, tokens, and review marks do not drain it.")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(13).background(Color(nsColor: .controlBackgroundColor)).cornerRadius(10)
                    if report.messages.isEmpty {
                        Text("No eligible messages found yet. Nothing here means ‘you weren’t thinking.’")
                            .foregroundStyle(.secondary).padding(.vertical, 12)
                    }
                    ForEach(report.messages.reversed()) { message in
                        VStack(alignment: .leading, spacing: 9) {
                            HStack {
                                Text(message.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button("Exclude message") { store.excludeConversationMessage(message.id) }
                                    .buttonStyle(.link).font(.caption)
                            }
                            Text(String(message.text.prefix(700)) + (message.text.count > 700 ? "…" : ""))
                                .font(.system(size: 12)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            if message.substantive { Text("Substantive contribution").font(.caption.weight(.semibold)).foregroundStyle(.green) }
                            if message.delegated { Text("Handoff · request without substantive reasoning").font(.caption).foregroundStyle(.orange) }
                            if message.signals.isEmpty {
                                Text(message.contextualApproval ? "Brief approval · exact short reply after an assistant response. This can be a reasonable decision." : "No rule matched. This is not evidence of a lack of thought.")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else {
                                ForEach(message.signals, id: \.self) { signal in
                                    Text("\(signal.title) · \(signal.explanation)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Text("\(message.agent.title) chat \(message.thread.prefix(8)) · text kept in memory only")
                                .font(.system(size: 10)).foregroundStyle(.tertiary)
                        }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(nsColor: .textBackgroundColor)).cornerRadius(10)
                    }
                } else if !store.conversationEnabled {
                    Text("Off for this project. Enabling reads recent local history; disabling clears the in-memory report. Your chat files are never changed.")
                        .foregroundStyle(.secondary)
                } else if store.analyzingConversation {
                    ProgressView("Reading local history…").controlSize(.small)
                }
                if !store.data.excludedConversationMessages.isEmpty {
                    Button("Restore excluded messages (all projects)", action: store.restoreConversationMessages).buttonStyle(.link)
                    Text("Only message hashes are saved for exclusions; the original text stays in the agents’ files.").font(.caption).foregroundStyle(.secondary)
                }
                Text("GitHub is disconnected. Review marks and reflection notes remain separate, self-reported evidence.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(2)
        }.onAppear { Task { await store.refreshConversation(force: true) } }
    }
}
