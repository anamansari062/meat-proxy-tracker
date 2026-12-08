import Foundation
import CryptoKit
import Security
import Network
import LocalAuthentication

public struct PlanAccount: Codable, Identifiable, Equatable {
    public var id: String { clientID }
    public let clientID: String
    public let subject: String
    public let email: String
    public var connected: Bool
    public var sharing: Bool
    public init(clientID: String, subject: String, email: String, connected: Bool, sharing: Bool) {
        self.clientID = clientID; self.subject = subject; self.email = email; self.connected = connected; self.sharing = sharing
    }
    public var label: String { "\(email) · \(clientID.suffix(6))" }
}
public struct PlanModel: Identifiable, Equatable {
    public var id: String { slug }
    public let slug: String
    public let name: String
    public init(slug: String, name: String) { self.slug = slug; self.name = name }
}
public struct PlanConnectionState {
    public let accounts: [PlanAccount]
    public let activeID: String?
    public let models: [PlanModel]
    public let sessionOnly: Bool
    public init(accounts: [PlanAccount], activeID: String?, models: [PlanModel], sessionOnly: Bool = false) {
        self.accounts = accounts; self.activeID = activeID; self.models = models; self.sessionOnly = sessionOnly
    }
}
public protocol QuizPlanProvider: Actor {
    func state(loadModels: Bool) async throws -> PlanConnectionState
    func signIn(existingID: String?, open: @Sendable @escaping (URL) async throws -> Void) async throws -> PlanConnectionState
    func select(_ id: String) async throws -> PlanConnectionState
    func disconnect() async throws -> PlanConnectionState
    func cancelSignIn() async
    func generate(context: AIQuizContext, model: String) async throws -> UnderstandingQuiz
}
public enum OAuthSupport {
    public static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw AIQuizError.connection("Couldn't prepare a secure sign-in. Try again.") }
        return base64URL(Data(bytes))
    }
    public static func base64URL(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    public static func decode(_ text: String) -> Data? {
        var value = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        value += String(repeating: "=", count: (4 - value.count % 4) % 4); return Data(base64Encoded: value)
    }
    public static func challenge(_ verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }
    public static func form(_ values: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        return Data(values.sorted { $0.key < $1.key }.map { ($0.key.addingPercentEncoding(withAllowedCharacters: allowed) ?? "") + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "") }.joined(separator: "&").utf8)
    }
    public static func callback(_ url: URL, redirect: URL, state: String, existingID: String?) throws -> (code: String, clientID: String) {
        guard url.scheme == redirect.scheme, url.host == "127.0.0.1", url.port == redirect.port, url.path == "/auth/callback",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let items = parts.queryItems,
              Set(items.map(\.name)).count == items.count, items.first(where: { $0.name == "state" })?.value == state else { throw AIQuizError.connection("Sign-in callback validation failed. Start a fresh sign-in.") }
        if items.contains(where: { $0.name == "error" }) { throw AIQuizError.connection("Sign-in wasn't approved. You can try again when ready.") }
        let issued = items.first(where: { $0.name == "client_id" })?.value ?? existingID
        guard let issued, !issued.isEmpty, issued != "dynamic_agent_client", issued.count <= 256,
              existingID == nil || existingID == issued,
              let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty, code.count < 4096 else { throw AIQuizError.connection("Sign-in registration was incomplete. Start a fresh sign-in.") }
        return (code, issued)
    }
    public static func verifyIDToken(_ token: String, jwks: Data, clientID: String, nonce: String?, expectedSubject: String? = nil, at now: Date = Date()) throws -> (subject: String, email: String) {
        func invalid() -> AIQuizError { .connection("The sign-in identity couldn't be verified. Start a fresh sign-in.") }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let headerData = decode(parts[0]), let claimsData = decode(parts[1]), let signature = decode(parts[2]),
              let header = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any], header["alg"] as? String == "RS256",
              let kid = header["kid"] as? String, !kid.isEmpty,
              let keys = try? JSONSerialization.jsonObject(with: jwks) as? [String: Any], let list = keys["keys"] as? [[String: Any]],
              let key = list.first(where: { $0["kid"] as? String == kid && $0["kty"] as? String == "RSA" }),
              (key["alg"] as? String).map({ $0 == "RS256" }) ?? true,
              let n = (key["n"] as? String).flatMap(decode), let e = (key["e"] as? String).flatMap(decode), n.count >= 256, !e.isEmpty else { throw invalid() }
        func length(_ size: Int) -> Data {
            if size < 128 { return Data([UInt8(size)]) }
            var number = size, bytes: [UInt8] = []; while number > 0 { bytes.insert(UInt8(number & 255), at: 0); number >>= 8 }
            return Data([0x80 | UInt8(bytes.count)] + bytes)
        }
        func integer(_ bytes: Data) -> Data {
            let body = bytes.first.map { $0 >= 128 } == true ? Data([0]) + bytes : bytes
            return Data([0x02]) + length(body.count) + body
        }
        let body = integer(n) + integer(e), der = Data([0x30]) + length(body.count) + body
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        guard let publicKey = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil),
              SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256, Data((parts[0] + "." + parts[1]).utf8) as CFData, signature as CFData, nil),
              let claims = try? JSONSerialization.jsonObject(with: claimsData) as? [String: Any],
              claims["iss"] as? String == "https://auth.openai.com", let subject = claims["sub"] as? String, !subject.isEmpty,
              let expiration = claims["exp"] as? Double, expiration > now.timeIntervalSince1970,
              (claims["nbf"] as? Double).map({ $0 <= now.timeIntervalSince1970 + 60 }) ?? true,
              nonce == nil || claims["nonce"] as? String == nonce,
              expectedSubject == nil || subject == expectedSubject else { throw invalid() }
        let audience = (claims["aud"] as? String).map { [$0] } ?? claims["aud"] as? [String] ?? []
        guard audience.contains(clientID), audience.count <= 1 || claims["azp"] as? String == clientID,
              (claims["iat"] as? Double).map({ $0 <= now.timeIntervalSince1970 + 60 }) ?? true else { throw invalid() }
        return (subject, claims["email"] as? String ?? "Connected ChatGPT account")
    }
}

protocol PlanSecretStore: AnyObject {
    func read(_ id: String) throws -> Data?
    func save(_ data: Data, id: String) throws
    func remove(_ id: String) throws
}
/// Development builds have no stable Keychain identity. Keep their credentials
/// in process memory and never open, read, update, or delete login Keychain items.
final class SessionPlanSecrets: PlanSecretStore {
    private var values: [String: Data] = [:]
    func read(_ id: String) -> Data? { values[id] }
    func save(_ data: Data, id: String) { values[id] = data }
    func remove(_ id: String) { values.removeValue(forKey: id) }
}

enum PlanCredentialStorage {
    case sessionOnly, keychain
    static var current: PlanCredentialStorage {
        var code: SecCode?, staticCode: SecStaticCode?, information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let attributes = information as? [String: Any],
              let flags = attributes[kSecCodeInfoFlags as String] as? NSNumber,
              let team = attributes[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty,
              flags.uint32Value & 0x0002 == 0 else { return .sessionOnly }
        return .keychain
    }
}

final class PlanKeychain: PlanSecretStore {
    private let service: String
    init(scope: String) { service = "local.meatcheck.widget.ChatGPT." + OAuthSupport.base64URL(Data(SHA256.hash(data: Data(scope.utf8)))) }
    // Keychain must never display a password/ACL prompt for this app. If access
    // is unavailable (for example after an ad-hoc rebuild), reconnect in-browser.
    private func query(_ id: String) -> [CFString: Any] {
        let context = LAContext(); context.interactionNotAllowed = true
        // Keep the explicit UI-fail flag as well for the macOS login Keychain's
        // legacy ACL path. The native cross-build check covers this behavior.
        return [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: id,
                kSecUseAuthenticationContext: context, kSecUseAuthenticationUI: kSecUseAuthenticationUIFail]
    }
    func read(_ id: String) throws -> Data? {
        var request = query(id); request[kSecReturnData] = true; request[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?; let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw AIQuizError.reconnect }
        return data
    }
    func save(_ data: Data, id: String) throws {
        let attributes: [CFString: Any] = [kSecValueData: data]
        var status = SecItemUpdate(query(id) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var request = query(id); request[kSecValueData] = data; request[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(request as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw AIQuizError.connection("The connection could not be saved securely. Unlock your Mac normally, then reconnect in your browser.") }
    }
    func remove(_ id: String) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AIQuizError.connection("Couldn't remove this app's ChatGPT credentials from Keychain.") }
    }
}

/// A single-use loopback listener; mismatched requests cannot consume a pending sign-in.
final class OAuthLoopback: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Meatcheck.OAuthLoopback")
    private let listener: NWListener
    private let state: String
    private var startWaiter: CheckedContinuation<URL, Error>?
    private var resultWaiter: CheckedContinuation<URL, Error>?
    private var result: Result<URL, Error>?
    private var timeout: DispatchWorkItem?
    init(state: String) throws {
        self.state = state
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }
    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if let result = self.result { continuation.resume(with: result); return }
                self.startWaiter = continuation
                self.listener.stateUpdateHandler = { status in
                    if case .ready = status, let port = self.listener.port {
                        self.startWaiter?.resume(returning: URL(string: "http://127.0.0.1:\(port.rawValue)/auth/callback")!); self.startWaiter = nil
                    } else if case .failed = status { self.finish(.failure(AIQuizError.connection("Couldn't open a local sign-in callback. Try again."))) }
                }
                self.listener.newConnectionHandler = { connection in self.receive(connection, buffer: Data()) }
                let work = DispatchWorkItem { self.finish(.failure(AIQuizError.connection("Sign-in timed out. Start a fresh sign-in."))) }
                self.timeout = work; self.queue.asyncAfter(deadline: .now() + 180, execute: work)
                self.listener.start(queue: self.queue)
            }
        }
    }
    func wait() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { if let result = self.result { continuation.resume(with: result) } else { self.resultWaiter = continuation } }
        }
    }
    func cancel() { queue.async { self.finish(.failure(CancellationError())) } }
    private func finish(_ value: Result<URL, Error>) {
        guard result == nil else { return }; result = value; timeout?.cancel(); listener.cancel()
        if let startWaiter { startWaiter.resume(with: value); self.startWaiter = nil }
        resultWaiter?.resume(with: value); resultWaiter = nil
    }
    private func receive(_ connection: NWConnection, buffer: Data) {
        if buffer.isEmpty { connection.start(queue: queue) }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { bytes, _, complete, error in
            var data = buffer; if let bytes { data.append(bytes) }
            guard data.count <= 16384, error == nil else { connection.cancel(); return }
            guard let text = String(data: data, encoding: .utf8), text.contains("\r\n\r\n") else {
                if complete { connection.cancel() } else { self.receive(connection, buffer: data) }; return
            }
            let fields = text.components(separatedBy: "\r\n")[0].split(separator: " ")
            guard fields.count == 3, fields[0] == "GET", fields[1].hasPrefix("/auth/callback?"),
                  let port = self.listener.port, let url = URL(string: "http://127.0.0.1:\(port.rawValue)" + fields[1]),
                  let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let items = parts.queryItems,
                  Set(items.map(\.name)).count == items.count, items.first(where: { $0.name == "state" })?.value == self.state else {
                self.reply(connection, ok: false) { }; return
            }
            self.reply(connection, ok: true) { self.finish(.success(url)) }
        }
    }
    private func reply(_ connection: NWConnection, ok: Bool, then: @escaping () -> Void) {
        let body = ok ? "Sign-in received. You can return to Meatcheck." : "Invalid sign-in callback. Return to Meatcheck and try again."
        let text = "HTTP/1.1 \(ok ? "200 OK" : "400 Bad Request")\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in connection.cancel(); then() })
    }
}
