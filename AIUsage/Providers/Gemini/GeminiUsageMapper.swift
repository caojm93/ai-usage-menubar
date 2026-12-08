import Foundation

enum GeminiParsedPayload: Equatable, Sendable {
    case snapshot(ProviderSnapshot)
    case signedOut
    case tryNextAccount
    case noQuotaWindows
    case invalidResponse
}

enum GeminiUsageMapper {
    private static let sessionLength: TimeInterval = 5 * 3_600
    private static let weekLength: TimeInterval = 7 * 86_400

    static func parse(_ data: Data, now: Date) -> GeminiParsedPayload {
        guard let rawText = String(data: data, encoding: .utf8) else {
            return .invalidResponse
        }

        var trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalidResponse
        }
        if trimmed.hasPrefix("<") {
            return .signedOut
        }
        if trimmed.hasPrefix(")]}'") {
            trimmed = String(trimmed.dropFirst(4))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard let jsonData = trimmed.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: jsonData) else {
            return .invalidResponse
        }

        let envelopes: [[String: Any]]
        if let list = root as? [Any] {
            envelopes = list.compactMap { $0 as? [String: Any] }
        } else if let single = root as? [String: Any] {
            envelopes = [single]
        } else {
            return .invalidResponse
        }

        guard let matchingEnvelope = envelopes.first(where: { envelope in
            guard let dataObject = envelope["data"] as? [String: Any] else {
                return false
            }
            return dataObject.keys.contains("viewer")
        }),
              let dataObject = matchingEnvelope["data"] as? [String: Any] else {
            return .invalidResponse
        }

        if dataObject["viewer"] is NSNull {
            return .signedOut
        }
        guard let viewer = dataObject["viewer"] as? [String: Any],
              let rpcs = viewer["rpcs"] as? [String: Any],
              rpcs.keys.contains("getUsageInfo") else {
            return .invalidResponse
        }

        if rpcs["getUsageInfo"] is NSNull {
            if isAccountPermissionDenied(errors: matchingEnvelope["errors"]) {
                return .tryNextAccount
            }
            return .invalidResponse
        }

        guard let usageInfo = rpcs["getUsageInfo"] as? [String: Any],
              let rawPools = usageInfo["pools"] as? [Any] else {
            return .invalidResponse
        }

        let pools = rawPools.compactMap { $0 as? [String: Any] }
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

        let plan = planName(from: usageInfo["subscriptionTier"])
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
        guard let fraction = ProviderParsing.double(pool["percentageUsed"]),
              fraction.isFinite,
              fraction >= 0 else {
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
