import Foundation

/// What kind of project the test is about. It decides which areas the three questions focus on.
public enum ProjectKind: String, Codable, CaseIterable, Sendable {
    /// A full-stack or backend app meant to run in production for real users.
    case production
    /// Research code: experiments, notebooks, data analysis, models.
    case research
    /// A quick or vibe-coded app, prototype, demo or hackathon project.
    case prototype

    public var title: String {
        switch self {
        case .production: return "Production app"
        case .research: return "Research"
        case .prototype: return "Quick app"
        }
    }

    /// Short line shown under the title, naming what the questions focus on.
    public var focusSummary: String {
        switch self {
        case .production: return "Security, scaling and failure handling"
        case .research: return "Method, assumptions and results"
        case .prototype: return "Main features and basic security"
        }
    }

    public var systemImage: String {
        switch self {
        case .production: return "server.rack"
        case .research: return "flask"
        case .prototype: return "bolt"
        }
    }

    /// Extra instructions appended to the quiz system prompt.
    public var focusInstructions: String {
        switch self {
        case .production:
            return """
            This project is a full-stack or backend app meant for production use by real users. Prefer questions an engineer must answer before shipping it: security (authentication and authorization checks, input validation, injection, secret handling, what an untrusted caller can do), scalability and performance (work per request, unbounded loops or queries, caching, concurrency and race conditions), and reliability (error handling, retries, timeouts, partial failures, data integrity). Ask what the code actually does in those situations, not general best practice.
            """
        case .research:
            return """
            This project is research code (experiments, analysis, data processing or models). Prefer questions about the method and its correctness: what is actually being computed or measured, assumptions baked into the code, how data is split, filtered or transformed, leakage or bias risks, randomness and reproducibility, edge cases in the data, and how results would change if a parameter or input changed. Ask what the code actually does, not what a paper would ideally do.
            """
        case .prototype:
            return """
            This project is a quick or vibe-coded app (prototype, demo or small personal tool). Prefer questions about its main features and how they behave for a user: what happens on the main flows, what the key functions do with typical and unusual input, and basic security mistakes that are easy to ship by accident (exposed keys, trusting user input, missing access checks). Keep questions practical; skip deep scaling concerns.
            """
        }
    }
}

/// The detected kind and the evidence for it, so the person can see why and change it.
public struct ProjectKindGuess: Equatable, Sendable {
    public let kind: ProjectKind
    public let signals: [String]
    public init(kind: ProjectKind, signals: [String]) { self.kind = kind; self.signals = signals }
    public var reason: String {
        signals.isEmpty ? "No strong signals found" : "Found " + signals.prefix(3).joined(separator: ", ")
    }
}

/// Guesses the project kind locally from file paths and recent chat text. Nothing is sent anywhere.
public enum ProjectKindDetector {
    private struct Rule { let label: String; let points: Int; let test: (String) -> Bool }

    private static func file(_ names: String...) -> (String) -> Bool {
        { path in names.contains((path as NSString).lastPathComponent.lowercased()) }
    }
    private static func ext(_ values: String...) -> (String) -> Bool {
        { path in values.contains((path as NSString).pathExtension.lowercased()) }
    }
    private static func folder(_ names: String...) -> (String) -> Bool {
        { path in
            let parts = path.lowercased().split(separator: "/").dropLast().map(String.init)
            return parts.contains { names.contains($0) }
        }
    }

    private static let productionPaths: [Rule] = [
        Rule(label: "a Dockerfile", points: 2, test: file("dockerfile", "docker-compose.yml", "docker-compose.yaml", "compose.yaml", "compose.yml")),
        Rule(label: "deploy config", points: 2, test: file("fly.toml", "vercel.json", "netlify.toml", "wrangler.toml", "procfile", "serverless.yml", "app.yaml", "render.yaml", "railway.json")),
        Rule(label: "infrastructure code", points: 2, test: { ext("tf")($0) || folder("k8s", "kubernetes", "helm", "terraform", "infra")($0) }),
        Rule(label: "CI workflows", points: 1, test: { $0.lowercased().contains(".github/workflows/") || file(".gitlab-ci.yml")($0) }),
        Rule(label: "database migrations", points: 2, test: { folder("migrations", "migrate", "alembic")($0) || file("schema.prisma")($0) }),
        Rule(label: "auth code", points: 2, test: { path in
            let name = (path as NSString).lastPathComponent.lowercased()
            return ["auth", "session", "login", "oauth", "jwt", "permission"].contains { name.contains($0) } || folder("auth")(path)
        }),
        Rule(label: "API routes", points: 1, test: folder("api", "routes", "controllers", "handlers", "middleware", "server")),
        Rule(label: "an .env.example", points: 1, test: file(".env.example", ".env.sample")),
        Rule(label: "tests", points: 1, test: { folder("test", "tests", "__tests__", "spec")($0) || $0.lowercased().contains(".test.") || $0.lowercased().contains("_test.") }),
    ]
    private static let researchPaths: [Rule] = [
        Rule(label: "notebooks", points: 3, test: ext("ipynb")),
        Rule(label: "experiment folders", points: 2, test: folder("experiments", "notebooks", "analysis", "eval", "evals", "benchmarks", "results")),
        Rule(label: "data folders", points: 1, test: folder("data", "datasets")),
        Rule(label: "LaTeX files", points: 2, test: ext("tex", "bib")),
        Rule(label: "R or Julia code", points: 2, test: ext("r", "rmd", "jl")),
        Rule(label: "data files", points: 1, test: ext("csv", "parquet", "h5", "npy", "npz", "pt", "ckpt")),
    ]
    private static let prototypePaths: [Rule] = []

    private static let productionWords = ["production", "prod ", "deploy", "real users", "customers", "scale", "scaling", "load balanc",
                                          "rate limit", "auth", "payment", "stripe", "migration", "postgres", "redis", "kubernetes", "uptime", "security"]
    private static let researchWords = ["experiment", "hypothesis", "dataset", "baseline", "ablation", "accuracy", "benchmark", "paper",
                                        "import torch", "import numpy", "import pandas", "sklearn", "matplotlib", "training", "evaluate", "statistic"]
    private static let prototypeWords = ["prototype", "quick", "mvp", "hackathon", "vibe", "demo", "toy", "just make", "simple app", "weekend", "side project"]

    /// - Parameters:
    ///   - paths: project-relative file paths (tracked files, changed files or transcript excerpt paths).
    ///   - text: recent chat messages and code excerpts.
    public static func detect(paths: [String], text: String) -> ProjectKindGuess {
        let lower = text.lowercased()
        func score(_ rules: [Rule], _ words: [String]) -> (Int, [String]) {
            var points = 0, labels: [String] = []
            for rule in rules where paths.contains(where: rule.test) { points += rule.points; labels.append(rule.label) }
            let hits = words.filter { lower.contains($0) }
            // Chat words count, but no more than paths can: people mention "deploy" in toy projects too.
            points += min(hits.count, 4)
            if !hits.isEmpty { labels.append("chat mentions of " + hits.prefix(2).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " and ")) }
            return (points, labels)
        }
        let (production, productionSignals) = score(productionPaths, productionWords)
        let (research, researchSignals) = score(researchPaths, researchWords)
        let (prototype, prototypeSignals) = score(prototypePaths, prototypeWords)
        if research >= 3, research > production, research >= prototype { return ProjectKindGuess(kind: .research, signals: researchSignals) }
        if production >= 4, production > research, production > prototype + 1 { return ProjectKindGuess(kind: .production, signals: productionSignals) }
        return ProjectKindGuess(kind: .prototype, signals: prototypeSignals.isEmpty && paths.count < 40 ? ["a small codebase"] : prototypeSignals)
    }
}
