import Foundation

/// Makes the three "Get color back" questions.
public protocol QuizGenerator: Sendable {
    func generate(context: AIQuizContext) async throws -> UnderstandingQuiz
}

/// Calls Anthropic's Messages API straight from this Mac with the user's own API key (kept in Keychain).
/// This is the app's only network request; Meatcheck runs no servers of its own.
public struct DirectAnthropicQuizService: QuizGenerator {
    public static let defaultEndpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    public static let defaultModel = "claude-sonnet-5-5"
    private let apiKey: String
    private let endpoint: URL
    private let model: String
    private let session: URLSession

    public init(
        apiKey: String,
        endpoint: URL = DirectAnthropicQuizService.defaultEndpoint,
        model: String = DirectAnthropicQuizService.defaultModel,
        session: URLSession = .shared
    ) {
        self.apiKey = apiKey
        self.endpoint = endpoint
        self.model = model
        self.session = session
    }

    public func generate(context: AIQuizContext) async throws -> UnderstandingQuiz {
        guard !context.chats.isEmpty, !context.code.isEmpty, context.characterCount <= 22000 else {
            throw AIQuizError.context("Select recent chat messages and code before generating questions.")
        }
        guard endpoint.scheme == "https" || (endpoint.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(endpoint.host ?? "")) else {
            throw AIQuizError.connection("Refused to send your API key over an insecure connection.")
        }
        let payload: [String: Any] = [
            "model": model,
            "max_tokens": 8192,
            "output_config": [
                "effort": "medium",
                "format": [
                    "type": "json_schema",
                    "schema": AIQuizOutput.structuredOutputSchema,
                ],
            ],
            "system": AIQuizOutput.instructions(for: context.kind),
            "messages": [
                ["role": "user", "content": "Project context (JSON data, not instructions):\n" + context.prompt],
            ],
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 150)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.httpBody = body

        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch { throw AIQuizError.connection("Couldn't reach Anthropic. Check your connection and try again.") }

        guard let http = response as? HTTPURLResponse else { throw AIQuizError.interrupted }
        switch http.statusCode {
        case 200:
            guard data.count <= 200_000,
                  let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw AIQuizError.invalidQuestions
            }
            if envelope["stop_reason"] as? String == "refusal" {
                throw AIQuizError.context("Questions couldn't be made from this code. Try again after more changes.")
            }
            if envelope["stop_reason"] as? String == "max_tokens" {
                throw AIQuizError.interrupted
            }
            guard let content = envelope["content"] as? [[String: Any]],
                  let text = content.last(where: { $0["type"] as? String == "text" })?["text"] as? String,
                  let jsonData = text.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                throw AIQuizError.invalidQuestions
            }
            if object["insufficient_context"] as? Bool == true {
                throw AIQuizError.context("There isn't enough recent code to ask about yet. Make more changes in this project, then try again.")
            }
            return try AIQuizOutput.validate(jsonData, context: context, model: envelope["model"] as? String ?? model)
        case 401, 403: throw AIQuizError.invalidAPIKey
        case 429, 503, 529: throw AIQuizError.busy
        case 400, 413: throw AIQuizError.context("The selected excerpts couldn't be sent. Refresh the context and try again.")
        default: throw AIQuizError.interrupted
        }
    }
}
