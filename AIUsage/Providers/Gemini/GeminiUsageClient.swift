import Foundation

enum GeminiUsageOutcome: Equatable, Sendable {
    case success(ProviderSnapshot)
    case signedOut
    case noQuotaWindows
    case verificationRequired
    case rateLimited(retryAt: Date)
    case invalidResponse
    case unavailable
}

struct GeminiUsageClient: Sendable {
    static let baseOrigin = "https://gemini.google.com"
    static let executeQueryPath =
        "/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery"
    static let accountPrefixes = ["", "/u/1", "/u/2", "/u/3"]
    static let querySignature =
        "2/dWbCvkVB0X16r9NPnxifeOAAqdCqMf0xeWvau9yPy7g="
    static let queryVariables =
        #"{"g1Request":{"entrypoints":["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"]},"workspaceRequest":{"recommendationsForSurfaceRequests":[]}}"#
    static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 " +
        "(KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36"

    let http: HTTPClient

    init(http: HTTPClient = URLSessionHTTPClient()) {
        self.http = http
    }

    static func queryURL(prefix: String = "") -> URL? {
        let encodedSignature = encodeQueryComponent(querySignature)
        let encodedVariables = encodeQueryComponent(queryVariables)
        let raw =
            "\(baseOrigin)\(prefix)\(executeQueryPath)" +
            "?query_signature=\(encodedSignature)&variables=\(encodedVariables)"
        return URL(string: raw)
    }

    func fetchUsage(cookieHeader: String, now: Date) async -> GeminiUsageOutcome {
        for prefix in Self.accountPrefixes {
            guard var currentURL = Self.queryURL(prefix: prefix) else {
                return .invalidResponse
            }

            var redirectCount = 0
            followLoop: while true {
                guard let response = try? await http.send(HTTPRequest(
                    method: .get,
                    url: currentURL,
                    headers: [
                        "Accept": "application/json",
                        "Cookie": cookieHeader,
                        "Referer": "\(Self.baseOrigin)/usage",
                        "User-Agent": Self.userAgent
                    ],
                    followsRedirects: false
                )) else {
                    return .unavailable
                }

                if [301, 302, 303, 307, 308].contains(response.statusCode) {
                    let location = response.header("Location") ?? ""
                    if Self.isGoogleSorryRedirect(location) {
                        return .verificationRequired
                    }
                    if Self.isSignInRedirect(location) {
                        return .signedOut
                    }
                    if redirectCount < 2,
                       let sameOriginTarget = Self.sameOriginQueryRedirect(
                           from: currentURL,
                           location: location
                       ) {
                        redirectCount += 1
                        currentURL = sameOriginTarget
                        continue followLoop
                    }
                    return .unavailable
                }

                switch response.statusCode {
                case 200:
                    switch GeminiUsageMapper.parse(response.body, now: now) {
                    case .snapshot(let snapshot):
                        return .success(snapshot)
                    case .tryNextAccount:
                        break followLoop
                    case .signedOut:
                        return .signedOut
                    case .noQuotaWindows:
                        return .noQuotaWindows
                    case .invalidResponse:
                        return .invalidResponse
                    }
                case 401, 403:
                    return .signedOut
                case 429:
                    return .rateLimited(
                        retryAt: ProviderParsing.retryDate(from: response, now: now)
                    )
                case 408, 500...:
                    return .unavailable
                default:
                    return .invalidResponse
                }
            }
        }

        return .signedOut
    }

    private static func isGoogleSorryRedirect(_ location: String) -> Bool {
        location.range(
            of: #"^https:\/\/(?:www\.)?google\.com\/sorry(?:\/|[?#]|$)"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    private static func isSignInRedirect(_ location: String) -> Bool {
        location.range(
            of: #"^https:\/\/accounts\.google\.com(?:\/|$)"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil || location.localizedCaseInsensitiveContains("ServiceLogin")
    }

    private static func sameOriginQueryRedirect(
        from current: URL,
        location: String
    ) -> URL? {
        guard !location.isEmpty,
              let resolved = URL(string: location, relativeTo: current)?.absoluteURL,
              resolved.scheme?.lowercased() == "https",
              resolved.host?.lowercased() == "gemini.google.com",
              resolved.port == nil || resolved.port == 443,
              resolved.user == nil,
              resolved.password == nil,
              resolved.path.hasSuffix(executeQueryPath) else {
            return nil
        }
        return resolved
    }

    private static func encodeQueryComponent(_ value: String) -> String {
        let allowed = Set(
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8
        )
        return value.utf8.map { byte in
            allowed.contains(byte)
                ? String(UnicodeScalar(byte))
                : String(format: "%%%02X", byte)
        }.joined()
    }
}
