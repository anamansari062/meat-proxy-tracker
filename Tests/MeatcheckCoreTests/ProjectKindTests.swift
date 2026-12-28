import Foundation
import XCTest
@testable import MeatcheckCore

final class ProjectKindTests: XCTestCase {
    func testFullStackAppWithDeployAndAuthIsProduction() {
        let paths = ["Dockerfile", "fly.toml", "src/api/users.ts", "src/auth/session.ts", "prisma/schema.prisma",
                     "prisma/migrations/001_init/migration.sql", ".github/workflows/ci.yml", "src/app/page.tsx", "test/users.test.ts"]
        let guess = ProjectKindDetector.detect(paths: paths, text: "Add the signup endpoint")
        XCTAssertEqual(guess.kind, .production)
        XCTAssertTrue(guess.signals.contains("a Dockerfile"))
        XCTAssertTrue(guess.reason.hasPrefix("Found "))
    }

    func testNotebooksAndExperimentsAreResearch() {
        let paths = ["notebooks/explore.ipynb", "experiments/train.py", "data/raw/train.csv", "paper/main.tex", "README.md"]
        let guess = ProjectKindDetector.detect(paths: paths, text: "Compare the baseline accuracy after the ablation")
        XCTAssertEqual(guess.kind, .research)
    }

    func testResearchCanBeDetectedFromChatAndCodeAlone() {
        let text = "import torch\nimport numpy as np\nRun the experiment on the new dataset and report accuracy against the baseline"
        XCTAssertEqual(ProjectKindDetector.detect(paths: ["train.py"], text: text).kind, .research)
    }

    func testSmallAppDefaultsToQuickApp() {
        let paths = ["index.html", "app.js", "style.css"]
        let guess = ProjectKindDetector.detect(paths: paths, text: "make a quick todo app with dark mode")
        XCTAssertEqual(guess.kind, .prototype)
        XCTAssertFalse(guess.signals.isEmpty)
    }

    func testChatMentionsAloneDoNotMakeAToyAppProduction() {
        // "deploy" and "security" in chat aren't enough without production files.
        let guess = ProjectKindDetector.detect(paths: ["main.py"], text: "can I deploy this? also any security issues?")
        XCTAssertEqual(guess.kind, .prototype)
    }

    func testPromptCarriesKindAndInstructionsFocusOnIt() {
        let context = AIQuizContext(session: WorkSession(projectPath: "/p"), codeContext: "h", messageIDs: [],
                                    chats: [QuizChatExcerpt(id: "1", text: "hi")], code: [QuizCodeExcerpt(path: "a.ts", text: "let a = 1")],
                                    createdAt: Date(), kind: .production)
        XCTAssertTrue(context.prompt.contains(#""project_kind":"production""#))
        XCTAssertEqual(context.selecting(chats: ["1"], paths: ["a.ts"]).kind, .production)
        XCTAssertEqual(context.with(kind: .research).kind, .research)

        let production = AIQuizOutput.instructions(for: .production)
        XCTAssertTrue(production.hasPrefix(AIQuizOutput.instructions))
        XCTAssertTrue(production.contains("security"))
        XCTAssertTrue(production.contains("scalability"))
        XCTAssertTrue(AIQuizOutput.instructions(for: .research).contains("reproducibility"))
        XCTAssertTrue(AIQuizOutput.instructions(for: .prototype).contains("main features"))
        // Focus never loosens grounding.
        for kind in ProjectKind.allCases {
            XCTAssertTrue(AIQuizOutput.instructions(for: kind).contains("must still be supported by the supplied code"))
        }
    }

    func testBuilderUsesOverrideButKeepsTheGuess() throws {
        let session = WorkSession(projectPath: "/Users/someone/Documents/app")
        let report = ConversationReport(messages: [ConversationMessage(id: "1", date: Date(), thread: "t", text: "Add the experiment runner"),
                                                   ConversationMessage(id: "2", date: Date(), thread: "t", text: "Use the new dataset baseline")])
        let transcript = TranscriptCodeSnapshot(excerpts: [QuizCodeExcerpt(path: "notebooks/run.ipynb", text: "import numpy as np\nresults = run_experiment(dataset)\n")],
                                                codeContext: "transcript:x")
        let detected = try AIQuizContextBuilder.build(session: session, report: report, transcript: transcript)
        XCTAssertEqual(detected.kind, .research)
        XCTAssertEqual(detected.guess?.kind, .research)
        let chosen = try AIQuizContextBuilder.build(session: session, report: report, transcript: transcript, kind: .production)
        XCTAssertEqual(chosen.kind, .production)
        XCTAssertEqual(chosen.guess?.kind, .research)
    }

    func testChosenKindsPersistAndUnknownValuesAreDropped() throws {
        var data = AppData()
        data.projectKinds = ["/a": .research]
        let encoded = try JSONEncoder().encode(data)
        XCTAssertEqual(try JSONDecoder().decode(AppData.self, from: encoded).projectKinds, ["/a": .research])

        let future = #"{"schemaVersion":1,"projectKinds":{"/a":"production","/b":"game"}}"#
        XCTAssertEqual(try JSONDecoder().decode(AppData.self, from: Data(future.utf8)).projectKinds, ["/a": .production])
        XCTAssertEqual(try JSONDecoder().decode(AppData.self, from: Data(#"{"schemaVersion":1}"#.utf8)).projectKinds, [:])
    }
}
