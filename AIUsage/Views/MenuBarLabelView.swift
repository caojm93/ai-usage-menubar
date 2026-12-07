import SwiftUI

struct MenuBarPresentation: Equatable, Sendable {
    let valueText: String?
    let accessibilityLabel: String
    let showsStaleIndicator: Bool
    let showsRiskIndicator: Bool

    init(reading: MenuBarReading) {
        let provider = reading.provider.displayName
        let subject = "\(provider) \(reading.metric.title)"
        let isChinese = L10n.isChinese
        let label: String
        switch reading.value {
        case .percentage(let percent):
            let rounded = Int(percent.rounded())
            valueText = "\(rounded)%"
            if isChinese {
                let value = "\(reading.displayMode.valueSuffix) \(rounded)%"
                label = reading.isStale
                    ? "\(subject) \(value)，数据未更新"
                    : "\(subject) \(value)"
            } else {
                let value =
                    "\(rounded) percent \(reading.displayMode.valueSuffix)"
                label = reading.isStale
                    ? "\(subject) \(value), stale"
                    : "\(subject) \(value)"
            }
        case let .money(amount, currencyCode):
            let formatted = Self.currency(amount, code: currencyCode)
            valueText = formatted
            if isChinese {
                let qualifier = reading.displayMode == .used ? "已消费" : "剩余"
                label = reading.isStale
                    ? "\(subject) \(qualifier) \(formatted)，数据未更新"
                    : "\(subject) \(qualifier) \(formatted)"
            } else {
                let qualifier = reading.displayMode == .used ? "spent" : "left"
                label = reading.isStale
                    ? "\(subject) \(formatted) \(qualifier), stale"
                    : "\(subject) \(formatted) \(qualifier)"
            }
        case let .credits(remaining, usdValue):
            let formatted = Self.currency(usdValue, code: "USD")
            valueText = formatted
            if isChinese {
                let detail = "剩余 \(remaining) 积分，价值 \(formatted)"
                label = reading.isStale
                    ? "\(subject) \(detail)，数据未更新"
                    : "\(subject) \(detail)"
            } else {
                let detail = "\(remaining) credits left, worth \(formatted)"
                label = reading.isStale
                    ? "\(subject) \(detail), stale"
                    : "\(subject) \(detail)"
            }
        case let .resets(available):
            valueText = "↻\(available)"
            if isChinese {
                let detail = "\(available) 次额度重置可用"
                label = reading.isStale
                    ? "\(provider) \(detail)，数据未更新"
                    : "\(provider) \(detail)"
            } else {
                let detail = available == 1
                    ? "1 usage limit reset available"
                    : "\(available) usage limit resets available"
                label = reading.isStale
                    ? "\(provider) \(detail), stale"
                    : "\(provider) \(detail)"
            }
        }
        if isChinese {
            accessibilityLabel = reading.isAtRisk
                ? "\(label)，按当前速度将在重置前耗尽"
                : label
        } else {
            accessibilityLabel = reading.isAtRisk
                ? "\(label), runs out before reset at this pace"
                : label
        }
        showsRiskIndicator = reading.isAtRisk
        showsStaleIndicator = reading.isStale
    }

    private static let currencyFormatterCache = MenuBarCurrencyFormatterCache()

    private static func currency(_ amount: Double, code: String) -> String {
        let locale = L10n.effectiveLanguage.resolvedLocale
        return currencyFormatterCache.format(
            amount,
            code: code,
            locale: locale
        ) ?? "\(amount.formatted(.number.precision(.fractionLength(0...2)))) \(code)"
    }
}

private final class MenuBarCurrencyFormatterCache: @unchecked Sendable {
    private struct Key: Hashable {
        let localeIdentifier: String
        let currencyCode: String
    }

    private let lock = NSLock()
    private var formatters: [Key: NumberFormatter] = [:]

    func format(_ amount: Double, code: String, locale: Locale) -> String? {
        let key = Key(
            localeIdentifier: locale.identifier,
            currencyCode: code
        )
        lock.lock()
        defer { lock.unlock() }
        let formatter: NumberFormatter
        if let cached = formatters[key] {
            formatter = cached
        } else {
            let created = NumberFormatter()
            created.locale = locale
            created.numberStyle = .currency
            created.currencyCode = code
            created.minimumFractionDigits = 0
            created.maximumFractionDigits = 2
            formatters[key] = created
            formatter = created
        }
        return formatter.string(from: NSNumber(value: amount))
    }
}

struct MenuBarReadingsPresentation: Equatable, Sendable {
    let items: [MenuBarPresentation]
    let accessibilityLabel: String

    init(readings: [MenuBarReading]) {
        items = readings.map(MenuBarPresentation.init(reading:))
        let separator = L10n.isChinese ? "；" : ", "
        accessibilityLabel = items.isEmpty
            ? L10n.tr("AI usage")
            : items.map(\.accessibilityLabel).joined(separator: separator)
    }

    init(groups: [MenuBarProviderReadings]) {
        items = groups
            .flatMap(\.readings)
            .map(MenuBarPresentation.init(reading:))
        guard !groups.isEmpty else {
            accessibilityLabel = L10n.tr("AI usage")
            return
        }
        let isChinese = L10n.isChinese
        let separator = isChinese ? "；" : ", "
        accessibilityLabel = groups.map { group in
            if group.readings.isEmpty {
                return isChinese
                    ? "\(group.provider.displayName)，暂无用量数据"
                    : "\(group.provider.displayName), no usage data"
            }
            return group.readings
                .map(MenuBarPresentation.init(reading:))
                .map(\.accessibilityLabel)
                .joined(separator: separator)
        }.joined(separator: separator)
    }
}

struct MenuBarMetricPresentation: Equatable, Sendable {
    let label: String?
    let valueText: String
    let showsStaleIndicator: Bool
    var showsRiskIndicator = false
}

struct MenuBarProviderPresentation: Equatable, Sendable {
    let provider: ProviderID
    let metrics: [MenuBarMetricPresentation]
    let sharedSuffix: String?

    init(group: MenuBarProviderReadings) {
        provider = group.provider
        let sharesPercentageSuffix =
            group.showsMetricLabels &&
            !group.readings.isEmpty &&
            group.readings.allSatisfy { reading in
                if case .percentage = reading.value {
                    return true
                }
                return false
            }

        metrics = group.readings.compactMap { reading in
            let presentation = MenuBarPresentation(reading: reading)
            guard var valueText = presentation.valueText,
                  !valueText.isEmpty else {
                return nil
            }

            if sharesPercentageSuffix,
               case .percentage(let percent) = reading.value {
                valueText = "\(Int(percent.rounded()))"
            }

            // The reset count's ↻ already says what it is.
            let needsLabel = group.showsMetricLabels &&
                reading.metric != .resets
            return MenuBarMetricPresentation(
                label: needsLabel ? reading.metric.compactLabel : nil,
                valueText: valueText,
                showsStaleIndicator:
                    presentation.showsStaleIndicator,
                showsRiskIndicator: presentation.showsRiskIndicator
            )
        }
        sharedSuffix = sharesPercentageSuffix ? "%" : nil
    }
}

struct MenuBarProviderLabelView: View {
    let group: MenuBarProviderReadings
    private let microFontSize: CGFloat = 8

    var body: some View {
        let presentation = MenuBarProviderPresentation(group: group)

        HStack(spacing: 4) {
            ProviderIcon(provider: group.provider, size: 15)

            HStack(spacing: 0) {
                ForEach(
                    Array(presentation.metrics.enumerated()),
                    id: \.offset
                ) { index, metric in
                    if index > 0 {
                        Text("·")
                            .font(.system(
                                size: microFontSize,
                                weight: .semibold
                            ))
                            .padding(.horizontal, 3)
                    }

                    if let label = metric.label {
                        Text(label)
                            .font(.system(
                                size: microFontSize,
                                weight: .semibold
                            ))
                            .baselineOffset(2)
                            .padding(.trailing, 1)
                    }

                    Text(metric.valueText)
                        .monospacedDigit()

                    if index == presentation.metrics.count - 1,
                       let suffix = presentation.sharedSuffix {
                        Text(suffix)
                            .font(.system(
                                size: microFontSize,
                                weight: .semibold
                            ))
                            .padding(.leading, 1)
                    }

                    if metric.showsStaleIndicator {
                        Text("⚠︎")
                            .font(.system(
                                size: microFontSize,
                                weight: .semibold
                            ))
                            .padding(.leading, 1)
                    } else if metric.showsRiskIndicator {
                        Image(systemName: "hourglass")
                            .font(.system(
                                size: microFontSize,
                                weight: .semibold
                            ))
                            .padding(.leading, 1)
                    }
                }
            }
        }
        .accessibilityLabel(
            MenuBarReadingsPresentation(
                groups: [group]
            ).accessibilityLabel
        )
    }
}
