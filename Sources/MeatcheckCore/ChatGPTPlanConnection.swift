import Foundation

/// The transport never follows redirects with credentials or keeps cookies/cache.
final class PlanHTTP: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let configuration: URLSessionConfiguration
    override init() { configuration = .ephemeral; super.init() }
    init(configuration: URLSessionConfiguration) { self.configuration = configuration; super.init() }
    lazy var session: URLSession = {
        let config = configuration
        config.httpCookieStorage = nil; config.urlCache = nil; config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 90; config.timeoutIntervalForResource = 150
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

public actor ChatGPTPlanConnection: QuizPlanProvider {
    private struct Registry: Codable {
        var hostID = "urn:uuid:" + UUID().uuidString.lowercased()
        var accounts: [PlanAccount] = []
        var activeID: String?
        var secretIDs: [String: String]? // Optional for histories created before credential rotation.
    }
    private struct Credential: Codable {
        let clientID: String
        let subject: String
        let email: String
        var access: String
        var refresh: String?
        var idToken: String
        var scopes: Set<String>
        var expiresAt: Date
    }
    private let file: URL
    private let secrets: PlanSecretStore
    private let sessionOnly: Bool
    private let http: PlanHTTP
    private var registry: Registry
    private var loopback: OAuthLoopback?
    private var epoch = 0
    private var signingIn = false
    private var refreshTask: (id: UUID, clientID: String, task: Task<Credential, Error>)?
    public init(directory: URL) {
        file = directory.appendingPathComponent("accounts.json")
        sessionOnly = PlanCredentialStorage.current == .sessionOnly
        // Do not even construct a Keychain store for unsigned/ad-hoc builds.
        // Inaccessible entries from older builds are left completely untouched.
        secrets = sessionOnly ? SessionPlanSecrets() : PlanKeychain(scope: directory.path)
        http = PlanHTTP()
        if let data = try? Data(contentsOf: file), let existing = try? JSONDecoder().decode(Registry.self, from: data) { registry = existing }
        else { registry = Registry() }
    }
    init(directory: URL, secrets: PlanSecretStore, http: PlanHTTP, sessionOnly: Bool = false) {
        file = directory.appendingPathComponent("accounts.json"); self.secrets = secrets; self.http = http; self.sessionOnly = sessionOnly
        if let data = try? Data(contentsOf: file), let existing = try? JSONDecoder().decode(Registry.self, from: data) { registry = existing }
        else { registry = Registry() }
    }
    private func persist() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(registry).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    private func secretID(_ id: String) -> String { registry.secretIDs?[id] ?? id }
    private func requireReconnect(_ id: String) {
        if let index = registry.accounts.firstIndex(where: { $0.id == id }) {
            registry.accounts[index].connected = false; registry.accounts[index].sharing = false
            try? persist()
        }
    }
    private func credential(_ id: String) throws -> Credential? {
        do {
            guard let data = try secrets.read(secretID(id)) else { requireReconnect(id); return nil }
            guard let result = try? JSONDecoder().decode(Credential.self, from: data), result.clientID == id else { throw AIQuizError.reconnect }
            return result
        } catch {
            requireReconnect(id)
            throw AIQuizError.reconnect
        }
    }
    private func save(_ credential: Credential) throws {
        do { try secrets.save(JSONEncoder().encode(credential), id: secretID(credential.clientID)) }
        catch { requireReconnect(credential.clientID); throw AIQuizError.reconnect }
    }
    private func saveFresh(_ credential: Credential) throws {
        // A new browser grant must not update an item owned by a previous build.
        // Keep legacy items untouched when macOS refuses access to them.
        let reference = "grant-" + UUID().uuidString
        try secrets.save(JSONEncoder().encode(credential), id: reference)
        var references = registry.secretIDs ?? [:]; references[credential.clientID] = reference
        registry.secretIDs = references
    }
    private func endpoint(_ string: String, host: String) throws -> URL {
        guard let url = URL(string: string), url.scheme == "https", url.host == host, url.user == nil, url.password == nil, url.fragment == nil else { throw AIQuizError.connection("The authentication service returned an invalid endpoint.") }
        return url
    }
    private func json(_ url: URL, form: [String: String]? = nil, bearer: String? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: url); request.timeoutInterval = 30
        if let form { request.httpMethod = "POST"; request.httpBody = OAuthSupport.form(form); request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type") }
        if let bearer { request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await http.session.data(for: request)
        guard data.count <= 1_000_000, let response = response as? HTTPURLResponse else { throw AIQuizError.connection("The connection returned an unexpected response.") }
        guard response.statusCode == 200 else {
            if response.statusCode == 401 {
                if bearer != nil, let id = registry.activeID { requireReconnect(id) }
                throw AIQuizError.reconnect
            }
            if response.statusCode == 403 || response.statusCode == 429 { throw AIQuizError.usageLimit }
            throw AIQuizError.connection("The ChatGPT request couldn't complete. Reconnect or try again shortly.")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AIQuizError.connection("The connection returned an unexpected response.") }
        return object
    }
    private func discovery() async throws -> [String: Any] { try await json(URL(string: "https://auth.openai.com/.well-known/openid-configuration")!) }
    private func identity(_ token: String, clientID: String, nonce: String?, subject: String?) async throws -> (subject: String, email: String) {
        let document = try await discovery()
        guard document["issuer"] as? String == "https://auth.openai.com", let uri = document["jwks_uri"] as? String else { throw AIQuizError.connection("Couldn't verify the authentication service.") }
        let keys = try await json(endpoint(uri, host: "auth.openai.com"))
        return try OAuthSupport.verifyIDToken(token, jwks: JSONSerialization.data(withJSONObject: keys), clientID: clientID, nonce: nonce, expectedSubject: subject)
    }
    public func state(loadModels: Bool = false) async throws -> PlanConnectionState {
        // Public metadata is not evidence that this build can access its token.
        // Validate silently before presenting a connection as ready, even offline.
        if let id = registry.activeID, registry.accounts.contains(where: { $0.id == id && $0.connected }) {
            do { _ = try credential(id) }
            catch { if loadModels { throw error } }
        }
        let models: [PlanModel]
        if loadModels, let id = registry.activeID, let account = registry.accounts.first(where: { $0.id == id }), account.connected && account.sharing {
            models = try await listModels(id)
        } else { models = [] }
        return PlanConnectionState(accounts: registry.accounts, activeID: registry.activeID, models: models, sessionOnly: sessionOnly)
    }
    public func signIn(existingID: String?, open: @Sendable @escaping (URL) async throws -> Void) async throws -> PlanConnectionState {
        guard !signingIn else { throw AIQuizError.connection("A sign-in is already open. Finish it or cancel it first.") }
        signingIn = true; defer { signingIn = false; loopback = nil }
        epoch += 1; let expected = epoch
        let existing = existingID.flatMap { id in registry.accounts.first { $0.id == id } }
        // Optional hints must not prevent a fresh browser login when the old
        // Keychain item is inaccessible. The read is always noninteractive.
        let old = existing.flatMap { try? credential($0.id) }
        try persist()
        let state = try OAuthSupport.random(), nonce = try OAuthSupport.random(), verifier = try OAuthSupport.random()
        let listener = try OAuthLoopback(state: state); loopback = listener
        return try await withTaskCancellationHandler {
            let redirect = try await listener.start()
            var authorization = URLComponents(string: "https://auth.openai.com/api/accounts/authorize")!
            var parameters = ["client_id": existing?.id ?? "dynamic_agent_client", "ext_agent_host_id": registry.hostID,
                "response_type": "code", "redirect_uri": redirect.absoluteString, "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
                "resource": "https://api.openai.com/v1", "state": state, "nonce": nonce, "code_challenge_method": "S256", "code_challenge": OAuthSupport.challenge(verifier)]
            if existing == nil { parameters["agent_name_hint"] = "Meatcheck" }
            if let old, !old.idToken.isEmpty { parameters["id_token_hint"] = old.idToken }
            if let existing, !existing.subject.isEmpty { parameters["login_hint"] = existing.email }
            authorization.queryItems = parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            try await open(authorization.url!)
            let callback = try await listener.wait()
            try Task.checkCancellation(); guard epoch == expected else { throw CancellationError() }
            let grant = try OAuthSupport.callback(callback, redirect: redirect, state: state, existingID: existing?.id)
            // Retain the issued registration even if a one-time authorization code later expires.
            if existing == nil {
                registry.accounts.append(PlanAccount(clientID: grant.clientID, subject: "", email: "Pending ChatGPT registration", connected: false, sharing: false)); try persist()
            }
            let response = try await json(URL(string: "https://auth.openai.com/api/accounts/oauth/token")!, form: ["grant_type": "authorization_code", "client_id": grant.clientID, "code": grant.code,
                "code_verifier": verifier, "redirect_uri": redirect.absoluteString, "resource": "https://api.openai.com/v1"])
            guard let access = response["access_token"] as? String, !access.isEmpty, let idToken = response["id_token"] as? String,
                  let expires = response["expires_in"] as? Double, expires > 0, (response["token_type"] as? String)?.lowercased() == "bearer",
                  let scope = response["scope"] as? String else { throw AIQuizError.connection("Sign-in did not return a usable connection. Try again.") }
            let verified = try await identity(idToken, clientID: grant.clientID, nonce: nonce, subject: existing.flatMap { $0.subject.isEmpty ? nil : $0.subject })
            try Task.checkCancellation(); guard epoch == expected else { throw CancellationError() }
            let scopes = Set(scope.split(separator: " ").map(String.init))
            let credential = Credential(clientID: grant.clientID, subject: verified.subject, email: verified.email, access: access,
                refresh: response["refresh_token"] as? String, idToken: idToken, scopes: scopes, expiresAt: Date().addingTimeInterval(min(expires, 86400)))
            try saveFresh(credential)
            registry.accounts.removeAll { $0.id == grant.clientID }
            registry.accounts.append(PlanAccount(clientID: grant.clientID, subject: verified.subject, email: verified.email, connected: true, sharing: scopes.contains("chatgpt.tokens.use.direct")))
            registry.activeID = grant.clientID; try persist()
            return try await self.state(loadModels: scopes.contains("chatgpt.tokens.use.direct"))
        } onCancel: { listener.cancel() }
    }
    public func cancelSignIn() { epoch += 1; loopback?.cancel() }
    public func select(_ id: String) async throws -> PlanConnectionState {
        guard registry.accounts.contains(where: { $0.id == id }) else { throw AIQuizError.connection("Choose an existing ChatGPT connection.") }
        epoch += 1; registry.activeID = id; try persist(); return try await state(loadModels: true)
    }
    public func disconnect() async throws -> PlanConnectionState {
        epoch += 1; refreshTask?.task.cancel(); refreshTask = nil; loopback?.cancel()
        guard let id = registry.activeID else { return try await state(loadModels: false) }
        let credential = try? credential(id)
        let wasRegistered = registry.accounts.contains { $0.id == id && !$0.subject.isEmpty }
        registry.activeID = nil
        if let index = registry.accounts.firstIndex(where: { $0.id == id }) { registry.accounts[index].connected = false; registry.accounts[index].sharing = false }
        var revoked = credential.map { $0.refresh == nil } ?? !wasRegistered
        if let refresh = credential?.refresh {
            do {
                let document = try await discovery()
                if let endpointString = document["revocation_endpoint"] as? String {
                    var request = URLRequest(url: try endpoint(endpointString, host: "auth.openai.com")); request.httpMethod = "POST"
                    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                    request.httpBody = OAuthSupport.form(["token": refresh, "token_type_hint": "refresh_token", "client_id": id])
                    let (_, response) = try await http.session.data(for: request)
                    revoked = (response as? HTTPURLResponse)?.statusCode == 200
                }
            } catch { revoked = false }
        }
        let reference = secretID(id)
        var removed = true
        do { try secrets.remove(reference) } catch { removed = false }
        registry.secretIDs?.removeValue(forKey: id)
        try persist()
        if !removed { throw AIQuizError.connection("Disconnected from this app. An older saved credential could not be removed; remove Meatcheck in ChatGPT Settings → Usage to revoke its access.") }
        if !revoked { throw AIQuizError.connection("Disconnected on this Mac. Remote revocation wasn't confirmed; remove Meatcheck in ChatGPT Settings → Usage to finish revoking access.") }
        return try await state(loadModels: false)
    }
    private func bearer(_ id: String) async throws -> String {
        guard registry.activeID == id, let credential = try credential(id), credential.scopes.contains("chatgpt.tokens.use.direct") else { throw AIQuizError.reconnect }
        if credential.expiresAt > Date().addingTimeInterval(60) { return credential.access }
        guard let refresh = credential.refresh else { throw AIQuizError.connection("Continue with ChatGPT to renew this connection.") }
        let expected = epoch
        let taskID: UUID, task: Task<Credential, Error>
        if let pending = refreshTask, pending.clientID == id { taskID = pending.id; task = pending.task }
        else {
            taskID = UUID()
            task = Task<Credential, Error> {
                let response = try await self.json(URL(string: "https://auth.openai.com/api/accounts/oauth/token")!, form: ["grant_type": "refresh_token", "client_id": id, "refresh_token": refresh, "resource": "https://api.openai.com/v1"])
                guard let access = response["access_token"] as? String, !access.isEmpty, let expires = response["expires_in"] as? Double, expires > 0 else { throw AIQuizError.connection("Continue with ChatGPT to renew this connection.") }
                var updated = credential; updated.access = access; updated.expiresAt = Date().addingTimeInterval(min(expires, 86400))
                if let refresh = response["refresh_token"] as? String { updated.refresh = refresh }
                if let scope = response["scope"] as? String { updated.scopes = Set(scope.split(separator: " ").map(String.init)) }
                if let token = response["id_token"] as? String { _ = try await self.identity(token, clientID: id, nonce: nil, subject: credential.subject); updated.idToken = token }
                return updated
            }
            refreshTask = (taskID, id, task)
        }
        defer { if refreshTask?.id == taskID { refreshTask = nil } }
        let updated = try await task.value
        guard epoch == expected, registry.activeID == id, updated.clientID == id, updated.subject == credential.subject, updated.scopes.contains("chatgpt.tokens.use.direct") else { throw AIQuizError.connection("The active connection changed. Try again with the selected account.") }
        try save(updated); return updated.access
    }
    private func listModels(_ id: String) async throws -> [PlanModel] {
        let token = try await bearer(id), response = try await json(URL(string: "https://api.openai.com/v1/models")!, bearer: token)
        guard registry.activeID == id, let models = response["models"] as? [[String: Any]] else { throw AIQuizError.connection("Couldn't load models for this account. Reconnect or try again.") }
        return models.compactMap { item in
            guard item["visibility"] as? String == "list", let slug = item["slug"] as? String, let name = item["display_name"] as? String else { return nil }
            return PlanModel(slug: slug, name: name)
        }
    }
    public func generate(context: AIQuizContext, model: String) async throws -> UnderstandingQuiz {
        guard let id = registry.activeID, !context.chats.isEmpty, !context.code.isEmpty, context.characterCount <= 22000 else { throw AIQuizError.context("Select recent chat messages and code before generating questions.") }
        let expected = epoch, models = try await listModels(id)
        guard models.contains(where: { $0.slug == model }) else { throw AIQuizError.connection("Choose a model available to this ChatGPT account.") }
        let token = try await bearer(id)
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!); request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization"); request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "instructions": AIQuizOutput.instructions,
            "input": [["role": "user", "content": context.prompt]], "store": false, "stream": true, "tools": [], "tool_choice": "none",
            "text": ["format": ["type": "json_schema", "name": "project_understanding_check", "strict": true, "schema": AIQuizOutput.schema]]])
        let (bytes, response) = try await http.session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw AIQuizError.interrupted }
        if response.statusCode == 401 { requireReconnect(id); throw AIQuizError.reconnect }
        if response.statusCode == 403 || response.statusCode == 429 { throw AIQuizError.usageLimit }
        guard response.statusCode == 200 else { throw AIQuizError.interrupted }
        var output = "", completed = false, count = 0
        for try await line in bytes.lines {
            try Task.checkCancellation(); count += line.utf8.count
            guard count <= 2_000_000, line.utf8.count <= 100_000 else { throw AIQuizError.interrupted }
            guard line.hasPrefix("data: "), let object = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(6).utf8)) as? [String: Any], let type = object["type"] as? String else { continue }
            if type == "response.output_text.delta", let delta = object["delta"] as? String { output += delta; guard output.utf8.count <= 40_000 else { throw AIQuizError.invalidQuestions } }
            if type == "response.failed" || type == "error" {
                let error = ((object["response"] as? [String: Any])?["error"] as? [String: Any]) ?? object["error"] as? [String: Any]
                let code = error?["code"] as? String ?? ""
                if code.contains("usage_limit") || code.contains("sharing_usage") { throw AIQuizError.usageLimit }
                throw AIQuizError.interrupted
            }
            if type == "response.incomplete" { throw AIQuizError.interrupted }
            if type == "response.completed" {
                guard (object["response"] as? [String: Any])?["status"] as? String == "completed" else { throw AIQuizError.interrupted }
                completed = true; break
            }
        }
        guard completed, epoch == expected, registry.activeID == id else { throw AIQuizError.interrupted }
        return try AIQuizOutput.validate(Data(output.utf8), context: context, model: model)
    }
}
