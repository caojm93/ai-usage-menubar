import Foundation

struct GeminiSavedSession: Codable, Equatable, Sendable {
    let cookieHeader: String
    let source: String
    let updatedAt: Date
}

enum GeminiCredentialOrigin: Equatable, Sendable {
    case environment
    case saved(source: String)
    case discovered(source: String)

    var sourceLabel: String {
        switch self {
        case .environment:
            "GEMINI_COOKIE"
        case .saved(let source), .discovered(let source):
            source
        }
    }
}

struct GeminiResolvedCandidate: Equatable, Sendable {
    let cookieHeader: String
    let origin: GeminiCredentialOrigin
}

struct GeminiAuthStore: Sendable {
    static let sessionPath =
        "~/Library/Application Support/AI Usage/gemini-auth.json"
    static let environmentKey = "GEMINI_COOKIE"

    let environment: EnvironmentReading
    let files: TextFileAccessing
    let extractor: GeminiCookieExtracting
    let dateProvider: DateProviding

    init(
        environment: EnvironmentReading = ProcessEnvironmentReader(),
        files: TextFileAccessing = LocalTextFileAccessor(),
        extractor: GeminiCookieExtracting = SystemGeminiCookieExtractor(),
        dateProvider: DateProviding = SystemDateProvider()
    ) {
        self.environment = environment
        self.files = files
        self.extractor = extractor
        self.dateProvider = dateProvider
    }

    func loadStoredCandidates() -> [GeminiResolvedCandidate] {
        var results: [GeminiResolvedCandidate] = []
        var seen: Set<String> = []

        func append(_ header: String, origin: GeminiCredentialOrigin) {
            guard seen.insert(header).inserted else { return }
            results.append(GeminiResolvedCandidate(
                cookieHeader: header,
                origin: origin
            ))
        }

        if let rawEnv = environment.value(for: Self.environmentKey),
           let normalized = GeminiCookieNormalizer.normalizeManualInput(rawEnv) {
            append(normalized, origin: .environment)
        }

        if let saved = loadSavedSession(),
           GeminiCookieNormalizer.hasGoogleSessionCookies(saved.cookieHeader) {
            append(saved.cookieHeader, origin: .saved(source: saved.source))
        }

        return results
    }

    func loadCandidates(interactive: Bool = false) -> [GeminiResolvedCandidate] {
        var results = loadStoredCandidates()
        var seen = Set(results.map(\.cookieHeader))

        for candidate in extractor.candidates(interactive: interactive) {
            guard seen.insert(candidate.cookieHeader).inserted else { continue }
            results.append(GeminiResolvedCandidate(
                cookieHeader: candidate.cookieHeader,
                origin: .discovered(source: candidate.source)
            ))
        }

        return results
    }

    func loadSavedSession() -> GeminiSavedSession? {
        guard files.exists(Self.sessionPath),
              let text = try? files.readText(Self.sessionPath) else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let session = try? JSONDecoder().decode(
                  GeminiSavedSession.self,
                  from: data
              ),
              GeminiCookieNormalizer.hasGoogleSessionCookies(session.cookieHeader) else {
            return nil
        }
        return session
    }

    func saveSession(cookieHeader: String, source: String) throws {
        guard let normalized = GeminiCookieNormalizer.normalizeManualInput(cookieHeader) else {
            throw ProviderFailure(
                .authentication,
                "Invalid Gemini Cookie. Copy the Cookie header from gemini.google.com/usage."
            )
        }
        let payload = GeminiSavedSession(
            cookieHeader: normalized,
            source: source,
            updatedAt: dateProvider.now()
        )
        let data = try JSONEncoder().encode(payload)
        try files.writeText(
            Self.sessionPath,
            String(decoding: data, as: UTF8.self)
        )
    }

    func saveManualCookie(_ raw: String) throws {
        try saveSession(cookieHeader: raw, source: "Manual")
    }

    func clearSavedSession() {
        if files is LocalTextFileAccessor {
            try? FileManager.default.removeItem(atPath: expandHome(Self.sessionPath))
        } else if files.exists(Self.sessionPath) {
            try? files.writeText(Self.sessionPath, "")
        }
    }

    static func hasLocalInstallOrSessionIndicator(
        environment: EnvironmentReading = ProcessEnvironmentReader(),
        files: TextFileAccessing = LocalTextFileAccessor(),
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> Bool {
        if let rawEnv = environment.value(for: environmentKey),
           GeminiCookieNormalizer.normalizeManualInput(rawEnv) != nil {
            return true
        }
        let store = GeminiAuthStore(
            environment: environment,
            files: files,
            extractor: EmptyGeminiCookieExtractor()
        )
        if store.loadSavedSession() != nil {
            return true
        }
        let fm = FileManager.default
        for parent in [
            "\(homeDirectory)/Library/HTTPStorages",
            "\(homeDirectory)/Library/WebKit",
            "\(homeDirectory)/Library/Containers"
        ] {
            if let entries = try? fm.contentsOfDirectory(atPath: parent),
               entries.contains(where: { $0.localizedCaseInsensitiveContains("gemini") }) {
                return true
            }
        }
        return false
    }
}

private struct EmptyGeminiCookieExtractor: GeminiCookieExtracting {
    func candidates(interactive: Bool) -> [GeminiCookieCandidate] { [] }
}
