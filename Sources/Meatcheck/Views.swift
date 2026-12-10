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

/// Animating the scalar keeps every transition passing through orange, including a green-to-red jump.
struct BuddyFace: View, Animatable {
    let mood: BuddyMood
    private var level: Double
    private let hasEvidence: Bool
    init(mood: BuddyMood, juiceLevel: Double?) {
        self.mood = mood; level = juiceLevel ?? 0.5; hasEvidence = juiceLevel != nil
    }
    var animatableData: Double { get { level } set { level = newValue } }
    private var bodyColor: Color { PetColors.juice(hasEvidence ? level : nil) }
    var body: some View {
        ZStack {
            Ellipse().fill(Color.black.opacity(0.07)).frame(width: 62, height: 8).offset(y: 33)
            ZStack {
                RoundedRectangle(cornerRadius: 24).fill(.white.opacity(hasEvidence ? 0.74 : 0.40))
                RoundedRectangle(cornerRadius: 24).fill(bodyColor.opacity(hasEvidence ? 0.35 : 0.05))
                if hasEvidence { JuiceSurface(level: level).fill(bodyColor.gradient).clipShape(RoundedRectangle(cornerRadius: 24)) }
                RoundedRectangle(cornerRadius: 24).strokeBorder(bodyColor.opacity(hasEvidence ? 0.65 : 0.30), lineWidth: 1)
                Capsule().fill(.white.opacity(0.30)).frame(width: 5, height: 21).rotationEffect(.degrees(12)).offset(x: -23, y: -10)
            }.frame(width: 72, height: 63).rotationEffect(.degrees(-5))
            HStack(spacing: 24) {
                Capsule().fill(bodyColor.gradient).frame(width: 10, height: 15)
                Capsule().fill(bodyColor.gradient).frame(width: 10, height: 15)
            }.offset(y: 29)
            HStack(spacing: 17) {
                Capsule().fill(Palette.face).frame(width: 6, height: eyeHeight)
                Capsule().fill(Palette.face).frame(width: 6, height: eyeHeight)
            }.offset(y: -1)
            if hasEvidence && level >= 0.75 && mood != .paused {
                Image(systemName: "mouth").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.face).offset(y: 15)
            } else {
                Capsule().fill(Palette.face).frame(width: hasEvidence && level <= 0.25 ? 5 : 9, height: hasEvidence && level <= 0.25 ? 5 : 2).offset(y: 15)
            }
            HStack(spacing: 39) {
                Ellipse().fill(.white.opacity(0.24)).frame(width: 9, height: 4)
                Ellipse().fill(.white.opacity(0.24)).frame(width: 9, height: 4)
            }.offset(y: 9)
        }.frame(width: 84, height: 76).accessibilityHidden(true)
    }
    private var eyeHeight: CGFloat { mood == .paused ? 3 : (!hasEvidence || level >= 0.75 ? 10 : (level <= 0.25 ? 3 : 6)) }
}

private struct JuiceSurface: Shape {
    let level: Double
    func path(in rect: CGRect) -> Path {
        let fill = max(0.12, min(1, level))
        let y = rect.height * (1 - fill)
        var path = Path()
        path.move(to: CGPoint(x: 0, y: y))
        path.addCurve(to: CGPoint(x: rect.width, y: y), control1: CGPoint(x: rect.width * 0.33, y: y - 3), control2: CGPoint(x: rect.width * 0.66, y: y + 3))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY)); path.closeSubpath()
        return path
    }
}

struct DetailsView: View {
    @ObservedObject var store: AppStore
    var body: some View {
        Group {
            if store.selectedTab == .projects { CodexProjectPickerView(store: store) }
            else if store.selectedTab == .settings { SettingsView(store: store) }
            else if store.selectedTab == .setup { SetupView(store: store) }
            else { QuizView(store: store) }
        }.padding(22).frame(minWidth: 396, minHeight: 396)
            .background(Color(nsColor: .windowBackgroundColor))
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
                                ForEach(store.data.quizRecords.filter { $0.sessionID == session.id }) { record in
                                    Text("Code check: \(record.score)/\(record.total) · \(record.passed ? "passed" : "not passed") · \(record.completedAt.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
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

/// Shared status rows: one line per connection with a single action each.
struct SetupRows: View {
    @ObservedObject var store: AppStore
    var includeChatGPT = true
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AgentPicker(store: store)
            row(done: store.session != nil, title: "Project",
                detail: store.session?.projectName ?? "Pick a project you've used with \(store.agentNames).") {
                Button(store.session == nil ? "Choose…" : "Change…", action: store.chooseProject).disabled(!store.canWrite)
            }
            if includeChatGPT {
                row(done: store.planReady, title: "ChatGPT · optional",
                    detail: chatGPTStatus) {
                    if store.connectingPlan { Button("Cancel", action: store.cancelPlanSignIn) }
                    else if !store.planReady {
                        Button("Continue with ChatGPT") { store.connectPlan(existingID: store.activePlanID ?? (store.planAccounts.count == 1 ? store.planAccounts.first?.id : nil)) }
                            .disabled(store.disconnectingPlan || store.generatingQuiz)
                    }
                }
            }
        }
    }
    private var chatGPTStatus: String {
        if store.connectingPlan { return "Finish sign-in in your browser." }
        if store.planReady { return store.activePlanAccount?.email ?? "Connected" }
        return "Used for the three-question color check."
    }

    private func row<Action: View>(done: Bool, title: String, detail: String, @ViewBuilder action: () -> Action) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle").foregroundStyle(done ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            action()
        }
    }
}

/// Which coding agents' local chats color the pet. Messages from every selected agent are merged.
struct AgentPicker: View {
    @ObservedObject var store: AppStore
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Agents").font(.headline)
                Spacer()
                Button(store.sourcesConnected ? "Reconnect" : "Connect", action: store.connectAgents).disabled(!store.canWrite)
            }
            ForEach(AgentKind.allCases) { agent in
                let selected = store.selectedAgents.contains(agent)
                HStack(alignment: .top, spacing: 10) {
                    Toggle(isOn: Binding(get: { selected }, set: { store.setAgent(agent, enabled: $0) })) { EmptyView() }
                        .toggleStyle(.checkbox).labelsHidden()
                        .disabled(!store.canWrite || (selected && store.selectedAgents.count == 1))
                        .accessibilityLabel("Use \(agent.title) chats")
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(agent.title).font(.callout.weight(.medium))
                            if selected {
                                Circle().fill(store.agentFound(agent) ? Color.green : Color.orange).frame(width: 7, height: 7)
                                    .accessibilityLabel(store.agentFound(agent) ? "found" : "not found")
                            }
                        }
                        Text(store.agentDetail(agent)).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
            }
            Text("Your messages from every checked agent are combined, newest first. Agents' files are only read, never changed.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct AgentBadge: View {
    let agent: AgentKind
    var body: some View {
        Text(agent.title).font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.primary.opacity(0.07), in: Capsule())
    }
}

/// Welcome/setup, reachable from the pet and from Settings.
struct SetupView: View {
    @ObservedObject var store: AppStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Welcome to Meatcheck").font(.title3.weight(.semibold))
                Text("Your pet shows how involved you are in one project across Codex, Claude Code, and Gemini CLI: green when you're reasoning, orange, then red when you're mostly handing off. Chats are read on this Mac only.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                SetupRows(store: store)
                if let error = store.connectionError { Text(error).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
                Text("Click the pet any time to see your color. Get color back asks three quick questions about your recent code.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(2)
        }
        .alert("You're using your ChatGPT plan", isPresented: $store.showPlanWelcome) {
            Button("Got it", role: .cancel) { }
        } message: {
            Text("Get color back uses eligible usage in your ChatGPT plan or available credits. Manage Meatcheck's access in ChatGPT Settings.")
        }
    }
}

struct SettingsView: View {
    @ObservedObject var store: AppStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Settings").font(.title3.weight(.semibold))
                    Spacer()
                    Button("Setup guide", action: store.showSetup).buttonStyle(.link)
                }
                if let error = store.storageError { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
                SetupRows(store: store, includeChatGPT: false)
                Toggle("Color from this project's agent chats", isOn: Binding(get: { store.conversationEnabled }, set: store.setConversationEnabled))
                    .disabled(store.session == nil || !store.canWrite)
                if let error = store.conversationError { Text(error).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
                if store.codexConnected { Button("Disconnect Codex", action: store.disconnectCodex).buttonStyle(.link) }
                Divider()
                PlanConnectionView(store: store)
                Toggle("Keep pet on top", isOn: Binding(get: { store.data.alwaysOnTop }, set: store.setPin))
                Text("Colors come from this project's chats with the checked agents, read on this Mac. No screen or clipboard access. Chat and code excerpts go to OpenAI only when you choose Get color back.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(2)
        }
    }
}

struct CodexProjectPickerView: View {
    @ObservedObject var store: AppStore
    @State private var search = ""
    private var matches: [CodexProject] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.codexProjects.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Choose project").font(.title3.weight(.semibold))
                Spacer()
                Button { Task { await store.refreshCodexProjects() } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh projects").disabled(store.loadingProjects || store.choosingProject)
            }
            if store.codexProjects.count > 6 || !search.isEmpty {
                TextField("Search projects", text: $search).textFieldStyle(.roundedBorder)
            }
            if store.loadingProjects { ProgressView("Reading projects…").controlSize(.small) }
            if let error = store.projectListError { Text(error).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(matches) { project in
                        Button { Task { await store.selectCodexProject(project) } } label: {
                            HStack(spacing: 12) {
                                Image(systemName: project.available ? "folder" : "icloud.slash").foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(project.label).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary)
                                    if project.label != project.name {
                                        Text((project.path as NSString).abbreviatingWithTildeInPath)
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                                    }
                                    if project.folderCount > 1 {
                                        Text("Tracks this workspace only.").font(.caption).foregroundStyle(.secondary)
                                    }
                                    if !project.available { Text("Unavailable on this Mac").font(.caption).foregroundStyle(.secondary) }
                                    if store.selectedAgents.count > 1 {
                                        HStack(spacing: 4) { ForEach(project.agents.sorted()) { AgentBadge(agent: $0) } }
                                    }
                                }
                                Spacer(minLength: 4)
                                if store.session?.projectPath == project.path { Image(systemName: "checkmark").foregroundStyle(.green) }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(12).contentShape(Rectangle())
                        }.buttonStyle(.plain).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
                            .disabled(!project.available || store.choosingProject)
                            .accessibilityLabel("Track \(project.label)\(project.available ? "" : ", not on this Mac")")
                    }
                    if matches.isEmpty && !store.loadingProjects && store.projectListError == nil {
                        Text(search.isEmpty ? "No projects yet. Chat in a project with \(store.agentNames), then refresh." : "No matching projects.")
                            .font(.callout).foregroundStyle(.secondary).padding(.vertical, 20)
                    }
                }
            }
            Text("Projects come from the checked agents' saved lists. Choosing one colors your pet from that folder's chats only. Code questions need a Git repository.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.task { await store.refreshCodexProjects() }
    }
}
