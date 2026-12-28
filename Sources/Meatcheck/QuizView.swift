import SwiftUI
import MeatcheckCore

/// The recovery action has one destination: permission when needed, then the test.
struct QuizView: View {
    @ObservedObject var store: AppStore
    /// Inside the pet's popover: no window title or scroll view, since the popover already shows the project and color.
    var compact = false
    @State private var answers: [UUID: UUID] = [:]
    @State private var questionIndex = 0
    @State private var showCode = false

    private let greenTint = Color(red: 0.28, green: 0.64, blue: 0.39)

    var body: some View {
        if compact {
            content.fixedSize(horizontal: false, vertical: true)
        } else {
            ScrollView { content }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 18) {
            if compact { compactHeader } else { header }
            if store.demoJuice != nil {
                MeatCard {
                    IconBadge(systemName: "eye", color: .orange)
                    Text("Preview mode is active").font(.system(size: 15, weight: .semibold))
                    Text("Exit the color preview to take a real test on your current project.")
                        .font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(2)
                    Button("Exit preview") { store.endPreview(); startTest() }
                        .buttonStyle(MeatPrimaryButtonStyle())
                        .padding(.top, 4)
                }
            } else if store.session == nil {
                MeatCard {
                    IconBadge(systemName: "folder", color: .secondary)
                    Text("No project selected").font(.system(size: 15, weight: .semibold))
                    Text(store.petMessage)
                        .font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(2)
                    Button("Choose project…", action: store.chooseProject)
                        .buttonStyle(MeatPrimaryButtonStyle())
                        .padding(.top, 4)
                }
            } else if !store.sourcesConnected {
                MeatCard {
                    IconBadge(systemName: "bubble.left.and.bubble.right", color: .secondary)
                    Text("No agent chats yet").font(.system(size: 15, weight: .semibold))
                    Text("The test is based on this project's recent \(store.agentNames) chats, read locally on this Mac. Chat in this project first.")
                        .font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(2)
                }
            } else if !store.conversationEnabled {
                MeatCard {
                    IconBadge(systemName: "sparkles", color: .accentColor)
                    Text("Turn on chat coloring for this project").font(.system(size: 15, weight: .semibold))
                    Text("The test uses this project's recent \(store.agentNames) chats, read locally on this Mac.")
                        .font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(2)
                    Button("Allow local chat analysis") { store.setConversationEnabled(true); startTest() }
                        .buttonStyle(MeatPrimaryButtonStyle())
                        .padding(.top, 4)
                }
            } else if let outcome = store.quizOutcome {
                result(outcome)
            } else if store.activeRecovery != nil {
                passed
            } else if let quiz = store.quiz {
                question(quiz)
            } else if store.startingRecoveryTest || store.preparingQuiz || store.generatingQuiz {
                loadingCard
            } else if !store.needsCodeCheck {
                MeatCard {
                    IconBadge(systemName: "checkmark.circle", color: greenTint)
                    Text(store.juiceTitle).font(.system(size: 15, weight: .semibold))
                    Text(store.petMessage)
                        .font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(2)
                    if store.conversationError != nil {
                        Button("Retry", action: store.reconnectAgents)
                            .buttonStyle(MeatSecondaryButtonStyle())
                            .padding(.top, 4)
                    }
                }
            } else if !store.quizServiceAvailable {
                MeatCard {
                    IconBadge(systemName: "key.fill", color: .accentColor)
                    Text("Add a Claude API key").font(.system(size: 15, weight: .semibold))
                    Text(AIQuizError.notConfigured.localizedDescription)
                        .font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { store.showSettings() } label: {
                        Label("Add your Claude API key…", systemImage: "key.fill")
                    }
                    .buttonStyle(MeatPrimaryButtonStyle())
                    .padding(.top, 4)
                    Text("Meatcheck has no servers and makes no other network calls.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if !store.quizSharingAccepted {
                permission
            } else if let error = store.quizError {
                errorCard(error)
            } else if store.quizCooldown > 0 {
                MeatCard {
                    IconBadge(systemName: "hourglass", color: .orange)
                    Text("Short review pause").font(.system(size: 15, weight: .semibold))
                    Text("Take a moment to review the code, then try again.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
            } else {
                MeatCard {
                    IconBadge(systemName: "bolt.fill", color: greenTint)
                    Text("Ready for a quick check?").font(.system(size: 15, weight: .semibold))
                    Text("Three quick questions about your recent code. Get all three right to refill green.")
                        .font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(2)
                    Button { startTest() } label: {
                        Label("Start test", systemImage: "play.fill")
                    }
                    .buttonStyle(MeatPrimaryButtonStyle(tint: greenTint))
                    .padding(.top, 4)
                    Text("Uses your Claude API key, sent straight from this Mac to Anthropic.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(2)
        .task { await store.startRecoveryTest() }
        .onChange(of: store.quiz?.id) { _ in answers = [:]; questionIndex = 0; showCode = false }
        .onChange(of: questionIndex) { _ in showCode = false }
        .onChange(of: store.session?.id) { _ in startTest() }
        .onChange(of: store.data.codexDirectory) { _ in startTest() }
    }

    private var compactHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            ProjectKindMenu(store: store)
            Spacer(minLength: 0)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Get color back")
                    .font(.system(size: 20, weight: .bold))
                if let project = store.session?.projectName {
                    Text(project)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    ProjectKindMenu(store: store)
                        .padding(.top, 4)
                }
            }
            Spacer()
            if store.usingOwnAPIKey {
                StatusPill(text: "Your key", color: greenTint, systemImage: "key.fill")
            }
        }
    }

    private var loadingCard: some View {
        MeatCard(padding: 20) {
            HStack(spacing: 12) {
                ProgressView().controlSize(.regular)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Making your test…").font(.system(size: 14, weight: .semibold))
                    Text(store.projectKind.map { "Writing 3 questions on \($0.focusSummary.lowercased()), grounded in your recent changes." }
                         ?? "Writing 3 questions grounded in your recent changes.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            if store.generatingQuiz {
                Button("Cancel", action: store.cancelQuizGeneration)
                    .buttonStyle(MeatSecondaryButtonStyle(compact: true))
                    .padding(.top, 4)
            }
        }
    }

    private func errorCard(_ error: String) -> some View {
        MeatCard {
            IconBadge(systemName: store.quizKeyRejected ? "key.slash" : "exclamationmark.triangle", color: .orange)
            Text(store.quizKeyRejected ? "API key issue" : "Couldn't make the test")
                .font(.system(size: 15, weight: .semibold))
            Text(error)
                .font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if store.quizKeyRejected {
                    Button { store.showSettings() } label: {
                        Label("Update API key in Settings…", systemImage: "key.fill")
                    }
                    .buttonStyle(MeatPrimaryButtonStyle())
                } else {
                    Button("Try again", action: startTest)
                        .buttonStyle(MeatPrimaryButtonStyle())
                        .disabled(!store.canStartQuiz)
                }
            }
            .padding(.top, 4)
        }
    }

    private var permission: some View {
        MeatCard(padding: 18) {
            IconBadge(systemName: "lock.shield", color: .accentColor, size: 42)
            Text("Send excerpts to make your test?").font(.system(size: 16, weight: .semibold))
            Text("To write three questions, Meatcheck sends up to 8 recent messages and 5 short excerpts of changed code from this project directly to Anthropic, using your Claude API key. Common credential formats are removed first. Nothing goes to Meatcheck; it has no servers.")
                .font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                Button { store.setQuizSharing(true); startTest() } label: {
                    Label("Allow and start test", systemImage: "checkmark.shield")
                }
                .buttonStyle(MeatPrimaryButtonStyle(tint: greenTint, fullWidth: true))
                .disabled(!store.canWrite)
            }
            .padding(.top, 4)
            Text("You can turn this off anytime in Settings. Local color tracking never sends anything.")
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func question(_ quiz: UnderstandingQuiz) -> some View {
        let clamped = min(questionIndex, quiz.questions.count - 1)
        let q = quiz.questions[clamped]
        let letters = ["A", "B", "C", "D"]

        VStack(alignment: .leading, spacing: 14) {
            // Step indicator pills
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(0..<quiz.questions.count, id: \.self) { index in
                        let answered = answers[quiz.questions[index].id] != nil
                        let active = index == clamped
                        Capsule()
                            .fill(active ? greenTint : (answered ? greenTint.opacity(0.45) : Color.primary.opacity(0.10)))
                            .frame(height: 4)
                    }
                }
                HStack {
                    Text("Question \(clamped + 1) of \(quiz.questions.count)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let topic = quiz.topic, !topic.isEmpty {
                        Text(topic)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }

            // Prompt & collapsible code well
            MeatCard(padding: 16) {
                Text(q.prompt)
                    .font(.system(size: 15, weight: .semibold))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                Button { withAnimation(.easeOut(duration: 0.16)) { showCode.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .rotationEffect(.degrees(showCode ? 90 : 0))
                        Image(systemName: "doc.text")
                            .font(.system(size: 11))
                        Text(showCode ? "Hide code" : "See code")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text(q.path)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)

                if showCode {
                    ScrollView(.horizontal) {
                        Text(q.excerpt)
                            .font(.system(size: 11.5, design: .monospaced))
                            .lineSpacing(2.5)
                            .textSelection(.enabled)
                            .padding(11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                    )
                }
            }

            // Interactive answer choices
            VStack(spacing: 8) {
                ForEach(Array(q.choices.enumerated()), id: \.element.id) { index, choice in
                    QuizChoiceRow(
                        letter: index < letters.count ? letters[index] : "•",
                        text: choice.text,
                        selected: answers[q.id] == choice.id,
                        disabled: store.gradingQuiz,
                        accent: greenTint
                    ) {
                        answers[q.id] = choice.id
                    }
                }
            }

            // Navigation row
            HStack {
                if clamped > 0 {
                    Button { questionIndex -= 1 } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .buttonStyle(MeatSecondaryButtonStyle())
                    .disabled(store.gradingQuiz)
                }
                Spacer()
                if clamped + 1 < quiz.questions.count {
                    Button { questionIndex += 1 } label: {
                        HStack(spacing: 5) {
                            Text("Next")
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                        }
                    }
                    .buttonStyle(MeatPrimaryButtonStyle(tint: greenTint))
                    .disabled(answers[q.id] == nil)
                } else {
                    Button { Task { await store.submitQuiz(answers) } } label: {
                        Label(store.gradingQuiz ? "Checking…" : "Check answers", systemImage: "checkmark")
                    }
                    .buttonStyle(MeatPrimaryButtonStyle(tint: greenTint))
                    .disabled(answers.count != quiz.questions.count || store.gradingQuiz)
                }
            }
            .padding(.top, 2)

            if let error = store.quizError {
                Text(error).font(.system(size: 12.5)).foregroundStyle(.orange)
            }
            Text("AI questions can be mistaken. Check the code if something seems off.")
                .font(.system(size: 11)).foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder private func result(_ outcome: QuizOutcome) -> some View {
        if outcome.passed && store.activeRecovery != nil {
            passed
        } else {
            MeatCard(padding: 18) {
                IconBadge(systemName: outcome.passed ? "arrow.triangle.2.circlepath" : "lightbulb", color: .orange, size: 42)
                Text(outcome.passed ? "Time for a fresh check" : "A little more understanding first")
                    .font(.system(size: 16, weight: .semibold))
                Text(outcome.passed
                     ? "Your code or conversation has changed since that test."
                     : "Get all three right to bring your color back.")
                    .font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(2)

                if !outcome.passed {
                    Divider().opacity(0.45).padding(.vertical, 2)
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(outcome.feedback) { feedback in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Image(systemName: feedback.correct ? "checkmark.circle.fill" : "xmark.circle.fill")
                                        .foregroundStyle(feedback.correct ? greenTint : .orange)
                                        .font(.system(size: 12))
                                    if let question = store.quiz?.questions.first(where: { $0.id == feedback.id }) {
                                        Text(question.prompt).font(.system(size: 12.5, weight: .semibold))
                                    }
                                }
                                Text(feedback.explanation)
                                    .font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(1.5)
                                    .padding(.leading, 18)
                            }
                        }
                    }
                }

                Button { Task { await store.retryRecoveryTest() } } label: {
                    Text(store.quizCooldown > 0 ? "Try again shortly" : "Try again")
                }
                .buttonStyle(MeatPrimaryButtonStyle(fullWidth: true))
                .disabled(store.quizCooldown > 0 || !store.canStartQuiz)
                .padding(.top, 4)
            }
        }
    }

    private var passed: some View {
        MeatCard(padding: 20) {
            IconBadge(systemName: "checkmark.seal.fill", color: greenTint, size: 46)
            Text("Your color is back").font(.system(size: 17, weight: .bold))
            Text("Keep thinking it through. The refill lasts up to 15 minutes and ends sooner when the code or conversation changes.")
                .font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            if store.paused {
                Button("Resume tracking", action: store.resume)
                    .buttonStyle(MeatPrimaryButtonStyle(tint: greenTint))
                    .padding(.top, 4)
            }
        }
    }

    private func startTest() { Task { await store.startRecoveryTest() } }
}

/// Shows what the questions focus on for this project and lets the person change the project kind.
private struct ProjectKindMenu: View {
    @ObservedObject var store: AppStore

    var body: some View {
        let kind = store.projectKind
        let guess = store.quizContext?.guess
        Menu {
            Section(guess.map { "Detected: \($0.kind.title). \($0.reason)." } ?? "Detected when the test is made") {
                Button { store.setProjectKind(nil) } label: {
                    if store.chosenProjectKind == nil { Label("Detect automatically", systemImage: "checkmark") }
                    else { Text("Detect automatically") }
                }
            }
            Section("Ask questions for a…") {
                ForEach(ProjectKind.allCases, id: \.self) { option in
                    Button { store.setProjectKind(option) } label: {
                        if store.chosenProjectKind == option { Label("\(option.title): \(option.focusSummary.lowercased())", systemImage: "checkmark") }
                        else { Text("\(option.title): \(option.focusSummary.lowercased())") }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: kind?.systemImage ?? "sparkle.magnifyingglass").font(.system(size: 10, weight: .semibold))
                Text(kind.map { "\($0.title) · \($0.focusSummary)" } ?? "Project type: detect automatically")
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .disabled(!store.canWrite)
        .help("Questions focus on what matters for this kind of project. Detected locally from file names and recent chats.")
    }
}

private struct QuizChoiceRow: View {
    let letter: String
    let text: String
    let selected: Bool
    let disabled: Bool
    let accent: Color
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 11) {
                Text(letter)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(selected ? .white : .secondary)
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(selected ? accent : Color.primary.opacity(scheme == .dark ? 0.10 : 0.08))
                    )
                Text(text)
                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                    .multilineTextAlignment(.leading)
                    .lineSpacing(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 2)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(accent)
                        .padding(.top, 3)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(selected
                      ? accent.opacity(scheme == .dark ? 0.16 : 0.11)
                      : Color.primary.opacity(hovering ? (scheme == .dark ? 0.08 : 0.055) : (scheme == .dark ? 0.045 : 0.03)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(selected ? accent.opacity(0.65) : Color.primary.opacity(hovering ? 0.14 : 0.08), lineWidth: selected ? 1.25 : 0.75)
        )
        .disabled(disabled)
        .animation(.easeOut(duration: 0.12), value: selected)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
        .accessibilityValue(selected ? "Selected" : "")
    }
}
