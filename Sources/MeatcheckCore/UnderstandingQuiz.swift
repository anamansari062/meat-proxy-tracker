import Foundation
import CryptoKit

public struct QuizChoice: Identifiable {
    public let id: UUID
    public let text: String
}
public struct QuizFeedback: Identifiable {
    public let id: UUID
    public let correct: Bool
    public let explanation: String
}
public struct QuizQuestion: Identifiable {
    public let id = UUID()
    public let prompt: String
    public let path: String
    public let excerpt: String
    public let choices: [QuizChoice]
    private let correctID: UUID
    private let explanation: String
    init(prompt: String, path: String, excerpt: String, correct: String, alternatives: [String], explanation: String) {
        self.prompt = prompt; self.path = path; self.excerpt = excerpt; self.explanation = explanation
        let right = QuizChoice(id: UUID(), text: correct); correctID = right.id
        choices = ([right] + alternatives.map { QuizChoice(id: UUID(), text: $0) }).shuffled()
    }
    fileprivate func grade(_ choice: UUID?) -> QuizFeedback {
        QuizFeedback(id: id, correct: choice == correctID, explanation: explanation)
    }
}
public struct QuizOutcome {
    public let feedback: [QuizFeedback]
    public var score: Int { feedback.filter(\.correct).count }
    public var passed: Bool { feedback.count == 3 && score == 3 }
}
public struct UnderstandingQuiz: Identifiable {
    public let id = UUID()
    public let projectPath: String
    public let sessionID: UUID
    public let context: String
    public let messageIDs: Set<String>
    public let questions: [QuizQuestion]
    public let createdAt: Date
    public let topic: String?
    public let model: String?
    public init(projectPath: String, sessionID: UUID, context: String, messageIDs: Set<String>, questions: [QuizQuestion], createdAt: Date, topic: String? = nil, model: String? = nil) {
        self.projectPath = projectPath; self.sessionID = sessionID; self.context = context; self.messageIDs = messageIDs
        self.questions = questions; self.createdAt = createdAt; self.topic = topic; self.model = model
    }
    public func grade(_ answers: [UUID: UUID]) -> QuizOutcome? {
        guard questions.count == 3, answers.count == 3,
              questions.allSatisfy({ q in q.choices.contains { $0.id == answers[q.id] } }) else { return nil }
        return QuizOutcome(feedback: questions.map { $0.grade(answers[$0.id]) })
    }
}
public struct QuizRecord: Codable, Identifiable {
    public let id: UUID
    public let sessionID: UUID
    public let projectPath: String
    public let context: String
    public let messageIDs: Set<String>
    public let score: Int
    public let total: Int
    public let completedAt: Date
    public var passed: Bool { score == 3 && total == 3 }
    public var expiresAt: Date { completedAt.addingTimeInterval(15 * 60) }
    public init(quiz: UnderstandingQuiz, outcome: QuizOutcome, messageIDs: Set<String>? = nil, at now: Date = Date()) {
        id = quiz.id; sessionID = quiz.sessionID; projectPath = ProjectScope.canonical(quiz.projectPath)
        context = quiz.context; self.messageIDs = messageIDs ?? quiz.messageIDs; score = outcome.score
        total = outcome.feedback.count; completedAt = now
    }
    public func isValid(sessionID: UUID, projectPath: String, context: String, report: ConversationReport, at now: Date = Date()) -> Bool {
        passed && self.sessionID == sessionID && self.projectPath == ProjectScope.canonical(projectPath) &&
        self.context == context && report.complete && report.messages.count >= 2 &&
        now >= completedAt && now < expiresAt && report.messages.filter { !messageIDs.contains($0.id) }.count < 3
    }
}

/// Bounded template questions from real changed Swift lines. No model, uploads, or generic trivia fallback.
public enum QuizBuilder {
    public static func readSources(projectPath: String, changes: [FileChange]) throws -> [FileChange] {
        let root = URL(fileURLWithPath: projectPath)
        var sources: [FileChange] = []
        for change in changes.filter({ $0.path.hasSuffix(".swift") }).prefix(50) {
            let file = root.appendingPathComponent(change.path)
            guard ProjectScope.contains(file.path, project: projectPath),
                  (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil else { continue }
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            let bytes = try handle.read(upToCount: 131073) ?? Data()
            guard bytes.count <= 131072, let text = String(data: bytes, encoding: .utf8) else { continue }
            sources.append(FileChange(path: change.path, patch: text, fingerprint: change.fingerprint))
        }
        return sources
    }
    // Remove comments and string contents while preserving line boundaries for source excerpts.
    private static func codeOnly(_ text: String) -> String {
        let chars = Array(text); var result = "", i = 0, depth = 0
        var string = false, triple = false, escaped = false, lineComment = false
        func isAt(_ offset: Int, _ value: Character) -> Bool { i + offset < chars.count && chars[i + offset] == value }
        while i < chars.count {
            let c = chars[i]
            if lineComment {
                if c == "\n" { lineComment = false; result.append(c) } else { result.append(" ") }
            } else if depth > 0 {
                if c == "/" && isAt(1, "*") { depth += 1; result += "  "; i += 1 }
                else if c == "*" && isAt(1, "/") { depth -= 1; result += "  "; i += 1 }
                else { result.append(c == "\n" ? c : " ") }
            } else if string {
                if triple && c == "\"" && isAt(1, "\"") && isAt(2, "\"") { string = false; triple = false; result += "   "; i += 2 }
                else if !triple && !escaped && c == "\"" { string = false; result.append(" ") }
                else { result.append(c == "\n" ? c : " "); if !triple { if escaped { escaped = false } else if c == "\\" { escaped = true } } }
            } else if c == "/" && isAt(1, "/") { lineComment = true; result += "  "; i += 1 }
            else if c == "/" && isAt(1, "*") { depth = 1; result += "  "; i += 1 }
            else if c == "\"" {
                string = true; triple = isAt(1, "\"") && isAt(2, "\"")
                if triple { result += "   "; i += 2 } else { result.append(" ") }
            } else { result.append(c) }
            i += 1
        }
        return result
    }
    public static func context(changes: [FileChange], totalCount: Int) -> String {
        let value = String(totalCount) + "\n" + changes.sorted { $0.path < $1.path }.map { $0.path + ":" + $0.fingerprint }.joined(separator: "\n")
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    public static func build(changes: [FileChange], sources: [FileChange]? = nil, totalCount: Int, session: WorkSession, report: ConversationReport, at now: Date = Date()) -> UnderstandingQuiz? {
        guard report.complete, [.cruise, .passenger].contains(report.mood), totalCount <= 200 else { return nil }
        var bank: [String: [QuizQuestion]] = [:]
        func groups(_ pattern: String, _ line: String) -> [String]? {
            guard let expression = try? NSRegularExpression(pattern: pattern), let match = expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
            return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: line).map { String(line[$0]) } }
        }
        for change in sources ?? changes where change.path.hasSuffix(".swift") && !change.truncated {
            let lower = change.path.lowercased()
            guard !lower.contains("test"), !lower.contains("quiz"), !lower.hasPrefix("scripts/") else { continue }
            guard !change.patch.contains("#\"\"\""), !change.patch.contains("#/") else { continue }
            let original = change.patch.components(separatedBy: .newlines)
            let code = codeOnly(change.patch).components(separatedBy: .newlines)
            for (raw, sanitized) in zip(original, code) {
                guard !raw.hasPrefix("-"), !raw.hasPrefix("+++"), !raw.hasPrefix("@@"), !raw.hasPrefix("diff "), !raw.hasPrefix("index ") else { continue }
                let line = String(sanitized.hasPrefix("+") || sanitized.hasPrefix(" ") ? sanitized.dropFirst() : sanitized[...]).trimmingCharacters(in: .whitespaces)
                let excerpt = String(raw.hasPrefix("+") || raw.hasPrefix(" ") ? raw.dropFirst() : raw[...]).trimmingCharacters(in: .whitespaces)
                guard line.count < 300, !line.hasPrefix("//"), !line.contains("/*"), !line.contains("\""), !line.contains("#") else { continue }
                if let values = groups(#"^guard\s+.+\s+else\s*\{\s*return\s+(\.[A-Za-z_][A-Za-z_0-9]*|true|false|nil|[0-9]+)\s*\}$"#, line) {
                    let result = values[0]
                    bank["guard", default: []].append(QuizQuestion(prompt: "If this guard's condition fails, what happens?", path: change.path, excerpt: excerpt,
                        correct: "The function exits immediately with \(result).", alternatives: ["Execution continues after the guard.", "The condition is retried until it succeeds.", "The return value from the previous call is reused."],
                        explanation: "A failed guard enters its else block. This block immediately returns \(result); later statements in this function do not run."))
                }
                if let values = groups(#"^if\s+([A-Za-z_][A-Za-z_0-9.]*)\s*>=\s*([0-9]+)\s*\{\s*return\b"#, line), let threshold = Int(values[1]), threshold > 0, threshold < 1_000_000 {
                    bank["boundary", default: []].append(QuizQuestion(prompt: "What is the smallest integer value of \(values[0]) that makes this >= condition true?", path: change.path, excerpt: excerpt,
                        correct: String(threshold), alternatives: [String(threshold - 1), String(threshold + 1), String(threshold + 2)],
                        explanation: "The >= operator includes equality. The boundary is \(threshold); \(threshold - 1) does not satisfy this comparison."))
                }
                if let values = groups(#"([A-Za-z_][A-Za-z_0-9.?!]*)\s*\?\?\s*(\.?[A-Za-z_][A-Za-z_0-9.]*)(?=\s*(?:[};,]|$))"#, line) {
                    bank["fallback", default: []].append(QuizQuestion(prompt: "When \(values[0]) is nil, what does the ?? expression do?", path: change.path, excerpt: excerpt,
                        correct: "Evaluates \(values[1]) and uses its result.", alternatives: ["Keeps the nil value and skips the right side.", "Automatically reuses the last non-nil value.", "Always crashes because the left side is nil."],
                        explanation: "Nil coalescing evaluates its right side only when the left optional is nil. Here the fallback is \(values[1])."))
                }
            }
        }
        guard let first = bank["guard"]?.randomElement(), let second = bank["boundary"]?.randomElement(), let third = bank["fallback"]?.randomElement() else { return nil }
        return UnderstandingQuiz(projectPath: session.projectPath, sessionID: session.id, context: context(changes: changes, totalCount: totalCount),
                                 messageIDs: Set(report.messages.map(\.id)), questions: [first, second, third].shuffled(), createdAt: now)
    }
}
