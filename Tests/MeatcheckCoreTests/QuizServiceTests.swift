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
    func service(token: String? = "app-token") -> HostedQuizService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubQuizProtocol.self]
        return HostedQuizService(configuration: QuizServiceConfiguration(endpoint: "https://quiz.example/v1/quiz", token: token)!, session: URLSession(configuration: configuration))
    }
    func quizBody(model: String = "claude-opus-5-5", insufficient: Bool = false) throws -> Data {
        let questions: [[String: Any]] = (1...3).map { n in
            ["prompt": "Question \(n): what happens after three attempts?", "source_path": "retry.py", "source_excerpt": "if attempts >= 3:\n        return False",
             "options": ["Retries stop.", "Retries continue.", "The count resets.", "It raises."], "correct_index": 0,
             "explanation": "The guard returns False once attempts reach three."]
        }
        return try JSONSerialization.data(withJSONObject: ["topic": "Retry limit", "insufficient_context": insufficient, "questions": insufficient ? [] : questions, "model": model])
    }

    func testSendsOnlyTheBoundedContextWithTheAppToken() async throws {
        StubQuizProtocol.status = 200; StubQuizProtocol.body = try quizBody()
        let quiz = try await service().generate(context: context())
        XCTAssertEqual(quiz.questions.count, 3); XCTAssertEqual(quiz.model, "claude-opus-5-5")
        let request = try XCTUnwrap(StubQuizProtocol.lastRequest)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer app-token")
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(StubQuizProtocol.lastBody)) as? [String: Any])
        XCTAssertEqual(Set(sent.keys), ["project", "user_messages", "code"], "The service rejects any other field")
        XCTAssertFalse(String(decoding: StubQuizProtocol.lastBody!, as: UTF8.self).contains("/Users/someone"), "Full paths never leave the Mac")
    }

    func testStatusCodesMapToClearErrors() async throws {
        func failure(_ status: Int, _ body: [String: Any] = [:]) async throws -> AIQuizError? {
            StubQuizProtocol.status = status; StubQuizProtocol.body = try JSONSerialization.data(withJSONObject: body)
            do { _ = try await service().generate(context: context()); return nil } catch let error as AIQuizError { return error }
        }
        for status in [429, 503] { guard case .busy? = try await failure(status) else { return XCTFail("\(status) should be busy") } }
        guard case .connection? = try await failure(401) else { return XCTFail("401") }
        guard case .context? = try await failure(400) else { return XCTFail("400") }
        guard case .context? = try await failure(422) else { return XCTFail("422") }
        guard case .invalidQuestions? = try await failure(502, ["error": "invalid_questions"]) else { return XCTFail("502 invalid") }
        guard case .interrupted? = try await failure(502, ["error": "incomplete"]) else { return XCTFail("502 incomplete") }
        StubQuizProtocol.status = 200; StubQuizProtocol.body = try quizBody(insufficient: true)
        do { _ = try await service().generate(context: context()); XCTFail("Insufficient context must not make a quiz") }
        catch AIQuizError.context(let message) { XCTAssertTrue(message.contains("enough recent code")) }
    }

    func testReturnedQuestionsAreStillGroundedLocally() async throws {
        var object = try JSONSerialization.jsonObject(with: quizBody()) as! [String: Any]
        var questions = object["questions"] as! [[String: Any]]
        questions[0]["source_excerpt"] = "code the service invented"; object["questions"] = questions
        StubQuizProtocol.status = 200; StubQuizProtocol.body = try JSONSerialization.data(withJSONObject: object)
        do { _ = try await service().generate(context: context()); XCTFail("Ungrounded question accepted") }
        catch AIQuizError.invalidQuestions {}
    }

    func testConfigurationRequiresHTTPSExceptOnThisMac() {
        XCTAssertNotNil(QuizServiceConfiguration(endpoint: "https://quiz.example/v1/quiz", token: nil))
        XCTAssertNotNil(QuizServiceConfiguration(endpoint: "http://127.0.0.1:8787/v1/quiz", token: nil))
        XCTAssertNil(QuizServiceConfiguration(endpoint: "http://quiz.example/v1/quiz", token: nil))
        XCTAssertNil(QuizServiceConfiguration(endpoint: "https://user:pass@quiz.example/v1/quiz", token: nil))
        XCTAssertNil(QuizServiceConfiguration(endpoint: nil, token: "t"))
        XCTAssertNil(QuizServiceConfiguration(endpoint: "https://quiz.example/v1/quiz", token: "  ")?.token)
        let env = QuizServiceConfiguration.load(bundle: Bundle(for: QuizServiceTests.self), environment: ["MEATCHECK_QUIZ_URL": "https://dev.example/v1/quiz", "MEATCHECK_QUIZ_TOKEN": "dev"])
        XCTAssertEqual(env?.endpoint.absoluteString, "https://dev.example/v1/quiz"); XCTAssertEqual(env?.token, "dev")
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
