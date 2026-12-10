import Foundation

/// Makes the three "Get color back" questions. The app never holds a model API key.
public protocol QuizGenerator: Sendable {
    func generate(context: AIQuizContext) async throws -> UnderstandingQuiz
}

/// Where Meatcheck's question service lives. Builds embed it in Info.plist; a developer can override it with environment variables.
public struct QuizServiceConfiguration: Equatable, Sendable {
    public let endpoint: URL
    /// Shared app token. It is visible to anyone with the app, so the service also rate-limits per address.
    public let token: String?
    public init?(endpoint: String?, token: String?) {
        guard let raw = endpoint?.trimmingCharacters(in: .whitespacesAndNewlines), let url = URL(string: raw),
              let host = url.host, url.user == nil, url.password == nil else { return nil }
        // Plain HTTP only for a service on this Mac (`wrangler dev`).
        guard url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(host)) else { return nil }
        self.endpoint = url
        let value = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.token = value.isEmpty ? nil : value
    }
    public static func load(bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment) -> QuizServiceConfiguration? {
        if let url = environment["MEATCHECK_QUIZ_URL"] { return QuizServiceConfiguration(endpoint: url, token: environment["MEATCHECK_QUIZ_TOKEN"]) }
        return QuizServiceConfiguration(endpoint: bundle.object(forInfoDictionaryKey: "MeatcheckQuizURL") as? String,
                                        token: bundle.object(forInfoDictionaryKey: "MeatcheckQuizToken") as? String)
    }
}

/// Client for the Meatcheck question service (`proxy/`), which holds the Claude API key, prompt, and output schema.
/// Only the bounded excerpts in `AIQuizContext.prompt` are sent; every returned question is re-checked against them here.
public struct HostedQuizService: QuizGenerator {
    public let configuration: QuizServiceConfiguration
    private let session: URLSession
    public init(configuration: QuizServiceConfiguration, session: URLSession = .shared) {
        self.configuration = configuration; self.session = session
    }
    public static func fromBundle() -> HostedQuizService? { QuizServiceConfiguration.load().map { HostedQuizService(configuration: $0) } }

    public func generate(context: AIQuizContext) async throws -> UnderstandingQuiz {
        guard !context.chats.isEmpty, !context.code.isEmpty, context.characterCount <= 22000 else {
            throw AIQuizError.context("Select recent chat messages and code before generating questions.")
        }
        var request = URLRequest(url: configuration.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 150)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = configuration.token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        request.httpBody = Data(context.prompt.utf8)
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch { throw AIQuizError.connection("Couldn't reach the question service. Check your connection and try again.") }
        guard let http = response as? HTTPURLResponse else { throw AIQuizError.interrupted }
        switch http.statusCode {
        case 200:
            guard data.count <= 100_000, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AIQuizError.invalidQuestions }
            if object["insufficient_context"] as? Bool == true {
                throw AIQuizError.context("There isn't enough recent code to ask about yet. Make more changes in this project, then try again.")
            }
            return try AIQuizOutput.validate(data, context: context, model: object["model"] as? String ?? "claude")
        case 429, 503: throw AIQuizError.busy
        case 401, 403: throw AIQuizError.connection("This copy of Meatcheck can't use the question service. Update Meatcheck.")
        case 400, 413: throw AIQuizError.context("The selected excerpts couldn't be sent. Refresh the context and try again.")
        case 422: throw AIQuizError.context("Questions couldn't be made from this code. Try again after more changes.")
        case 502 where (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String == "invalid_questions":
            throw AIQuizError.invalidQuestions
        default: throw AIQuizError.interrupted
        }
    }
}
