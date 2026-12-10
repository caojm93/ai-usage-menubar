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

        var state = ProbeState()

        // 1. Fast path: try saved/env session first without touching browser DBs.
        for candidate in authStore.loadStoredCandidates() {
            if let snapshot = try await probe(candidate, now: now, state: &state) {
                return snapshot
            }
        }

        // 2. Fallback: lazily scan local zero-prompt / already-authorized sources.
        for discovered in authStore.extractor.lazyCandidates(interactive: false) {
            if let snapshot = try await probe(
                GeminiResolvedCandidate(
                    cookieHeader: discovered.cookieHeader,
                    origin: .discovered(source: discovered.source)
                ),
                now: now,
                state: &state
            ) {
                return snapshot
            }
        }

        if let lastDataFailure = state.lastDataFailure {
            throw lastDataFailure
        }
        if let lastTransientFailure = state.lastTransientFailure {
            throw lastTransientFailure
        }
        if state.sawSignedOut {
            throw ProviderFailure(
                .authentication,
                "Gemini session expired. Import your login or paste a Cookie in Settings."
            )
        }
        if !state.sawAnyCandidate {
            throw ProviderFailure(
                .authentication,
                "Not logged in to Gemini. Import your login or paste a Cookie in Settings."
            )
        }
        throw ProviderFailure(
            .authentication,
            "Not logged in to Gemini. Import your login or paste a Cookie in Settings."
        )
    }

    private struct ProbeState {
        var sawAnyCandidate = false
        var sawSignedOut = false
        var lastTransientFailure: ProviderFailure?
        var lastDataFailure: ProviderFailure?
        var seenHeaders: Set<String> = []
    }

    private func probe(
        _ candidate: GeminiResolvedCandidate,
        now: Date,
        state: inout ProbeState
    ) async throws -> ProviderSnapshot? {
        guard state.seenHeaders.insert(candidate.cookieHeader).inserted else { return nil }
        state.sawAnyCandidate = true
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
            state.sawSignedOut = true
            return nil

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
            state.lastDataFailure = ProviderFailure(
                .transient,
                "This Google account reports no Gemini usage limits."
            )
            return nil

        case .invalidResponse(let detail):
            state.lastDataFailure = Self.invalidResponseFailure(detail)
            return nil

        case .unavailable:
            state.lastTransientFailure = ProviderFailure(
                .transient,
                "Gemini could not be reached."
            )
            return nil
        }
    }

    /// Triggered explicitly by the user from Settings: lazily discovers Gemini
    /// desktop or browser cookies, stopping at the very first working session
    /// so unrelated browsers never trigger additional Keychain prompts.
    static func importInteractiveLogin(
        authStore: GeminiAuthStore = GeminiAuthStore(),
        client: GeminiUsageClient = GeminiUsageClient(),
        dateProvider: DateProviding = SystemDateProvider()
    ) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            try await KeychainPromptScope.$trigger.withValue("gemini_interactive_import") {
                try await KeychainPromptScope.$provider.withValue(ProviderID.gemini.rawValue) {
                    let now = dateProvider.now()
                    var sawAnyCandidate = false
                    var sawSignedOut = false
                    var lastFailure: ProviderFailure?

                    for candidate in authStore.extractor.lazyCandidates(interactive: true) {
                        sawAnyCandidate = true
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

                        case .invalidResponse(let detail):
                            lastFailure = GeminiProvider.invalidResponseFailure(detail)

                        case .unavailable:
                            if lastFailure == nil {
                                lastFailure = ProviderFailure(
                                    .transient,
                                    "Gemini could not be reached."
                                )
                            }
                        }
                    }

                    if !sawAnyCandidate {
                        throw ProviderFailure(
                            .authentication,
                            "No signed-in Gemini session found in Gemini.app or browsers."
                        )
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
                }
            }
        }.value
    }

    /// `detail` (e.g. `HTTP 400`, `GraphQL: …`) is appended so a screenshot
    /// of the error tells exactly what Google answered.
    static func invalidResponseFailure(_ detail: String) -> ProviderFailure {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ProviderFailure(.invalidResponse, "Gemini usage response changed.")
        }
        return ProviderFailure(
            .invalidResponse,
            "Gemini usage response changed (\(trimmed))."
        )
    }
}
