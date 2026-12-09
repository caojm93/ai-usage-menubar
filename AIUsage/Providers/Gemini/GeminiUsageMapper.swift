import Foundation

enum GeminiParsedPayload: Equatable, Sendable {
    case snapshot(ProviderSnapshot)
    case signedOut
    case tryNextAccount
    case noQuotaWindows
    /// `detail` is a short, non-sensitive diagnostic shown to the user
    /// (e.g. `not JSON`, `no usage data`, or the first GraphQL error).
    case invalidResponse(String)
}

enum GeminiUsageMapper {
    private static let sessionLength: TimeInterval = 5 * 3_600
    private static let weekLength: TimeInterval = 7 * 86_400

    static func parse(_ data: Data, now: Date) -> GeminiParsedPayload {
        guard let rawText = String(data: data, encoding: .utf8) else {
            return .invalidResponse("not UTF-8")
        }

        var trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalidResponse("empty body")
        }
        if trimmed.hasPrefix("<") {
            return .signedOut
        }
        if trimmed.hasPrefix(")]}'") {
            trimmed = String(trimmed.dropFirst(4))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let envelopes = extractEnvelopes(from: trimmed)
        guard !envelopes.isEmpty else {
            return .invalidResponse("not JSON")
        }

        // Batched / streamed replies may split `data` and `errors` across
        // several chunks, so look at every chunk before deciding.
        var mergedPools: [[String: Any]] = []
        var sawUsageInfo = false
        var subscriptionTier: Any?
        var sawNullViewer = false
        var sawNullUsage = false
        var permissionDenied = false
        var firstErrorMessage: String?

        for envelope in envelopes {
            if firstErrorMessage == nil {
                firstErrorMessage = ProviderParsing.array(envelope["errors"])
                    .compactMap { ProviderParsing.string($0["message"]) }
                    .first { !$0.isEmpty }
            }
            if isAccountPermissionDenied(errors: envelope["errors"]) {
                permissionDenied = true
            }
            guard let dataObject = envelope["data"] as? [String: Any] else { continue }
            if dataObject["viewer"] is NSNull {
                sawNullViewer = true
                continue
            }
            guard let viewer = dataObject["viewer"] as? [String: Any],
                  let rpcs = viewer["rpcs"] as? [String: Any] else {
                continue
            }
            if let info = rpcs["getUsageInfo"] as? [String: Any] {
                sawUsageInfo = true
                if subscriptionTier == nil, let tier = info["subscriptionTier"] {
                    subscriptionTier = tier
                }
                mergedPools.append(contentsOf: ProviderParsing.array(info["pools"]))
            } else if rpcs["getUsageInfo"] is NSNull {
                sawNullUsage = true
            }
        }

        guard sawUsageInfo else {
            if permissionDenied {
                return .tryNextAccount
            }
            if sawNullViewer {
                return .signedOut
            }
            if let firstErrorMessage {
                return .invalidResponse("GraphQL: " + shortened(firstErrorMessage))
            }
            return .invalidResponse(sawNullUsage ? "usage null" : "no usage data")
        }

        let pools = mergedPools
        var windows: [QuotaWindow] = []

        if let session = parsePool(
            pools,
            poolType: "GXU_FIVE_HOURLY",
            kind: .session,
            length: sessionLength
        ) {
            windows.append(session)
        }
        if let weekly = parsePool(
            pools,
            poolType: "GXU_WEEKLY",
            kind: .weekly,
            length: weekLength
        ) {
            windows.append(weekly)
        }

        guard !windows.isEmpty else {
            return .noQuotaWindows
        }

        let plan = planName(from: subscriptionTier)
        return .snapshot(ProviderSnapshot(
            provider: .gemini,
            planName: plan,
            windows: windows,
            fetchedAt: now
        ))
    }

    static func planName(from rawValue: Any?) -> String? {
        guard let raw = ProviderParsing.string(rawValue)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }

        switch raw.uppercased() {
        case "TIER1", "PRO", "AI_PRO", "GOOGLE_ONE_AI_PREMIUM":
            return "Google AI Pro"
        case "TIER2", "ULTRA", "AI_ULTRA":
            return "Google AI Ultra"
        case "PLUS", "AI_PLUS", "GOOGLE_ONE_AI_PLUS":
            return "Google AI Plus"
        case "FREE", "TIER0":
            return "Free"
        case "UNRECOGNIZED", "UNSPECIFIED", "SUBSCRIPTION_TIER_UNSPECIFIED":
            return nil
        default:
            let lower = raw.lowercased()
            if lower.contains("ultra") {
                return "Google AI Ultra"
            }
            if lower.contains("pro") || lower.contains("premium") {
                return "Google AI Pro"
            }
            if lower.contains("plus") {
                return "Google AI Plus"
            }
            return nil
        }
    }

    private static func parsePool(
        _ pools: [[String: Any]],
        poolType: String,
        kind: QuotaKind,
        length: TimeInterval
    ) -> QuotaWindow? {
        guard let pool = pools.first(where: {
            ProviderParsing.string($0["poolType"]) == poolType
        }) else {
            return nil
        }
        // proto3 JSON drops zero-valued fields, so an untouched pool arrives
        // without `percentageUsed`; that means 0 % used, not "unknown".
        let fraction: Double
        if pool["percentageUsed"] == nil || pool["percentageUsed"] is NSNull {
            fraction = 0
        } else if let parsed = ProviderParsing.double(pool["percentageUsed"]),
                  parsed.isFinite,
                  parsed >= 0 {
            fraction = parsed
        } else {
            return nil
        }

        let usedPercent = min(max(fraction * 100, 0), 100)
        let gxu = ProviderParsing.object(pool["gxu"])
        let rawReset = gxu?["windowRefreshesAt"] ?? pool["windowRefreshesAt"]
        let resetsAt = ProviderParsing.date(rawReset)

        return QuotaWindow(
            kind: kind,
            usedPercent: usedPercent,
            resetsAt: resetsAt,
            startsAt: ProviderParsing.windowStart(endingAt: resetsAt, length: length)
        )
    }

    /// Parses standard JSON (`[{…}]` / `{…}`) and falls back to extracting
    /// newline-delimited or prefix-guarded JSON chunks when present.
    private static func extractEnvelopes(from trimmed: String) -> [[String: Any]] {
        if let jsonData = trimmed.data(using: .utf8),
           let root = try? JSONSerialization.jsonObject(with: jsonData) {
            let direct = flattenEnvelopes(root)
            if !direct.isEmpty {
                return direct
            }
        }

        if let bracket = trimmed.firstIndex(where: { $0 == "[" || $0 == "{" }) {
            let slice = String(trimmed[bracket...])
            if let data = slice.data(using: .utf8),
               let root = try? JSONSerialization.jsonObject(with: data) {
                let parsed = flattenEnvelopes(root)
                if !parsed.isEmpty {
                    return parsed
                }
            }
        }

        var chunks: [[String: Any]] = []
        for rawLine in trimmed.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("{") || line.hasPrefix("["),
                  let data = line.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) else {
                continue
            }
            chunks.append(contentsOf: flattenEnvelopes(root))
        }
        return chunks
    }

    /// Accepts `{…}`, `[{…}, {…}]`, and nested `[[{…}]]` chunk layouts.
    private static func flattenEnvelopes(_ root: Any) -> [[String: Any]] {
        if let single = root as? [String: Any] {
            return [single]
        }
        guard let list = root as? [Any] else { return [] }
        return list.flatMap { item -> [[String: Any]] in
            if let object = item as? [String: Any] { return [object] }
            if let nested = item as? [Any] {
                return nested.compactMap { $0 as? [String: Any] }
            }
            return []
        }
    }

    private static func shortened(_ message: String) -> String {
        let singleLine = message
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return singleLine.count > 80 ? String(singleLine.prefix(80)) + "…" : singleLine
    }

    private static func isAccountPermissionDenied(errors rawErrors: Any?) -> Bool {
        let errors = ProviderParsing.array(rawErrors)
        let usageErrors = errors.filter { error in
            guard let path = error["path"] as? [Any] else { return false }
            let segments = path.compactMap { $0 as? String }
            return segments == ["viewer", "rpcs", "getUsageInfo"]
        }
        guard !usageErrors.isEmpty else { return false }

        return usageErrors.allSatisfy { error in
            guard let extensions = ProviderParsing.object(error["extensions"]),
                  let status = ProviderParsing.object(extensions["status"]),
                  let code = ProviderParsing.double(status["code"]) else {
                return false
            }
            let intCode = Int(code)
            return intCode == 7 || intCode == 16
        }
    }
}
