import Foundation

actor GeminiProvider: UsageProvider {
    nonisolated let id: ProviderID = .gemini

    private let authStore: GeminiAuthStore
    private let client: GeminiUsageClient
    private let dateProvider: DateProviding
    private var rateLimitedUntil: Date?

    init(
        authStore: GeminiAuthStore = GeminiAuthStore(),
        client: GeminiUsageClient = GeminiUsageClient(),
        dateProvider: DateProviding = SystemDateProvider()
    ) {
        self.authStore = authStore
        self.client = client
        self.dateProvider = dateProvider
    }

    func fetch() async throws -> ProviderSnapshot {
        let now = dateProvider.now()
        if let until = rateLimitedUntil {
            if now < until {
                throw ProviderFailure(
                    .rateLimited,
                    "Gemini is rate limited. Try again later.",
                    retryAt: until
                )
            }
            rateLimitedUntil = nil
        }

        let candidates = authStore.loadCandidates(interactive: false)
        guard !candidates.isEmpty else {
            throw ProviderFailure(
                .authentication,
                "Not logged in to Gemini. Import your login or paste a Cookie in Settings."
            )
        }

        var sawSignedOut = false
        var lastTransientFailure: ProviderFailure?

        for candidate in candidates {
            switch await client.fetchUsage(cookieHeader: candidate.cookieHeader, now: now) {
            case .success(let snapshot):
                rateLimitedUntil = nil
                if case .discovered(let source) = candidate.origin {
                    try? authStore.saveSession(
                        cookieHeader: candidate.cookieHeader,
                        source: source
                    )
                }
                return snapshot

            case .signedOut:
                sawSignedOut = true
                continue

            case .rateLimited(let retryAt):
                rateLimitedUntil = retryAt
                throw ProviderFailure(
                    .rateLimited,
                    "Gemini is rate limited. Try again later.",
                    retryAt: retryAt
                )

            case .verificationRequired:
                throw ProviderFailure(
                    .transient,
                    "Google requires browser verification. Open gemini.google.com/usage in your browser, then refresh."
                )

            case .noQuotaWindows:
                throw ProviderFailure(
                    .transient,
                    "This Google account reports no Gemini usage limits."
                )

            case .invalidResponse:
                throw ProviderFailure(
                    .invalidResponse,
                    "Gemini usage response changed."
                )

            case .unavailable:
                lastTransientFailure = ProviderFailure(
                    .transient,
                    "Gemini could not be reached."
                )
                continue
            }
        }

        if let lastTransientFailure {
            throw lastTransientFailure
        }
        if sawSignedOut {
            throw ProviderFailure(
                .authentication,
                "Gemini session expired. Import your login or paste a Cookie in Settings."
            )
        }
        throw ProviderFailure(
            .authentication,
            "Not logged in to Gemini. Import your login or paste a Cookie in Settings."
        )
    }

    /// Triggered explicitly by the user from Settings: interactively discovers
    /// Gemini desktop or browser cookies, validates against `UsagePageQuery`,
    /// saves the working session privately, and returns the matched source.
    static func importInteractiveLogin(
        authStore: GeminiAuthStore = GeminiAuthStore(),
        client: GeminiUsageClient = GeminiUsageClient(),
        dateProvider: DateProviding = SystemDateProvider()
    ) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let candidates = authStore.extractor.candidates(interactive: true)
            guard !candidates.isEmpty else {
                throw ProviderFailure(
                    .authentication,
                    "No signed-in Gemini session found in Gemini.app or browsers."
                )
            }

            let now = dateProvider.now()
            var sawSignedOut = false
            var lastFailure: ProviderFailure?

            for candidate in candidates {
                switch await client.fetchUsage(
                    cookieHeader: candidate.cookieHeader,
                    now: now
                ) {
                case .success:
                    try authStore.saveSession(
                        cookieHeader: candidate.cookieHeader,
                        source: candidate.source
                    )
                    return candidate.source

                case .signedOut:
                    sawSignedOut = true

                case .noQuotaWindows:
                    lastFailure = ProviderFailure(
                        .transient,
                        "This Google account reports no Gemini usage limits."
                    )

                case .verificationRequired:
                    throw ProviderFailure(
                        .transient,
                        "Google requires browser verification. Open gemini.google.com/usage in your browser, then refresh."
                    )

                case .rateLimited(let retryAt):
                    throw ProviderFailure(
                        .rateLimited,
                        "Gemini is rate limited. Try again later.",
                        retryAt: retryAt
                    )

                case .invalidResponse:
                    lastFailure = ProviderFailure(
                        .invalidResponse,
                        "Gemini usage response changed."
                    )

                case .unavailable:
                    lastFailure = ProviderFailure(
                        .transient,
                        "Gemini could not be reached."
                    )
                }
            }

            if let lastFailure {
                throw lastFailure
            }
            if sawSignedOut {
                throw ProviderFailure(
                    .authentication,
                    "Gemini session expired. Sign in at gemini.google.com/usage and try again."
                )
            }
            throw ProviderFailure(
                .authentication,
                "No signed-in Gemini session found in Gemini.app or browsers."
            )
        }.value
    }
}
