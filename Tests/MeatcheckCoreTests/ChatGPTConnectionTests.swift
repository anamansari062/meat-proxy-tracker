import Foundation
import Security
import XCTest
@testable import MeatcheckCore

private final class MemoryPlanSecrets: PlanSecretStore {
    var values: [String: Data] = [:]
    var blocked: Set<String> = []
    var reads = 0
    func read(_ id: String) throws -> Data? { reads += 1; if blocked.contains(id) { throw AIQuizError.reconnect }; return values[id] }
    func save(_ data: Data, id: String) throws { if blocked.contains(id) { throw AIQuizError.reconnect }; values[id] = data }
    func remove(_ id: String) throws { values.removeValue(forKey: id) }
}
private final class MockOpenAIProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler, let url = request.url else { throw URLError(.badURL) }
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": url.path == "/v1/responses" ? "text/event-stream" : "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { }
}
private final class TestRSA {
    let key: SecKey
    let jwks: Data
    init() throws {
        key = try XCTUnwrap(SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil))
        let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(key))
        let encoded = try XCTUnwrap(SecKeyCopyExternalRepresentation(publicKey, nil)) as Data
        let bytes = Array(encoded); var index = 0
        func length() -> Int {
            let first = Int(bytes[index]); index += 1
            if first < 128 { return first }
            var value = 0; for _ in 0..<(first & 127) { value = value * 256 + Int(bytes[index]); index += 1 }; return value
        }
        XCTAssertEqual(bytes[index], 0x30); index += 1; _ = length()
        func integer() -> Data {
            XCTAssertEqual(bytes[index], 0x02); index += 1; let size = length()
            var value = Data(bytes[index..<(index + size)]); index += size
            while value.first == 0 { value.removeFirst() }; return value
        }
        let n = integer(), e = integer()
        jwks = try JSONSerialization.data(withJSONObject: ["keys": [["kty": "RSA", "kid": "fixture-key", "alg": "RS256", "n": OAuthSupport.base64URL(n), "e": OAuthSupport.base64URL(e)]]])
    }
    func token(nonce: String, client: String = "oaiapp_fixture", subject: String = "fixture-subject", issuer: String = "https://auth.openai.com", expires: Double = 3600) throws -> String {
        let header = OAuthSupport.base64URL(try JSONSerialization.data(withJSONObject: ["alg": "RS256", "kid": "fixture-key"]))
        let claims = OAuthSupport.base64URL(try JSONSerialization.data(withJSONObject: ["iss": issuer, "sub": subject, "aud": client, "email": "fixture@example.invalid", "nonce": nonce, "exp": Date().timeIntervalSince1970 + expires, "iat": Date().timeIntervalSince1970]))
        let input = header + "." + claims
        let signature = try XCTUnwrap(SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(input.utf8) as CFData, nil)) as Data
        return input + "." + OAuthSupport.base64URL(signature)
    }
}

private final class PlanFixtureState: @unchecked Sendable {
    private let lock = NSLock()
    private var nonce = "", challenge = ""
    private var generated = false, revoked = false
    private var mode = "complete", sharing = true, requests = 0
    func set(nonce: String, challenge: String) { lock.lock(); defer { lock.unlock() }; self.nonce = nonce; self.challenge = challenge }
    func values() -> (String, String) { lock.lock(); defer { lock.unlock() }; return (nonce, challenge) }
    func markGenerated() { lock.lock(); defer { lock.unlock() }; generated = true; requests += 1 }
    func markRevoked() { lock.lock(); defer { lock.unlock() }; revoked = true }
    func setMode(_ value: String) { lock.lock(); defer { lock.unlock() }; mode = value }
    func responseMode() -> String { lock.lock(); defer { lock.unlock() }; return mode }
    func setSharing(_ value: Bool) { lock.lock(); defer { lock.unlock() }; sharing = value }
    func scopes() -> String { lock.lock(); defer { lock.unlock() }; return sharing ? "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct" : "openid profile email" }
    func requestCount() -> Int { lock.lock(); defer { lock.unlock() }; return requests }
    func flags() -> (Bool, Bool) { lock.lock(); defer { lock.unlock() }; return (generated, revoked) }
}
private func requestBody(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open(); defer { stream.close() }
    var data = Data(), buffer = [UInt8](repeating: 0, count: 2048)
    while data.count < 100_000 {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }; data.append(contentsOf: buffer.prefix(count))
    }
    return data
}

final class ChatGPTConnectionTests: XCTestCase {
    func directory() throws -> URL {
        let value = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: value, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: value) }; return value
    }
    func testSessionCredentialsNeverSurviveAStoreRestart() throws {
        let first = SessionPlanSecrets(), second = SessionPlanSecrets()
        let token = Data("synthetic-session-token".utf8)
        first.save(token, id: "fixture")
        XCTAssertEqual(first.read("fixture"), token)
        XCTAssertNil(second.read("fixture"))
        first.remove("fixture"); XCTAssertNil(first.read("fixture"))
    }
    func testLocalBuildDiscardsStaleReadyStateWithoutKeychainOrNetwork() async throws {
        guard PlanCredentialStorage.current == .sessionOnly else { throw XCTSkip("Runner has a stable team signing identity") }
        let root = try directory()
        let account = PlanAccount(clientID: "fixture", subject: "synthetic-user", email: "fixture@example.invalid", connected: true, sharing: true)
        let metadata: [String: Any] = ["hostID": "urn:uuid:fixture", "accounts": [try JSONSerialization.jsonObject(with: JSONEncoder().encode(account))], "activeID": "fixture", "secretIDs": ["fixture": "older-keychain-item"]]
        try JSONSerialization.data(withJSONObject: metadata).write(to: root.appendingPathComponent("accounts.json"))
        // The public initializer must select the actual memory store for this
        // executable. No injected Keychain substitute is used in this test.
        let provider = ChatGPTPlanConnection(directory: root)
        let state = try await provider.state(loadModels: true)
        XCTAssertTrue(state.sessionOnly); XCTAssertFalse(state.accounts[0].connected)
        XCTAssertTrue(state.models.isEmpty); XCTAssertEqual(state.activeID, "fixture")
        let saved = String(decoding: try Data(contentsOf: root.appendingPathComponent("accounts.json")), as: UTF8.self)
        XCTAssertFalse(saved.contains("synthetic-session-token"))
    }
    func testPKCECallbackBindingAndSignedIdentityValidation() throws {
        XCTAssertEqual(OAuthSupport.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertNotEqual(try OAuthSupport.random(), try OAuthSupport.random())
        let redirect = URL(string: "http://127.0.0.1:1234/auth/callback")!
        let good = URL(string: redirect.absoluteString + "?state=bound&code=fixture&client_id=oaiapp_fixture")!
        XCTAssertEqual(try OAuthSupport.callback(good, redirect: redirect, state: "bound", existingID: nil).clientID, "oaiapp_fixture")
        XCTAssertThrowsError(try OAuthSupport.callback(good, redirect: redirect, state: "different", existingID: nil))
        XCTAssertThrowsError(try OAuthSupport.callback(good, redirect: redirect, state: "bound", existingID: "oaiapp_other"))
        XCTAssertThrowsError(try OAuthSupport.callback(URL(string: good.absoluteString + "&state=bound")!, redirect: redirect, state: "bound", existingID: nil))
        XCTAssertThrowsError(try OAuthSupport.callback(URL(string: "http://localhost:1234/auth/callback?state=bound&code=x&client_id=oaiapp_fixture")!, redirect: redirect, state: "bound", existingID: nil))
        let rsa = try TestRSA(), token = try rsa.token(nonce: "nonce")
        XCTAssertEqual(try OAuthSupport.verifyIDToken(token, jwks: rsa.jwks, clientID: "oaiapp_fixture", nonce: "nonce").subject, "fixture-subject")
        XCTAssertThrowsError(try OAuthSupport.verifyIDToken(token, jwks: rsa.jwks, clientID: "wrong", nonce: "nonce"))
        XCTAssertThrowsError(try OAuthSupport.verifyIDToken(token, jwks: rsa.jwks, clientID: "oaiapp_fixture", nonce: "wrong"))
        XCTAssertThrowsError(try OAuthSupport.verifyIDToken(token, jwks: rsa.jwks, clientID: "oaiapp_fixture", nonce: "nonce", expectedSubject: "another-account"))
        XCTAssertThrowsError(try OAuthSupport.verifyIDToken(rsa.token(nonce: "nonce", issuer: "https://untrusted.invalid"), jwks: rsa.jwks, clientID: "oaiapp_fixture", nonce: "nonce"))
        XCTAssertThrowsError(try OAuthSupport.verifyIDToken(rsa.token(nonce: "nonce", expires: -10), jwks: rsa.jwks, clientID: "oaiapp_fixture", nonce: "nonce"))
        let other = try TestRSA()
        XCTAssertThrowsError(try OAuthSupport.verifyIDToken(token, jwks: other.jwks, clientID: "oaiapp_fixture", nonce: "nonce"))
    }
    func testSignInGenerateAndDisconnectThroughMockOpenAI() async throws {
        let rsa = try TestRSA(), secrets = MemoryPlanSecrets(), root = try directory()
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [MockOpenAIProtocol.self]
        let http = PlanHTTP(configuration: configuration), provider = ChatGPTPlanConnection(directory: root, secrets: secrets, http: http)
        defer { http.session.invalidateAndCancel(); MockOpenAIProtocol.handler = nil }
        let fixture = AIQuizTests(), context = fixture.context(), generated = try fixture.response(context: context)
        let shared = PlanFixtureState()
        MockOpenAIProtocol.handler = { request in
            let url = request.url!
            if url.path == "/.well-known/openid-configuration" {
                return (200, try JSONSerialization.data(withJSONObject: ["issuer": "https://auth.openai.com", "jwks_uri": "https://auth.openai.com/jwks", "revocation_endpoint": "https://auth.openai.com/revoke"]))
            }
            if url.path == "/jwks" { return (200, rsa.jwks) }
            if url.path == "/api/accounts/oauth/token" {
                let body = String(decoding: requestBody(request), as: UTF8.self)
                let form = URLComponents(string: "https://fixture.invalid/?" + body)!.queryItems!
                let verifier = try XCTUnwrap(form.first { $0.name == "code_verifier" }?.value)
                XCTAssertEqual(OAuthSupport.challenge(verifier), shared.values().1)
                XCTAssertEqual(form.first { $0.name == "client_id" }?.value, "oaiapp_fixture")
                return (200, try JSONSerialization.data(withJSONObject: ["access_token": "fixture-access", "refresh_token": "fixture-refresh", "id_token": rsa.token(nonce: shared.values().0), "expires_in": 3600, "token_type": "Bearer", "scope": shared.scopes()]))
            }
            if url.path == "/v1/models" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-access")
                return (200, try JSONSerialization.data(withJSONObject: ["models": [["slug": "fixture-model", "display_name": "Fixture model", "visibility": "list"]]]))
            }
            if url.path == "/v1/responses" {
                shared.markGenerated()
                let body = try JSONSerialization.jsonObject(with: requestBody(request)) as! [String: Any]
                XCTAssertEqual(body["store"] as? Bool, false); XCTAssertEqual(body["stream"] as? Bool, true)
                XCTAssertEqual((body["tools"] as? [Any])?.count, 0); XCTAssertEqual(body["tool_choice"] as? String, "none")
                XCTAssertNil(body["max_output_tokens"]); XCTAssertNil(body["previous_response_id"])
                let input = body["input"] as! [[String: Any]]
                XCTAssertEqual(input[0]["content"] as? String, context.prompt)
                let delta = try JSONSerialization.data(withJSONObject: ["type": "response.output_text.delta", "delta": String(decoding: generated, as: UTF8.self)])
                if shared.responseMode() == "interrupted" { return (200, Data("data: ".utf8) + delta + Data("\n\n".utf8)) }
                if shared.responseMode() == "usage" {
                    let failure = try JSONSerialization.data(withJSONObject: ["type": "response.failed", "response": ["error": ["code": "subscription_sharing_usage_limit_exceeded"]]])
                    return (200, Data("data: ".utf8) + failure + Data("\n\n".utf8))
                }
                let complete = try JSONSerialization.data(withJSONObject: ["type": "response.completed", "response": ["status": "completed"]])
                return (200, Data("data: ".utf8) + delta + Data("\n\ndata: ".utf8) + complete + Data("\n\n".utf8))
            }
            if url.path == "/revoke" { shared.markRevoked(); return (200, Data()) }
            XCTFail("Unexpected network destination: \(url.host ?? "")\(url.path)"); throw URLError(.unsupportedURL)
        }
        let initial = try await provider.state(loadModels: false); XCTAssertTrue(initial.accounts.isEmpty)
        let connected = try await provider.signIn(existingID: nil) { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            func value(_ key: String) -> String { items.first { $0.name == key }!.value! }
            XCTAssertEqual(url.host, "auth.openai.com"); XCTAssertEqual(value("client_id"), "dynamic_agent_client")
            XCTAssertEqual(value("agent_name_hint"), "Meatcheck")
            shared.set(nonce: value("nonce"), challenge: value("code_challenge"))
            let redirect = value("redirect_uri")
            // A mismatched state must not consume the valid pending callback.
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let (_, bad) = try await session.data(from: URL(string: redirect + "?state=wrong&code=fixture&client_id=oaiapp_fixture")!)
            XCTAssertEqual((bad as? HTTPURLResponse)?.statusCode, 400)
            let (_, good) = try await session.data(from: URL(string: redirect + "?state=\(value("state"))&code=fixture&client_id=oaiapp_fixture")!)
            XCTAssertEqual((good as? HTTPURLResponse)?.statusCode, 200)
        }
        XCTAssertTrue(connected.accounts[0].connected && connected.accounts[0].sharing)
        XCTAssertEqual(connected.models.first?.slug, "fixture-model")
        XCTAssertEqual(secrets.values.count, 1)
        let originalReference = try XCTUnwrap(secrets.values.keys.first)
        let metadata = String(decoding: try Data(contentsOf: root.appendingPathComponent("accounts.json")), as: UTF8.self)
        XCTAssertFalse(metadata.contains("fixture-access")); XCTAssertFalse(metadata.contains("fixture-refresh"))
        let quiz = try await provider.generate(context: context, model: "fixture-model")
        XCTAssertEqual(quiz.questions.count, 3); XCTAssertTrue(shared.flags().0)
        shared.setMode("interrupted")
        do { _ = try await provider.generate(context: context, model: "fixture-model"); XCTFail("Incomplete stream became a quiz") } catch { XCTAssertTrue(error is AIQuizError) }
        shared.setMode("usage")
        do { _ = try await provider.generate(context: context, model: "fixture-model"); XCTFail("Usage failure became a quiz") } catch { XCTAssertEqual(error.localizedDescription, AIQuizError.usageLimit.localizedDescription) }
        // Simulate a saved item that belongs to the previous ad-hoc build.
        secrets.blocked.insert(originalReference)
        do { _ = try await provider.state(loadModels: true); XCTFail("Blocked credentials stayed connected") }
        catch { XCTAssertEqual(error.localizedDescription, AIQuizError.reconnect.localizedDescription) }
        let unavailable = try await provider.state(loadModels: false)
        XCTAssertFalse(unavailable.accounts[0].connected); XCTAssertFalse(unavailable.accounts[0].sharing)
        let requestCount = shared.requestCount()
        do { _ = try await provider.generate(context: context, model: "fixture-model"); XCTFail("Blocked token allowed generation") } catch { }
        XCTAssertEqual(shared.requestCount(), requestCount)
        let restored = try await provider.signIn(existingID: "oaiapp_fixture") { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            func value(_ key: String) -> String { items.first { $0.name == key }!.value! }
            XCTAssertEqual(value("client_id"), "oaiapp_fixture")
            XCTAssertFalse(items.contains { $0.name == "id_token_hint" }, "An inaccessible old token must not block browser sign-in")
            shared.set(nonce: value("nonce"), challenge: value("code_challenge"))
            _ = try await URLSession.shared.data(from: URL(string: value("redirect_uri") + "?state=\(value("state"))&code=fixture&client_id=oaiapp_fixture")!)
        }
        XCTAssertTrue(restored.accounts[0].connected && restored.accounts[0].sharing)
        let updatedRegistry = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("accounts.json"))) as! [String: Any]
        let freshReference = try XCTUnwrap((updatedRegistry["secretIDs"] as? [String: String])?["oaiapp_fixture"])
        XCTAssertNotEqual(originalReference, freshReference)
        XCTAssertNotNil(secrets.values[originalReference], "Do not delete credentials we could not access")
        XCTAssertNotNil(secrets.values[freshReference], "Fresh sign-in must save a new accessible item")
        let disconnected = try await provider.disconnect()
        XCTAssertNil(disconnected.activeID); XCTAssertFalse(disconnected.accounts[0].connected)
        XCTAssertNil(secrets.values[freshReference]); XCTAssertTrue(shared.flags().1)
        shared.setSharing(false)
        let identityOnly = try await provider.signIn(existingID: "oaiapp_fixture") { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            func value(_ key: String) -> String { items.first { $0.name == key }!.value! }
            XCTAssertEqual(value("client_id"), "oaiapp_fixture")
            XCTAssertFalse(items.contains { $0.name == "agent_name_hint" })
            shared.set(nonce: value("nonce"), challenge: value("code_challenge"))
            _ = try await URLSession.shared.data(from: URL(string: value("redirect_uri") + "?state=\(value("state"))&code=fixture&client_id=oaiapp_fixture")!)
        }
        XCTAssertTrue(identityOnly.accounts[0].connected); XCTAssertFalse(identityOnly.accounts[0].sharing)
        XCTAssertTrue(identityOnly.models.isEmpty)
        let before = shared.requestCount()
        do { _ = try await provider.generate(context: context, model: "fixture-model"); XCTFail("Identity-only permission allowed inference") } catch { }
        XCTAssertEqual(before, shared.requestCount())
    }
    func testLegacyBlockedCredentialBecomesReconnectableWithoutNetworkRequests() async throws {
        let root = try directory(), secrets = MemoryPlanSecrets()
        let account = PlanAccount(clientID: "legacy-client", subject: "legacy-user", email: "fixture@example.invalid", connected: true, sharing: true)
        let accountObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(account))
        let registry: [String: Any] = ["hostID": "urn:uuid:fixture", "accounts": [accountObject], "activeID": "legacy-client"]
        try JSONSerialization.data(withJSONObject: registry).write(to: root.appendingPathComponent("accounts.json"))
        secrets.blocked.insert("legacy-client")
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [MockOpenAIProtocol.self]
        let http = PlanHTTP(configuration: configuration), provider = ChatGPTPlanConnection(directory: root, secrets: secrets, http: http)
        defer { http.session.invalidateAndCancel(); MockOpenAIProtocol.handler = nil }
        MockOpenAIProtocol.handler = { _ in XCTFail("A blocked Keychain read must not send any request"); throw URLError(.cancelled) }
        let state = try await provider.state(loadModels: false)
        let initialReads = secrets.reads
        _ = try await provider.state(loadModels: true)
        _ = try await provider.state(loadModels: false)
        XCTAssertEqual(secrets.reads, initialReads, "Do not repeatedly query a known blocked token")
        XCTAssertEqual(state.activeID, "legacy-client")
        XCTAssertFalse(state.accounts[0].connected); XCTAssertTrue(state.models.isEmpty)
        do {
            _ = try await provider.signIn(existingID: "legacy-client") { url in
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
                XCTAssertEqual(items.first { $0.name == "client_id" }?.value, "legacy-client")
                XCTAssertFalse(items.contains { $0.name == "id_token_hint" })
                throw CancellationError()
            }
            XCTFail("Fixture should cancel after opening the browser")
        } catch { XCTAssertTrue(error is CancellationError) }
    }
    func testUnconnectedGenerationIsBlockedAndCancelledSignInMakesNoTokenRequest() async throws {
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [MockOpenAIProtocol.self]
        let http = PlanHTTP(configuration: configuration), provider = ChatGPTPlanConnection(directory: try directory(), secrets: MemoryPlanSecrets(), http: http)
        defer { http.session.invalidateAndCancel(); MockOpenAIProtocol.handler = nil }
        MockOpenAIProtocol.handler = { _ in XCTFail("Cancelled or unconnected requests must not reach OpenAI"); throw URLError(.cancelled) }
        do { _ = try await provider.generate(context: AIQuizTests().context(), model: "fixture"); XCTFail("Unconnected generation allowed") } catch { }
        do { _ = try await provider.signIn(existingID: nil) { _ in await provider.cancelSignIn() }; XCTFail("Cancelled sign-in succeeded") } catch { }
        let state = try await provider.state(loadModels: false); XCTAssertNil(state.activeID)
    }
}
