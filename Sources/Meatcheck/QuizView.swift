import SwiftUI
import MeatcheckCore

/// The recovery action has one destination: permission when needed, then the test.
struct QuizView: View {
    @ObservedObject var store: AppStore
    @State private var answers: [UUID: UUID] = [:]
    @State private var questionIndex = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Get color back").font(.title2.weight(.semibold))
                if store.demoJuice != nil {
                    Text("Exit the preview to take a real test.").foregroundStyle(.secondary)
                    Button("Exit preview") { store.endPreview(); startTest() }
                } else if store.session == nil {
                    Text("Choose a project first.").foregroundStyle(.secondary)
                    Button("Choose project…", action: store.chooseProject)
                } else if !store.sourcesConnected || !store.conversationEnabled {
                    Text(store.sourcesConnected ? "Turn on chat coloring for this project" : "Connect your agents first").font(.headline)
                    Text("The test is based on this project's recent \(store.agentNames) chats, read on this Mac.")
                        .font(.callout).foregroundStyle(.secondary)
                    if let issue = store.codexSetupIssue, store.selectedAgents.contains(.codex) { Text(issue).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
                    if !store.sourcesConnected {
                        Button(store.selectedAgents == [.codex] ? "Connect Codex" : "Connect agents", action: store.connectAgents).buttonStyle(.borderedProminent)
                    } else {
                        Button("Allow local chat analysis") { store.setConversationEnabled(true); startTest() }
                            .buttonStyle(.borderedProminent)
                    }
                } else if let outcome = store.quizOutcome {
                    result(outcome)
                } else if store.activeRecovery != nil {
                    passed
                } else if let quiz = store.quiz {
                    question(quiz)
                } else if store.startingRecoveryTest || store.preparingQuiz || store.generatingQuiz {
                    ProgressView("Making your test…").controlSize(.small)
                    if store.generatingQuiz { Button("Cancel", action: store.cancelQuizGeneration).buttonStyle(.link) }
                } else if !store.needsCodeCheck {
                    Text(store.petMessage).foregroundStyle(.secondary)
                    if store.conversationError != nil { Button("Reconnect", action: store.connectAgents) }
                } else if !store.quizServiceAvailable {
                    Text(AIQuizError.notConfigured.localizedDescription).foregroundStyle(.secondary)
                } else if !store.quizSharingAccepted {
                    permission
                } else if let error = store.quizError {
                    Text(error).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    Button("Try again", action: startTest).disabled(!store.canStartQuiz)
                } else if store.quizCooldown > 0 {
                    Text("Take a moment to review, then try again.").foregroundStyle(.secondary)
                } else {
                    Text("Three quick questions about your code. Get them all right to refill green.")
                        .foregroundStyle(.secondary)
                    Button("Start test", action: startTest).buttonStyle(.borderedProminent)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(2)
        }
        .task { await store.startRecoveryTest() }
        .onChange(of: store.quiz?.id) { _ in answers = [:]; questionIndex = 0 }
        .onChange(of: store.session?.id) { _ in startTest() }
        .onChange(of: store.data.codexDirectory) { _ in startTest() }
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "lock.shield").font(.system(size: 28)).foregroundStyle(.secondary)
            Text("Send excerpts to make your test?").font(.headline)
            Text("To write three questions, Meatcheck sends up to 8 of your recent messages and 5 short excerpts of changed code from this project to Meatcheck's question service, which uses Claude by Anthropic. Common credential formats are removed first. Nothing else leaves your Mac, and no account is needed.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Allow and start test") { store.setQuizSharing(true); startTest() }.buttonStyle(.borderedProminent).tint(.primary)
                .disabled(!store.canWrite)
            Text("You can turn this off in Settings. Local color tracking never sends anything.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func question(_ quiz: UnderstandingQuiz) -> some View {
        let question = quiz.questions[min(questionIndex, quiz.questions.count - 1)]
        VStack(alignment: .leading, spacing: 14) {
            Text("Question \(questionIndex + 1) of \(quiz.questions.count)").font(.caption).foregroundStyle(.secondary)
            Text(question.prompt).font(.headline).fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("See code") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(question.path).font(.caption).foregroundStyle(.secondary)
                    ScrollView(.horizontal) { Text(question.excerpt).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).padding(8) }
                }.padding(.top, 6)
            }.font(.callout)
            ForEach(question.choices) { choice in
                Button { answers[question.id] = choice.id } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: answers[question.id] == choice.id ? "largecircle.fill.circle" : "circle")
                        Text(choice.text).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(12).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .background(answers[question.id] == choice.id ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
                    .disabled(store.gradingQuiz)
                    .accessibilityValue(answers[question.id] == choice.id ? "Selected" : "")
            }
            HStack {
                if questionIndex > 0 { Button("Back") { questionIndex -= 1 }.disabled(store.gradingQuiz) }
                Spacer()
                if questionIndex + 1 < quiz.questions.count {
                    Button("Next") { questionIndex += 1 }.buttonStyle(.borderedProminent).disabled(answers[question.id] == nil)
                } else {
                    Button(store.gradingQuiz ? "Checking…" : "Check answers") { Task { await store.submitQuiz(answers) } }
                        .buttonStyle(.borderedProminent).disabled(answers.count != quiz.questions.count || store.gradingQuiz)
                }
            }
            if let error = store.quizError { Text(error).font(.callout).foregroundStyle(.orange) }
            Text("AI questions can be mistaken. Check the code if something seems off.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func result(_ outcome: QuizOutcome) -> some View {
        if outcome.passed && store.activeRecovery != nil {
            passed
        } else {
            Text(outcome.passed ? "Time for a fresh check" : "A little more understanding first").font(.headline)
            Text(outcome.passed ? "Your code or conversation has changed since that test." : "Get all three right to bring your color back.")
                .font(.callout).foregroundStyle(.secondary)
            if !outcome.passed {
                DisclosureGroup("Review answers") {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(outcome.feedback) { feedback in
                            if let question = store.quiz?.questions.first(where: { $0.id == feedback.id }) {
                                Text(question.prompt).font(.callout.weight(.medium))
                            }
                            Label(feedback.correct ? "Correct" : "Needs another look", systemImage: feedback.correct ? "checkmark.circle" : "arrow.uturn.backward")
                                .font(.caption).foregroundStyle(feedback.correct ? .green : .orange)
                            Text(feedback.explanation).font(.callout).foregroundStyle(.secondary)
                        }
                    }.padding(.top, 10)
                }
            }
            Button(store.quizCooldown > 0 ? "Try again shortly" : "Try again") { Task { await store.retryRecoveryTest() } }
                .buttonStyle(.borderedProminent).disabled(store.quizCooldown > 0 || !store.canStartQuiz)
        }
    }

    private var passed: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 32)).foregroundStyle(.green)
            Text("Your color is back").font(.headline)
            Text("Keep thinking it through. The refill lasts up to 15 minutes and ends sooner when the code or conversation changes.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if store.paused { Button("Resume tracking", action: store.resume).buttonStyle(.borderedProminent) }
        }
    }

    private func startTest() { Task { await store.startRecoveryTest() } }
}
