import AppKit
import SwiftUI
import MeatcheckCore

private enum Palette {
    static let green = Color(red: 0.40, green: 0.52, blue: 0.29)
    static let face = Color(red: 0.20, green: 0.27, blue: 0.16)
}

enum Display {
    static func count(_ number: Int) -> String {
        if number >= 1_000_000 { return String(format: "%.1fm", Double(number) / 1_000_000) }
        if number >= 1000 { return String(format: "%.1fk", Double(number) / 1000) }
        return String(number)
    }
}

struct BuddyFace: View {
    let mood: BuddyMood
    private var bodyColor: Color { PetColors.body(mood) }
    var body: some View {
        ZStack {
            Ellipse().fill(Color.black.opacity(0.07)).frame(width: 62, height: 8).offset(y: 33)
            RoundedRectangle(cornerRadius: 24).fill(bodyColor.gradient).frame(width: 72, height: 63)
                .rotationEffect(.degrees(-5))
            HStack(spacing: 24) {
                Capsule().fill(bodyColor.gradient).frame(width: 10, height: 15)
                Capsule().fill(bodyColor.gradient).frame(width: 10, height: 15)
            }.offset(y: 29)
            HStack(spacing: 17) {
                Capsule().fill(Palette.face).frame(width: 6, height: eyeHeight)
                Capsule().fill(Palette.face).frame(width: 6, height: eyeHeight)
            }.offset(y: -1)
            if mood == .driving {
                Image(systemName: "mouth").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.face).offset(y: 15)
            } else {
                Capsule().fill(Palette.face).frame(width: mood == .passenger ? 5 : 9, height: mood == .passenger ? 5 : 2).offset(y: 15)
            }
            HStack(spacing: 39) {
                Ellipse().fill(Color(red: 0.82, green: 0.58, blue: 0.51).opacity(0.5)).frame(width: 9, height: 4)
                Ellipse().fill(Color(red: 0.82, green: 0.58, blue: 0.51).opacity(0.5)).frame(width: 9, height: 4)
            }.offset(y: 9)
        }.frame(width: 84, height: 76).accessibilityHidden(true)
    }
    private var eyeHeight: CGFloat {
        switch mood { case .passenger, .paused: return 3; case .cruise: return 6; default: return 10 }
    }
}

struct DetailsView: View {
    @ObservedObject var store: AppStore
    var body: some View {
        VStack(spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Your evidence").font(.title2.weight(.semibold))
                    Text(store.session.map { "\($0.projectName) · \(store.paused ? "paused" : "session in progress")" } ?? "Start a project session to collect evidence.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(store.session == nil ? "Choose project…" : "Switch project…", action: store.chooseProject)
            }
            Picker("View", selection: $store.selectedTab) {
                ForEach(DetailTab.allCases, id: \.self) { tab in Text(tab.rawValue).tag(tab) }
            }.pickerStyle(.segmented).labelsHidden()
            Group {
                switch store.selectedTab {
                case .evidence: ChatEvidenceView(store: store)
                case .review: ReviewView(store: store)
                case .checks: ChecksView(store: store)
                case .history: HistoryView(store: store)
                case .settings: SettingsView(store: store)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.padding(20).frame(minWidth: 610, minHeight: 410).background(Color(nsColor: .windowBackgroundColor))
    }
}

struct ReviewView: View {
    @ObservedObject var store: AppStore
    @State private var selected: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Uncommitted changes\(store.snapshot.map { " · \($0.branch)" } ?? "")").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { Task { await store.refresh(forceGit: true) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .disabled(store.refreshing || store.session == nil)
            }
            if let error = store.gitError { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if store.totalChanges > 200 { Text("Showing 200 of \(store.totalChanges) files. Other files count as unreviewed.").font(.caption).foregroundStyle(.secondary) }
            if store.changes.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "doc.text.magnifyingglass").font(.system(size: 28)).foregroundStyle(.secondary)
                    Text(store.session == nil ? "Choose a project to start" : (store.refreshing ? "Reading Git changes…" : "No uncommitted changes"))
                    Text("Review tracking covers staged, unstaged, and untracked files. Committed changes are outside this MVP.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(store.changes, selection: $selected) { change in
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: store.session?.isReviewed(change) == true ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(store.session?.isReviewed(change) == true ? Palette.green : .secondary)
                            Text(change.path).font(.system(size: 12)).lineLimit(3)
                        }.padding(.vertical, 3).tag(change.path)
                    }.frame(minWidth: 160, idealWidth: 205, maxWidth: 280)
                    if let change = store.changes.first(where: { $0.path == selected }) {
                        VStack(alignment: .leading, spacing: 9) {
                            Text(change.path).font(.headline).textSelection(.enabled)
                            if change.truncated { Text("Preview truncated. Open the full file in your editor before confirming review.").font(.caption).foregroundStyle(.orange) }
                            ScrollView([.vertical, .horizontal]) {
                                Text(change.patch.isEmpty ? "No textual diff available. Review the file in your editor." : change.patch)
                                    .font(.system(size: 11, design: .monospaced)).textSelection(.enabled).padding(12)
                                    .frame(maxWidth: .infinity, alignment: .topLeading)
                            }.background(Color(nsColor: .textBackgroundColor)).cornerRadius(7)
                            HStack {
                                Button("Open file") {
                                    if let root = store.session?.projectPath { NSWorkspace.shared.open(URL(fileURLWithPath: root).appendingPathComponent(change.path)) }
                                }
                                Spacer()
                                Button(store.session?.isReviewed(change) == true ? "Reviewed this version" : "Mark this version reviewed") {
                                    Task { await store.markReviewed(change) }
                                }.buttonStyle(.borderedProminent).tint(Palette.green)
                                    .disabled(store.markingReview || store.session?.isReviewed(change) == true)
                            }
                            Text("Self-reported. Further edits invalidate this review. No files are changed by Meatcheck.")
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(.leading, 10).frame(minWidth: 330)
                    } else {
                        Text("Select a file to review its changes.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }.onAppear { Task { await store.refresh(forceGit: true) } }
    }
}

struct ChecksView: View {
    @ObservedObject var store: AppStore
    @State private var draft = ""
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("A short pause to explain the code in your own words.").foregroundStyle(.secondary)
                if let session = store.session {
                    if let check = session.pendingCheck {
                        Text(check.prompt).font(.title3.weight(.medium)).textSelection(.enabled)
                        TextEditor(text: $draft).font(.body).frame(minHeight: 115).padding(5)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                            .accessibilityLabel("Your explanation")
                        HStack {
                            Button("Skip this check") { store.skipCheck(check.id); draft = "" }
                            Spacer()
                            Button("Save my explanation") { store.saveCheck(check.id, answer: draft); draft = "" }
                                .buttonStyle(.borderedProminent).tint(Palette.green)
                                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    } else {
                        Label("No check pending", systemImage: "lightbulb").font(.headline)
                        Button("New understanding check") { store.requestCheck(file: store.changes.first?.path) }
                    }
                    Text("Saved as self-reported evidence. No AI grading or network calls. Skipping does not lower a score.")
                        .font(.callout).foregroundStyle(.secondary)
                    Divider()
                    Text("Recorded reflections · \(session.answeredCheckCount)").font(.headline)
                    ForEach(session.checks.reversed().filter(\.isAnswered)) { check in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(check.createdAt, style: .time).font(.caption).foregroundStyle(.secondary)
                            Text(check.prompt).font(.callout.weight(.medium))
                            Text(check.answer).textSelection(.enabled)
                        }.padding(.vertical, 6)
                        Divider()
                    }
                } else {
                    Button("Start a project session…", action: store.chooseProject)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(2)
        }.onChange(of: store.session?.pendingCheck?.id) { _ in draft = "" }
    }
}

struct HistoryView: View {
    @ObservedObject var store: AppStore
    var body: some View {
        if store.data.sessions.isEmpty {
            Text("Your sessions will appear here. History stays on this Mac.")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(store.data.sessions) { session in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 7) {
                                Text(session.projectPath).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                Text("\(session.usage.input.formatted()) input · \(session.usage.output.formatted()) output · \(session.usage.turns) AI turns")
                                Text("Cached input (included in input): \(session.usage.cachedInput.formatted())").font(.caption).foregroundStyle(.secondary)
                                Text("\(session.reviews.count) version-specific review records · \(session.answeredCheckCount) explanations")
                                ForEach(session.checks.filter(\.isAnswered)) { check in
                                    Text(check.prompt).font(.callout.weight(.medium))
                                    Text(check.answer).font(.callout).textSelection(.enabled)
                                }
                            }.padding(.vertical, 7)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(session.projectName).font(.headline)
                                    Text(session.startedAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(Display.count(session.usage.total)) tokens").monospacedDigit()
                                Text(session.endedAt == nil ? "Open" : "Ended").font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(12).background(Color(nsColor: .controlBackgroundColor)).cornerRadius(10)
                    }
                }.padding(2)
            }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var store: AppStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let error = store.storageError { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                GroupBox("Codex usage") {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(store.usageStatus).font(.headline)
                        Text(store.data.codexDirectory ?? "Connect your local Codex sessions folder to count new usage for the selected Git project.")
                            .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        HStack {
                            Button(store.data.codexDirectory == nil ? "Connect Codex…" : "Change folder…", action: store.connectCodex)
                            if store.data.codexDirectory != nil { Button("Disconnect", action: store.disconnectCodex) }
                        }
                        Text("Counts only new events while capture is running. Input includes cached input; output includes reasoning tokens. Existing history is not imported. Usage may arrive after a turn completes.")
                            .font(.caption).foregroundStyle(.secondary)
                        if let error = store.usageError { Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                GroupBox("Local chat evidence") {
                    VStack(alignment: .leading, spacing: 9) {
                        Toggle("Analyze this project’s Codex conversations", isOn: Binding(get: { store.conversationEnabled }, set: store.setConversationEnabled))
                            .disabled(store.session == nil || !store.canWrite)
                        Text("Looks at the latest 12 user messages from the past 7 days, scoped to this project. English phrase rules run on this Mac. Text stays in memory and is cleared when disabled or the app closes. No chat text is copied into history.")
                            .font(.callout).foregroundStyle(.secondary)
                        Button("Inspect chat evidence") { store.selectedTab = .evidence }
                        Text("GitHub: not connected. Optional for a later version.").font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                GroupBox("Your buddy") {
                    VStack(alignment: .leading, spacing: 11) {
                        Toggle("Keep the widget above other windows", isOn: Binding(get: { store.data.alwaysOnTop }, set: store.setPin))
                        Picker("Understanding check", selection: Binding(get: { store.data.reminderMinutes }, set: store.setInterval)) {
                            Text("Only when I ask").tag(0)
                            Text("About every 10 minutes").tag(10)
                            Text("About every 20 minutes").tag(20)
                            Text("About every 30 minutes").tag(30)
                        }.frame(maxWidth: 410)
                        Text("Checks appear quietly while a session has code changes; reminders wait when recent chats already show varied participation. No notifications or forced interruptions. Sessions resume paused after restarting or sleep.")
                            .font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                GroupBox("How the mood works") {
                    Text("Mint: at least two recent messages show three different participation signals, including a hypothesis, reasoned decision, challenge, or verification. Honey: some signals, with limited evidence. Coral: the latest four or more replies are brief approvals following assistant replies. Pale blue: too little or unavailable evidence. Blue-gray: paused. Token totals and review counts never determine the body color. These rules do not prove understanding, authorship, or code quality.")
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                GroupBox("Local by default") {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Reads the selected project’s Git changes and numeric Codex counters. Optional chat evidence reads scoped user messages in memory. History saves usage totals, paths, review fingerprints, reflection notes, preferences, and hashes of excluded messages. No clipboard, screen recording, keystroke tracking, or network calls.")
                            .font(.callout).foregroundStyle(.secondary)
                        Button("Open local history folder") { NSWorkspace.shared.open(store.dataDirectory) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
            }.padding(2)
        }
    }
}
