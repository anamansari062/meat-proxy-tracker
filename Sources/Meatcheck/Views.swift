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
    @Environment(\.colorScheme) private var scheme

    private var headerTitle: String {
        switch store.selectedTab {
        case .projects: return "Projects"
        case .settings: return "Settings"
        case .setup: return "Welcome"
        default: return "Get color back"
        }
    }

    var body: some View {
        ZStack {
            WindowVibrancyBackground(material: .windowBackground)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                // Sleek transparent title bar aligned with macOS traffic lights
                HStack(spacing: 10) {
                    Spacer().frame(width: 68)
                    Text(headerTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if store.selectedTab == .settings {
                        Button { store.showSetup() } label: {
                            Label("Guide", systemImage: "book")
                        }
                        .buttonStyle(MeatGhostButtonStyle())
                    } else if store.selectedTab == .setup || store.selectedTab == .projects {
                        Button { store.showSettings() } label: {
                            Label("Settings", systemImage: "gearshape")
                        }
                        .buttonStyle(MeatGhostButtonStyle())
                    } else {
                        Button { store.showSettings() } label: {
                            Image(systemName: "gearshape")
                        }
                        .buttonStyle(MeatGhostButtonStyle())
                        .help("Settings")
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 38)

                Divider().opacity(scheme == .dark ? 0.35 : 0.5)

                Group {
                    if store.selectedTab == .projects { CodexProjectPickerView(store: store) }
                    else if store.selectedTab == .settings { SettingsView(store: store) }
                    else if store.selectedTab == .setup { SetupView(store: store) }
                    else { QuizView(store: store) }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(minWidth: MeatTheme.windowMinWidth, minHeight: MeatTheme.windowMinHeight)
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

/// Shared status rows: clean grouped cards for agents and project tracking.
struct SetupRows: View {
    @ObservedObject var store: AppStore
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(title: "Project", systemImage: "folder")
                MeatCard {
                    HStack(alignment: .center, spacing: 10) {
                        ZStack {
                            Circle()
                                .fill((store.session != nil ? Color.green : Color.secondary).opacity(0.16))
                                .frame(width: 28, height: 28)
                            Image(systemName: store.data.followLatestProject ? "sparkles" : "pin.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(store.session != nil ? Color.green : Color.secondary)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.session?.projectName ?? "Following latest project")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(projectDetail)
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .lineSpacing(1.5)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        Spacer(minLength: 8)
                        if store.data.followLatestProject {
                            Button("Pin…", action: store.chooseProject)
                                .buttonStyle(MeatSecondaryButtonStyle(compact: true))
                                .disabled(!store.canWrite)
                        } else {
                            Button("Follow latest") { store.setFollowLatestProject(true) }
                                .buttonStyle(MeatSecondaryButtonStyle(compact: true))
                                .disabled(!store.canWrite)
                        }
                    }
                }
            }
            AgentStatusList(store: store)
        }
    }

    private var projectDetail: String {
        if store.data.followLatestProject {
            return "Auto-follows the project you last chatted in with \(store.agentNames)."
        }
        return "Pinned. The pet stays on this folder until you follow your latest project again."
    }
}

/// Which coding agents were found on this Mac. Every one found is read automatically; there is nothing to connect.
struct AgentStatusList: View {
    @ObservedObject var store: AppStore
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(title: "Coding agents", systemImage: "terminal")
            MeatCard(padding: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(AgentKind.allCases.enumerated()), id: \.element.id) { index, agent in
                        let found = store.agentFound(agent)
                        HStack(alignment: .center, spacing: 10) {
                            Circle()
                                .fill(found ? Color.green : Color.secondary.opacity(0.35))
                                .frame(width: 8, height: 8)
                                .accessibilityLabel(found ? "found" : "not found")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(agent.title).font(.system(size: 13, weight: .medium))
                                Text(store.agentDetail(agent))
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                            Spacer(minLength: 6)
                            StatusPill(text: found ? "Ready" : "Not found", color: found ? Color(red: 0.28, green: 0.64, blue: 0.39) : .secondary)
                        }
                        .padding(.vertical, 6)
                        if index + 1 < AgentKind.allCases.count {
                            Divider().opacity(0.35)
                        }
                    }
                }
                Text("Typed messages from every agent found are merged by time. Files are read locally and never modified.")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
    }
}

struct AgentBadge: View {
    let agent: AgentKind
    var body: some View {
        Text(agent.title).font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7).padding(.vertical, 2.5)
            .background(Color.primary.opacity(0.07), in: Capsule())
    }
}

/// Welcome/setup, reachable from the pet and from Settings.
struct SetupView: View {
    @ObservedObject var store: AppStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                MeatCard(padding: 16) {
                    HStack(spacing: 14) {
                        BuddyFace(mood: store.petMood, juiceLevel: store.petJuiceLevel ?? 0.9)
                            .scaleEffect(0.76)
                            .frame(width: 64, height: 60)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Welcome to Meatcheck")
                                .font(.system(size: 17, weight: .bold))
                            Text("Your pet shows how involved you are across Codex, Claude Code, and Gemini CLI — green when you're reasoning, orange, then red on autopilot.")
                                .font(.system(size: 12.5)).foregroundStyle(.secondary).lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                SetupRows(store: store)
                Text("Click the pet anytime to see your color. Get color back asks three quick questions about your recent code.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }.padding(2)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var store: AppStore
    @State private var apiKeyDraft = ""
    @State private var apiKeyError: String?
    @Environment(\.colorScheme) private var scheme

    private let greenTint = Color(red: 0.28, green: 0.64, blue: 0.39)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let error = store.storageError {
                    MeatCard {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12.5)).foregroundStyle(.orange).textSelection(.enabled)
                    }
                }

                // Preferences card
                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel(title: "Tracking", systemImage: "slider.horizontal.3")
                    MeatCard(padding: 13) {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Color from this project's chats").font(.system(size: 13, weight: .medium))
                                Text("Read local transcripts to tint the pet.").font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Toggle("Color from this project's chats", isOn: Binding(get: { store.conversationEnabled }, set: store.setConversationEnabled))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .disabled(store.session == nil || !store.canWrite)
                        }

                        if let error = store.conversationError {
                            Text(error).font(.system(size: 12)).foregroundStyle(.orange).textSelection(.enabled)
                        }

                        Divider().opacity(0.35)

                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Keep pet on top").font(.system(size: 13, weight: .medium))
                                Text("Float above other windows across Spaces.").font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Toggle("Keep pet on top", isOn: Binding(get: { store.data.alwaysOnTop }, set: store.setPin))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }
                    }
                }

                // Get color back & BYOK card
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        SectionLabel(title: "Get color back", systemImage: "bolt.fill")
                        Spacer()
                        if store.usingOwnAPIKey {
                            StatusPill(text: "Your key", color: greenTint, systemImage: "key.fill")
                        }
                    }
                    MeatCard(padding: 14) {
                        if store.quizServiceAvailable {
                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Allow sending excerpts for tests").font(.system(size: 13, weight: .medium))
                                    Text("Up to 8 recent messages and 5 code excerpts, only when you start a test.")
                                        .font(.system(size: 11)).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 8)
                                Toggle("Allow sending excerpts for tests", isOn: Binding(get: { store.quizSharingAccepted }, set: store.setQuizSharing))
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                    .disabled(!store.canWrite)
                            }
                            Divider().opacity(0.35)
                        }

                        if let hint = store.ownAPIKeyHint {
                            HStack(spacing: 10) {
                                IconBadge(systemName: "key.fill", color: greenTint, size: 30)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Claude API key saved").font(.system(size: 13, weight: .medium))
                                    Text("\(hint) · macOS Keychain").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Remove") {
                                    apiKeyError = store.removeOwnAPIKey()
                                }
                                .buttonStyle(MeatSecondaryButtonStyle(compact: true))
                            }
                            Text("Sent only to Anthropic, straight from this Mac, when you start a test. Meatcheck has no servers and makes no other network calls.")
                                .font(.system(size: 11.5)).foregroundStyle(.secondary).lineSpacing(1.5)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("Get color back uses your own Claude API key. Your key stays in this Mac's Keychain and is sent only to Anthropic when you start a test. Meatcheck has no servers and makes no other network calls.")
                                .font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(1.5)
                                .fixedSize(horizontal: false, vertical: true)

                            HStack(spacing: 8) {
                                HStack(spacing: 7) {
                                    Image(systemName: "key")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                    SecureField("Claude API key (sk-ant-…)", text: $apiKeyDraft)
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 12.5))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.primary.opacity(scheme == .dark ? 0.06 : 0.05))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                                )

                                Button("Save key") {
                                    let error = store.saveOwnAPIKey(apiKeyDraft)
                                    apiKeyError = error
                                    if error == nil { apiKeyDraft = "" }
                                }
                                .buttonStyle(MeatPrimaryButtonStyle(tint: greenTint))
                                .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                            Text("Optional. Stored encrypted in macOS Keychain on this Mac and never sent to Meatcheck.")
                                .font(.system(size: 11)).foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if let apiKeyError {
                            Text(apiKeyError).font(.system(size: 12)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                SetupRows(store: store)

                Text("Local colors never leave your Mac. No screen recording, clipboard monitoring, or telemetry.")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }.padding(2)
        }
    }
}

struct CodexProjectPickerView: View {
    @ObservedObject var store: AppStore
    @State private var search = ""
    @Environment(\.colorScheme) private var scheme

    private var matches: [CodexProject] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.codexProjects.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Choose project").font(.system(size: 19, weight: .bold))
                    Text("Pin your pet to one folder, or follow your latest chat.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                if !store.data.followLatestProject {
                    Button {
                        store.setFollowLatestProject(true); store.onProjectChosen?()
                    } label: {
                        Label("Follow latest", systemImage: "sparkles")
                    }
                    .buttonStyle(MeatSecondaryButtonStyle(compact: true))
                }
                Button { Task { await store.refreshCodexProjects() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(MeatSecondaryButtonStyle(compact: true))
                .help("Refresh projects")
                .disabled(store.loadingProjects || store.choosingProject)
            }

            if store.codexProjects.count > 4 || !search.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    TextField("Search projects…", text: $search)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(scheme == .dark ? 0.06 : 0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
                )
            }

            if store.loadingProjects {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading projects…").font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
            }
            if let error = store.projectListError {
                MeatCard(padding: 11) {
                    Text(error).font(.system(size: 12)).foregroundStyle(.orange).textSelection(.enabled)
                }
            }

            ScrollView {
                LazyVStack(spacing: 7) {
                    ForEach(matches) { project in
                        ProjectRowButton(
                            project: project,
                            available: store.isProjectAvailable(project),
                            isCurrent: store.session?.projectPath == project.path,
                            showAgents: store.detectedAgents.count > 1,
                            disabled: !store.isProjectAvailable(project) || store.choosingProject
                        ) {
                            Task { await store.selectCodexProject(project) }
                        }
                    }
                    if matches.isEmpty && !store.loadingProjects && store.projectListError == nil {
                        MeatCard(padding: 18) {
                            Text(search.isEmpty ? "No projects yet. Chat in a project with \(store.agentNames), then refresh." : "No matching projects.")
                                .font(.system(size: 13)).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            Text("Choosing a project pins your pet to that folder until you switch back to following your latest chat. Code checks require a Git repository.")
                .font(.system(size: 11)).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task { await store.refreshCodexProjects() }
    }
}

private struct ProjectRowButton: View {
    let project: CodexProject
    let available: Bool
    let isCurrent: Bool
    let showAgents: Bool
    let disabled: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    private let greenTint = Color(red: 0.28, green: 0.64, blue: 0.39)

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isCurrent ? greenTint.opacity(0.16) : Color.primary.opacity(scheme == .dark ? 0.08 : 0.06))
                        .frame(width: 32, height: 32)
                    Image(systemName: available ? "folder.fill" : "icloud.slash")
                        .font(.system(size: 13.5))
                        .foregroundStyle(isCurrent ? greenTint : .secondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(project.label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(available ? .primary : .secondary)
                    if project.label != project.name {
                        Text((project.path as NSString).abbreviatingWithTildeInPath)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if project.folderCount > 1 {
                        Text("Tracks this workspace only.").font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                    if !available {
                        Text("Unavailable on this Mac").font(.system(size: 11)).foregroundStyle(.orange)
                    }
                    if showAgents {
                        HStack(spacing: 4) {
                            ForEach(project.agents.sorted()) { AgentBadge(agent: $0) }
                        }
                        .padding(.top, 1)
                    }
                }
                Spacer(minLength: 4)
                if isCurrent {
                    StatusPill(text: "Active", color: greenTint, systemImage: "checkmark")
                } else if hovering && available {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(isCurrent
                      ? greenTint.opacity(scheme == .dark ? 0.12 : 0.08)
                      : Color.primary.opacity(hovering && !disabled ? (scheme == .dark ? 0.08 : 0.06) : (scheme == .dark ? 0.045 : 0.03)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(isCurrent ? greenTint.opacity(0.45) : Color.primary.opacity(hovering && !disabled ? 0.13 : 0.07), lineWidth: isCurrent ? 1.1 : 0.75)
        )
        .disabled(disabled)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
        .accessibilityLabel("Track \(project.label)\(available ? "" : ", not on this Mac")")
    }
}
