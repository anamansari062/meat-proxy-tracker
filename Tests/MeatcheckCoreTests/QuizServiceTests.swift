import Foundation
import XCTest
@testable import MeatcheckCore

/// Serves canned responses and records the request, so no network or real service is used.
final class StubQuizProtocol: URLProtocol {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = Data()
    nonisolated(unsafe) static var lastRequest: URLRequest?
    nonisolated(unsafe) static var lastBody: Data?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lastRequest = request
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            Self.lastBody = data
        } else { Self.lastBody = request.httpBody }
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class QuizServiceTests: XCTestCase {
    let code = "def retry(attempts):\n    if attempts >= 3:\n        return False\n    return True\n"
    func context() -> AIQuizContext {
        AIQuizContext(session: WorkSession(projectPath: "/Users/someone/private/retry-service"), codeContext: "hash", messageIDs: ["one"],
                      chats: [QuizChatExcerpt(id: "one", text: "Why stop retries after three?")],
                      code: [QuizCodeExcerpt(path: "retry.py", text: code)], createdAt: Date())
    }
    func quizBody(model: String = "claude-opus-5-5", insufficient: Bool = false) throws -> Data {
        let questions: [[String: Any]] = (1...3).map { n in
            ["prompt": "Question \(n): what happens after three attempts?", "source_path": "retry.py", "source_excerpt": "if attempts >= 3:\n        return False",
             "options": ["Retries stop.", "Retries continue.", "The count resets.", "It raises."], "correct_index": 0,
             "explanation": "The guard returns False once attempts reach three."]
        }
        return try JSONSerialization.data(withJSONObject: ["topic": "Retry limit", "insufficient_context": insufficient, "questions": insufficient ? [] : questions, "model": model])
    }

    func directService(apiKey: String = "sk-ant-api03-test-key-1234567890", endpoint: URL = DirectAnthropicQuizService.defaultEndpoint) -> DirectAnthropicQuizService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubQuizProtocol.self]
        return DirectAnthropicQuizService(apiKey: apiKey, endpoint: endpoint, session: URLSession(configuration: configuration))
    }

    func anthropicEnvelope(quizJSON: Data, model: String = "claude-sonnet-5-5", stopReason: String = "end_turn") throws -> Data {
        let jsonString = String(decoding: quizJSON, as: UTF8.self)
        let envelope: [String: Any] = [
            "model": model,
            "stop_reason": stopReason,
            "content": [
                ["type": "thinking", "thinking": "Checking code excerpts..."],
                ["type": "text", "text": jsonString],
            ],
        ]
        return try JSONSerialization.data(withJSONObject: envelope)
    }

    func testDirectAnthropicServiceCallsAnthropicDirectlyAndValidatesLocally() async throws {
        StubQuizProtocol.status = 200
        StubQuizProtocol.body = try anthropicEnvelope(quizJSON: try quizBody(model: "claude-sonnet-5-5"))
        let quiz = try await directService().generate(context: context())
        XCTAssertEqual(quiz.questions.count, 3)
        XCTAssertEqual(quiz.model, "claude-sonnet-5-5")

        let request = try XCTUnwrap(StubQuizProtocol.lastRequest)
        XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "sk-ant-api03-test-key-1234567890")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(StubQuizProtocol.lastBody)) as? [String: Any])
        XCTAssertEqual(sent["model"] as? String, "claude-sonnet-5-5")
        XCTAssertFalse(String(decoding: StubQuizProtocol.lastBody!, as: UTF8.self).contains("/Users/someone"))
    }

    func testDirectAnthropicServiceHandlesErrorsAndRefusesInsecureHTTP() async throws {
        StubQuizProtocol.status = 401; StubQuizProtocol.body = Data("{}".utf8)
        do { _ = try await directService().generate(context: context()); XCTFail("Expected invalidAPIKey") }
        catch AIQuizError.invalidAPIKey {}

        for status in [429, 503, 529] {
            StubQuizProtocol.status = status; StubQuizProtocol.body = Data("{}".utf8)
            do { _ = try await directService().generate(context: context()); XCTFail("Expected busy for \(status)") }
            catch AIQuizError.busy {}
        }
        StubQuizProtocol.status = 400; StubQuizProtocol.body = Data("{}".utf8)
        do { _ = try await directService().generate(context: context()); XCTFail("Expected context error for 400") }
        catch AIQuizError.context {}
        StubQuizProtocol.status = 500; StubQuizProtocol.body = Data("{}".utf8)
        do { _ = try await directService().generate(context: context()); XCTFail("Expected interrupted for 500") }
        catch AIQuizError.interrupted {}

        StubQuizProtocol.status = 200
        StubQuizProtocol.body = try anthropicEnvelope(quizJSON: try quizBody(), stopReason: "refusal")
        do { _ = try await directService().generate(context: context()); XCTFail("Expected context error on refusal") }
        catch AIQuizError.context {}

        StubQuizProtocol.status = 200
        StubQuizProtocol.body = try anthropicEnvelope(quizJSON: try quizBody(insufficient: true))
        do { _ = try await directService().generate(context: context()); XCTFail("Expected context error on insufficient") }
        catch AIQuizError.context {}

        do {
            _ = try await directService(endpoint: URL(string: "http://api.anthropic.com/v1/messages")!).generate(context: context())
            XCTFail("Must never send user API key over plain HTTP")
        } catch AIQuizError.connection {}
    }

    func testAnthropicAPIKeyValidationAndMemoryStore() throws {
        XCTAssertThrowsError(try AnthropicAPIKey.normalize("   "))
        XCTAssertThrowsError(try AnthropicAPIKey.normalize("sk-openai-12345678901234567890"))
        XCTAssertThrowsError(try AnthropicAPIKey.normalize("sk-ant-short"))
        XCTAssertThrowsError(try AnthropicAPIKey.normalize("sk-ant-api03-has space-123456"))

        let key = try AnthropicAPIKey.normalize("  sk-ant-api03-validkey1234567890  ")
        XCTAssertEqual(key, "sk-ant-api03-validkey1234567890")
        XCTAssertEqual(AnthropicAPIKey.mask(key), "sk-ant-…7890")
        XCTAssertFalse(AnthropicAPIKey.mask(key).contains("validkey"))

        let store = MemoryAPIKeyStore()
        XCTAssertNil(store.load())
        try store.save(key)
        XCTAssertEqual(store.load(), key)
        try store.delete()
        XCTAssertNil(store.load())
    }

    func testReturnedQuestionsAreStillGroundedLocally() async throws {
        var object = try JSONSerialization.jsonObject(with: quizBody()) as! [String: Any]
        var questions = object["questions"] as! [[String: Any]]
        questions[0]["source_excerpt"] = "code the service invented"; object["questions"] = questions
        StubQuizProtocol.status = 200; StubQuizProtocol.body = try anthropicEnvelope(quizJSON: JSONSerialization.data(withJSONObject: object))
        do { _ = try await directService().generate(context: context()); XCTFail("Ungrounded question accepted") }
        catch AIQuizError.invalidQuestions {}
    }

    /// Contract with `proxy/`: the largest request the app can build is exactly the shared fixture the proxy tests accept.
    /// Regenerate with MEATCHECK_WRITE_CONTRACT=1 swift test --filter testMaximumRequestMatchesProxyContract.
    func testMaximumRequestMatchesProxyContract() throws {
        let chats = (1...8).map { QuizChatExcerpt(id: "\($0)", text: String(String(repeating: "Why does retry \($0) stop early? ", count: 40).prefix(900))) }
        let code = (1...5).map { QuizCodeExcerpt(path: "src/module\($0)/retry.py", text: String(String(repeating: "if attempts >= 3:\n    return False\n", count: 80).prefix(2400))) }
        let session = WorkSession(projectPath: "/Users/someone/" + String(repeating: "very-long-project-name-", count: 12))
        let prompt = AIQuizContext(session: session, codeContext: "h", messageIDs: [], chats: chats, code: code, createdAt: Date()).prompt
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../proxy/test/fixtures/app-request.json").standardizedFileURL
        if ProcessInfo.processInfo.environment["MEATCHECK_WRITE_CONTRACT"] == "1" { try Data((prompt + "\n").utf8).write(to: fixture) }
        XCTAssertEqual(try String(contentsOf: fixture, encoding: .utf8).trimmingCharacters(in: .newlines), prompt,
                       "The app's request shape changed; update proxy/src/quiz.ts and regenerate the fixture")
    }

    func testConsentFromTheOldChatGPTFlowIsNotCarriedOver() throws {
        let old = try JSONDecoder().decode(AppData.self, from: Data(#"{"planWelcomeShown": true}"#.utf8))
        XCTAssertFalse(old.quizSharingAccepted)
        var data = AppData(); data.quizSharingAccepted = true
        XCTAssertTrue(try JSONDecoder().decode(AppData.self, from: JSONEncoder().encode(data)).quizSharingAccepted)
    }
}
