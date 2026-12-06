import Foundation
import XCTest
@testable import AIUsage

final class LocalizationTests: XCTestCase {
    func testSystemLanguageResolutionMatchesPreferredLanguages() {
        XCTAssertEqual(
            AppLanguage.resolveSystemLanguage(
                preferredLanguages: ["zh-Hans-CN", "en-US"]
            ),
            .simplifiedChinese
        )
        XCTAssertEqual(
            AppLanguage.resolveSystemLanguage(
                preferredLanguages: ["zh-CN"]
            ),
            .simplifiedChinese
        )
        XCTAssertEqual(
            AppLanguage.resolveSystemLanguage(
                preferredLanguages: ["en-US", "zh-Hans-CN"]
            ),
            .english
        )
    }

    func testModelsAndOptionsTranslateInSimplifiedChinese() {
        L10n.withLanguage(.simplifiedChinese) {
            XCTAssertEqual(QuotaKind.session.title, "会话")
            XCTAssertEqual(QuotaKind.weekly.title, "每周")
            XCTAssertEqual(QuotaKind.totalUsage.title, "总用量")
            XCTAssertEqual(MenuBarMetricID.extraUsage.title, "额外用量")
            XCTAssertEqual(MenuBarMetricID.resets.title, "重置次数")
            XCTAssertEqual(UsageDisplayMode.remaining.title, "剩余")
            XCTAssertEqual(UsageDisplayMode.used.title, "已用")
            XCTAssertEqual(RefreshIntervalOption.fiveMinutes.title, "每 5 分钟")
        }

        L10n.withLanguage(.english) {
            XCTAssertEqual(QuotaKind.session.title, "Session")
            XCTAssertEqual(QuotaKind.weekly.title, "Weekly")
            XCTAssertEqual(UsageDisplayMode.remaining.title, "Left")
            XCTAssertEqual(RefreshIntervalOption.fiveMinutes.title, "Every 5 minutes")
        }
    }

    func testProviderFailureTranslatesStaticAndDynamicMessagesPreservingRawMessage() {
        let staticFailure = ProviderFailure(
            .authentication,
            "Not logged in. Sign in through Antigravity."
        )
        let statusFailure = ProviderFailure(
            .transient,
            "Claude usage request failed (503)."
        )
        let refreshTokenFailure = ProviderFailure(
            .invalidResponse,
            "Codex token refresh failed (400)."
        )
        let storeFailure = ProviderFailure(
            .transient,
            "Cursor could not be refreshed."
        )

        L10n.withLanguage(.simplifiedChinese) {
            XCTAssertEqual(
                staticFailure.message,
                "Not logged in. Sign in through Antigravity."
            )
            XCTAssertEqual(
                staticFailure.localizedMessage,
                "未登录，请通过 Antigravity 登录。"
            )
            XCTAssertEqual(
                statusFailure.localizedMessage,
                "Claude 用量请求失败（503）。"
            )
            XCTAssertEqual(
                refreshTokenFailure.localizedMessage,
                "Codex 令牌刷新失败（400）。"
            )
            XCTAssertEqual(
                storeFailure.localizedMessage,
                "无法刷新 Cursor。"
            )
        }
    }

    func testPresentationsRenderSimplifiedChinese() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        L10n.withLanguage(.simplifiedChinese) {
            let timing = QuotaTimingPresentation(
                window: QuotaWindow(
                    kind: .session,
                    usedPercent: 40,
                    resetsAt: now.addingTimeInterval(3 * 3_600 + 50 * 60),
                    startsAt: now.addingTimeInterval(-70 * 60)
                ),
                measuredAt: now.addingTimeInterval(-10 * 60),
                now: now
            )
            XCTAssertTrue(timing.isAtRisk)
            XCTAssertEqual(timing.compactText, "预计1h 20m耗尽")
            XCTAssertEqual(timing.text, "预计1h 20m耗尽 · 3h 50m后重置")

            let resets = ResetsPresentation(
                resets: UsageResets(
                    availableCount: 2,
                    expirations: [now.addingTimeInterval(5 * 3_600)]
                ),
                now: now,
                locale: Locale(identifier: "zh-Hans"),
                timeZone: TimeZone(identifier: "UTC")!
            )
            XCTAssertEqual(resets.valueText, "2 次可用")
            XCTAssertEqual(resets.expiryText, "下次将于 5h 后过期")
            XCTAssertTrue(resets.helpText.contains("另有 1 次重置未提供过期时间"))

            let billing = BillingUsagePresentation(
                usage: .boundedSpend(
                    usedAmount: 5,
                    limitAmount: 20,
                    currencyCode: "USD"
                ),
                displayMode: .remaining,
                locale: Locale(identifier: "zh-Hans")
            )
            XCTAssertEqual(billing.title, "额外用量")
            XCTAssertTrue(billing.valueText.hasPrefix("剩余 "))

            let menuBar = MenuBarReadingsPresentation(readings: [])
            XCTAssertEqual(menuBar.accessibilityLabel, "AI 用量")
        }
    }

    @MainActor
    func testLanguagePreferencePersists() {
        let suiteName = "LocalizationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            L10n.setPreferredLanguage(.system)
        }

        let preferences = AppPreferences(defaults: defaults)
        XCTAssertEqual(preferences.language, .system)

        preferences.language = .simplifiedChinese
        let restored = AppPreferences(defaults: defaults)
        XCTAssertEqual(restored.language, .simplifiedChinese)
    }
}
