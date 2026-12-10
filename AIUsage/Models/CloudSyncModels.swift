import Foundation

enum CloudSyncRole: String, Codable, CaseIterable, Identifiable, Sendable {
    case collector, viewer, hybrid

    var id: Self { self }

    var title: String {
        switch self {
        case .collector: L10n.tr("Collect this Mac’s usage")
        case .viewer: L10n.tr("View remote usage")
        case .hybrid: L10n.tr("Collect and view usage")
        }
    }
}

struct CloudSyncDevice: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let role: CloudSyncRole
    let lastSeenAt: Date?
    let signedOutAt: Date?
    let providers: [CloudSyncSample]

    func state(for provider: ProviderID, now: Date) -> ProviderState? {
        guard let sample = providers.first(where: { $0.provider == provider.rawValue }) else {
            return nil
        }
        return sample.state(for: provider, now: now, lastSeenAt: lastSeenAt, isSignedOut: signedOutAt != nil)
    }
}

struct CloudSyncDashboard: Decodable, Sendable {
    struct Rules: Decodable, Sendable {
        let timeZone: String
        let quietHours: Bool

        func quiet(at date: Date) -> Bool {
            guard quietHours, let zone = TimeZone(identifier: timeZone) else { return false }
            let local = Calendar(identifier: .gregorian).dateComponents(in: zone, from: date)
            let minuteOfDay = (local.hour ?? 0) * 60 + (local.minute ?? 0)
            return !(570..<1290).contains(minuteOfDay)
        }
    }

    let rules: Rules
    let monitorDeviceId: String?
    let devices: [CloudSyncDevice]
    let alerts: [CloudSyncAlert]
}

struct CloudSyncAlert: Decodable, Identifiable, Sendable {
    let id: Int
    let deviceName: String
    let provider: String
    let type: String
    let usedPercent: Double?
    let createdAt: Date
    let cycle: Date

    func canNotify(at now: Date, rules: CloudSyncDashboard.Rules) -> Bool {
        guard now.timeIntervalSince(createdAt) < 24 * 60 * 60 else { return false }
        switch type {
        case "low48", "low24": return now < cycle && !rules.quiet(at: now)
        case "high", "critical": return now < cycle
        default: return true
        }
    }

    var title: String {
        switch type {
        case "high", "critical": L10n.tr("Weekly usage is high")
        case "low48", "low24": L10n.tr("Weekly usage is low")
        case "authentication": L10n.tr("Agent sign-in required")
        default: L10n.tr("Collector is offline")
        }
    }

    var detail: String {
        let reading = usedPercent.map {
            $0.formatted(.number.precision(.fractionLength(0))) + "%"
        }
        return [deviceName, ProviderID(rawValue: provider)?.displayName, reading]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

struct CloudSyncSample: Codable, Sendable {
    let provider: String
    let attemptedAt: Date
    let fetchedAt: Date?
    let failure: String?
    let windows: [Window]
    let billing: Billing?
    let resets: Resets?

    struct Window: Codable, Sendable {
        let kind: String
        let usedPercent: Double
        let startsAt: Date?
        let resetsAt: Date?

        init(_ quota: QuotaWindow) {
            kind = quota.kind.rawValue
            usedPercent = quota.usedPercent
            startsAt = quota.startsAt
            resetsAt = quota.resetsAt
        }

        var quota: QuotaWindow? {
            guard let kind = QuotaKind(rawValue: kind) else { return nil }
            return QuotaWindow(kind: kind, usedPercent: usedPercent, resetsAt: resetsAt, startsAt: startsAt)
        }
    }

    struct Billing: Codable, Equatable, Sendable {
        let kind: String
        var usedAmount: Double?
        var limitAmount: Double?
        var currencyCode: String?
        var remainingCredits: Int?
        var usdValue: Double?

        init(_ value: BillingUsage) {
            switch value {
            case let .boundedSpend(used, limit, currency):
                kind = "bounded"
                usedAmount = used.isFinite ? used : nil
                limitAmount = limit.isFinite ? limit : nil
                currencyCode = currency
            case let .unboundedSpend(used, currency):
                kind = "unbounded"
                usedAmount = used.isFinite ? used : nil
                currencyCode = currency
            case let .flexCreditBalance(remaining, usd):
                kind = "credits"
                remainingCredits = remaining
                usdValue = usd.isFinite ? usd : nil
            }
        }

        var usage: BillingUsage? {
            switch (kind, usedAmount, limitAmount, currencyCode, remainingCredits, usdValue) {
            case let ("bounded", used?, limit?, currency?, _, _):
                .boundedSpend(usedAmount: used, limitAmount: limit, currencyCode: currency)
            case let ("unbounded", used?, _, currency?, _, _):
                .unboundedSpend(usedAmount: used, currencyCode: currency)
            case let ("credits", _, _, _, remaining?, usd?):
                .flexCreditBalance(remainingCredits: remaining, usdValue: usd)
            default: nil
            }
        }
    }

    struct Resets: Codable, Equatable, Sendable {
        let availableCount: Int
        let expirations: [Date]
    }

    init(state: ProviderState, attemptedAt: Date) {
        provider = state.provider.rawValue
        self.attemptedAt = attemptedAt
        fetchedAt = state.snapshot?.fetchedAt
        failure = state.failure?.kind.rawValue
        var seen: Set<QuotaKind> = []
        windows = (state.snapshot?.windows ?? []).compactMap { window in
            guard (-1_000...1_000_000).contains(window.usedPercent),
                  seen.insert(window.kind).inserted else { return nil }
            return Window(window)
        }
        billing = state.snapshot?.billingUsage.map(Billing.init)
        resets = state.snapshot?.resets.map {
            Resets(availableCount: $0.availableCount, expirations: Array($0.expirations.prefix(100)))
        }
    }

    func materiallyDiffers(from previous: CloudSyncSample) -> Bool {
        guard provider == previous.provider, failure == previous.failure,
              (fetchedAt == nil) == (previous.fetchedAt == nil),
              windows.count == previous.windows.count, billing == previous.billing, resets == previous.resets else {
            return true
        }
        if failure == ProviderFailureKind.authentication.rawValue && attemptedAt != previous.attemptedAt {
            return true
        }
        return zip(windows, previous.windows).contains { current, prior in
            current.kind != prior.kind || abs(current.usedPercent - prior.usedPercent) >= 1 ||
                Self.changedCycle(current.resetsAt, prior.resetsAt)
        }
    }

    private static func changedCycle(_ current: Date?, _ previous: Date?) -> Bool {
        switch (current, previous) {
        case let (current?, previous?): abs(current.timeIntervalSince(previous)) > 120
        case (nil, nil): false
        default: true
        }
    }

    func state(for provider: ProviderID, now: Date, lastSeenAt: Date?, isSignedOut: Bool) -> ProviderState {
        let snapshot = fetchedAt.map {
            ProviderSnapshot(
                provider: provider, planName: nil, windows: windows.compactMap(\.quota),
                billingUsage: billing?.usage,
                resets: resets.map { UsageResets(availableCount: $0.availableCount, expirations: $0.expirations) },
                fetchedAt: $0
            )
        }
        let problem: ProviderFailure?
        switch failure {
        case _ where isSignedOut:
            problem = ProviderFailure(.transient, L10n.tr("This Mac is signed out of cloud sync."))
        case "authentication":
            problem = ProviderFailure(.authentication, L10n.tr("Sign in again on the collector Mac."))
        case let failure?:
            problem = ProviderFailure(
                ProviderFailureKind(rawValue: failure) ?? .transient,
                L10n.tr("The collector could not refresh this provider.")
            )
        case nil:
            if let fetchedAt, now.timeIntervalSince(fetchedAt) > 90 * 60 ||
                lastSeenAt.map({ now.timeIntervalSince($0) > 45 * 60 }) == true {
                problem = ProviderFailure(.transient, L10n.tr("This remote reading is out of date."))
            } else {
                problem = nil
            }
        }
        return ProviderState(provider: provider, snapshot: snapshot, failure: problem)
    }
}
