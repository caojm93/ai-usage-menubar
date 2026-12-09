import Foundation
import os
import SwiftUI

enum AppLanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    var id: Self { self }

    var menuTitle: String {
        switch self {
        case .system:
            L10n.effectiveLanguage == .simplifiedChinese ? "跟随系统" : "System"
        case .english:
            "English"
        case .simplifiedChinese:
            "简体中文"
        }
    }

    var resolvedLanguage: AppLanguage {
        switch self {
        case .system:
            Self.resolveSystemLanguage()
        case .english, .simplifiedChinese:
            self
        }
    }

    var resolvedLocale: Locale {
        switch L10n.effectiveLanguage {
        case .simplifiedChinese:
            Locale(identifier: "zh-Hans")
        case .english, .system:
            Locale(identifier: "en_US")
        }
    }

    static func resolveSystemLanguage(
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> AppLanguage {
        for identifier in preferredLanguages {
            let lower = identifier.lowercased()
            if lower.hasPrefix("zh-hans") ||
                lower == "zh" ||
                lower.hasPrefix("zh-cn") ||
                lower.hasPrefix("zh-sg") {
                return .simplifiedChinese
            }
            if lower.hasPrefix("en") {
                return .english
            }
        }
        let matched = Bundle.preferredLocalizations(
            from: ["en", "zh-Hans"],
            forPreferences: preferredLanguages
        ).first
        return matched == "zh-Hans" ? .simplifiedChinese : .english
    }
}

private struct AppLanguageEnvironmentKey: EnvironmentKey {
    static let defaultValue: AppLanguage = .system
}

extension EnvironmentValues {
    var appLanguage: AppLanguage {
        get { self[AppLanguageEnvironmentKey.self] }
        set { self[AppLanguageEnvironmentKey.self] = newValue }
    }
}

enum L10n {
    static let languageDidChangeNotification = Notification.Name(
        "com.burakgon.aiusage.languageDidChange"
    )

    private struct State: Sendable {
        var preferredLanguage: AppLanguage = .system
        var testOverrideLanguage: AppLanguage?
    }

    private static let stateLock = OSAllocatedUnfairLock(initialState: State())

    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    static var preferredLanguage: AppLanguage {
        stateLock.withLock { $0.preferredLanguage }
    }

    static func setPreferredLanguage(_ language: AppLanguage) {
        stateLock.withLock { state in
            state.preferredLanguage = language
        }
    }

    static func withLanguage<R>(
        _ language: AppLanguage?,
        operation: () throws -> R
    ) rethrows -> R {
        let previous = stateLock.withLock { state in
            let old = state.testOverrideLanguage
            state.testOverrideLanguage = language
            return old
        }
        defer {
            stateLock.withLock { state in
                state.testOverrideLanguage = previous
            }
        }
        return try operation()
    }

    static var effectiveLanguage: AppLanguage {
        let snapshot = stateLock.withLock { $0 }
        if let override = snapshot.testOverrideLanguage {
            return override.resolvedLanguage
        }
        if isRunningTests {
            return .english
        }
        return snapshot.preferredLanguage.resolvedLanguage
    }

    static var isChinese: Bool {
        effectiveLanguage == .simplifiedChinese
    }

    static func tr(_ key: String) -> String {
        guard isChinese else { return key }
        if let translated = zhHansTranslations[key] {
            return translated
        }
        if let path = Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"),
           let bundle = Bundle(path: path) {
            let localized = bundle.localizedString(
                forKey: key,
                value: nil,
                table: nil
            )
            if localized != key {
                return localized
            }
        }
        return key
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        let template = tr(key)
        let locale = isChinese
            ? Locale(identifier: "zh-Hans")
            : Locale(identifier: "en_US")
        return String(format: template, locale: locale, arguments: arguments)
    }

    static func localizePlanName(_ plan: String) -> String {
        guard isChinese else { return plan }
        switch plan {
        case "Free":
            return "免费版"
        case "Pay as you go":
            return "按量付费"
        default:
            return plan
        }
    }

    static func metricToggleHelp(
        metric: String,
        provider: String,
        isSelected: Bool
    ) -> String {
        if isChinese {
            return isSelected
                ? "隐藏 \(provider) 的“\(metric)”"
                : "显示 \(provider) 的“\(metric)”"
        }
        return isSelected
            ? "Hide \(metric) for \(provider)"
            : "Show \(metric) for \(provider)"
    }

    static func localizeProviderMessage(_ message: String) -> String {
        guard isChinese else { return message }
        if let exact = zhHansTranslations[message] {
            return exact
        }
        if let (provider, code) = matchStatusFailure(
            message,
            marker: " usage request failed ("
        ) {
            return "\(provider) 用量请求失败（\(code)）。"
        }
        if let (provider, code) = matchStatusFailure(
            message,
            marker: " token refresh failed ("
        ) {
            return "\(provider) 令牌刷新失败（\(code)）。"
        }
        if let (provider, detail) = matchStatusFailure(
            message,
            marker: " usage response changed ("
        ) {
            return "\(provider) 用量响应格式已变更（\(detail)）。"
        }
        let refreshSuffix = " could not be refreshed."
        if message.hasSuffix(refreshSuffix) {
            let provider = String(message.dropLast(refreshSuffix.count))
            return "无法刷新 \(provider)。"
        }
        return tr(message)
    }

    private static func matchStatusFailure(
        _ message: String,
        marker: String
    ) -> (String, String)? {
        guard message.hasSuffix(")."),
              let range = message.range(of: marker) else {
            return nil
        }
        let provider = String(message[..<range.lowerBound])
        let codeStart = range.upperBound
        let codeEnd = message.index(message.endIndex, offsetBy: -2)
        guard codeStart < codeEnd else { return nil }
        let code = String(message[codeStart..<codeEnd])
        return (provider, code)
    }

    static let zhHansTranslations: [String: String] = [
        // App & Menu
        "AI Usage": "AI Usage",
        "AI usage": "AI 用量",
        "Settings": "设置",
        "Settings…": "设置…",
        "Quit AI Usage": "退出 AI Usage",
        "Language": "语言",

        // Dashboard
        "Updated": "已更新",
        "Not updated": "尚未更新",
        "Waiting to refresh": "等待刷新",
        "Update": "更新",
        "Update AI Usage to %@": "将 AI Usage 更新至 %@",
        "Refreshing usage": "正在刷新用量",
        "Refresh now": "立即刷新",
        "Shows settings in the menu bar panel": "在菜单栏面板中显示设置",
        "Usage numbers": "用量数值模式",
        "Choose whether percentages show usage left or used": "选择百分比显示剩余额度还是已用额度",

        // Display Modes & Intervals
        "Used": "已用",
        "Left": "剩余",
        "used": "已用",
        "left": "剩余",
        "Every minute": "每分钟",
        "Every 5 minutes": "每 5 分钟",
        "Every 15 minutes": "每 15 分钟",
        "Every 30 minutes": "每 30 分钟",
        "Every hour": "每小时",
        "Auto — Highest usage": "自动 — 最高用量",
        "All providers": "全部工具",

        // Quota Kinds & Menu Bar Metrics
        "Session": "会话",
        "Weekly": "每周",
        "Daily": "每日",
        "Sonnet": "Sonnet",
        "Fable": "Fable",
        "Spark": "Spark",
        "Spark Weekly": "Spark 每周",
        "Total Usage": "总用量",
        "Auto Usage": "自动模式",
        "API Usage": "API 用量",
        "Credits": "积分",
        "Chat": "对话",
        "Completions": "代码补全",
        "Claude": "Claude",
        "Claude Weekly": "Claude 每周",
        "Argon Weekly": "Argon 每周",
        "Web Searches": "联网搜索",
        "Free Trial": "免费试用",
        "Extra Usage": "额外用量",
        "Extra usage": "额外用量",
        "Resets": "重置次数",

        // Provider Section & Tiles
        "Checking local login…": "正在检查本地登录状态…",
        "No quota data yet.": "暂无配额数据。",
        "Plan %@": "套餐 %@",
        "Resetting": "正在重置",
        "Usage limit resets": "额度重置次数",
        "Banked usage-limit resets. Redeem them in the provider's app.": "已累积的额度重置次数。请在对应工具的官方应用中兑换使用。",
        "Retry": "重试倒计时",

        // Settings View
        "Usage": "用量",
        "Back to usage": "返回用量面板",
        "Shows the usage dashboard": "显示用量面板",
        "Providers": "工具",
        "Choose what to track and what appears in the menu bar.": "选择要追踪的工具及菜单栏显示项。",
        "Provider": "工具",
        "Track": "追踪",
        "Menu Bar": "菜单栏",
        "Off": "已关闭",
        "Track %@": "追踪 %@",
        "Show %@ in Menu Bar": "在菜单栏显示 %@",
        "Hide %@ from the menu bar": "从菜单栏隐藏 %@",
        "Show %@ in the menu bar": "在菜单栏中显示 %@",
        "Drag to reorder %@": "拖动以调整 %@ 顺序",
        "Reorder %@": "调整 %@ 顺序",
        "Move Up": "上移",
        "Move Down": "下移",
        "Not installed": "未安装",
        "Loading available metrics…": "正在加载可用指标…",
        "Log in to choose metrics": "登录后可选择指标",
        "No usage metrics returned": "未返回可用量指标",
        "Checking…": "检查中…",
        "Not logged in": "未登录",
        "Rate limited": "请求受限",
        "Temporarily unavailable": "暂时不可用",
        "Showing last update": "显示上次数据",
        "Connected": "已连接",
        "Waiting for usage": "等待用量数据",
        "General": "通用",
        "Numbers": "数值显示",
        "Refresh": "自动刷新",
        "Startup": "启动",
        "Launch at Login": "登录时启动",
        "Approval needed in System Settings": "需在“系统设置”中批准",
        "Check for Updates…": "检查更新…",

        // Launch at Login Errors
        "Launch at Login could not be enabled.": "无法启用“登录时启动”。",
        "Launch at Login could not be disabled.": "无法停用“登录时启动”。",
        "Launch at Login is unavailable for this build.": "当前构建版本不支持“登录时启动”。",

        // Infrastructure & Provider Failures
        "Only loopback requests are allowed.": "仅允许本地回环请求。",
        "The server returned an invalid response.": "服务器返回了无效响应。",
        "The server returned unreadable usage data.": "服务器返回了无法解析的用量数据。",
        "Local provider state could not be updated.": "无法更新本地工具状态。",

        "Antigravity could not be reached.": "无法连接 Antigravity。",
        "Antigravity could not renew its session.": "Antigravity 无法续期会话。",
        "Antigravity is rate limited. Try again later.": "Antigravity 请求受限，请稍后再试。",
        "Antigravity quota response changed.": "Antigravity 配额响应格式已变更。",
        "Antigravity session expired. Sign in again.": "Antigravity 会话已过期，请重新登录。",
        "Antigravity sign-in could not be read from Keychain.": "无法从钥匙串读取 Antigravity 登录凭据。",
        "Google doesn't share this account's quota. Open Antigravity or `agy` to read it.": "Google 未公开此账号的配额，请打开 Antigravity 或运行 `agy` 以读取。",
        "Not logged in. Sign in through Antigravity.": "未登录，请通过 Antigravity 登录。",

        "Claude could not be reached.": "无法连接 Claude。",
        "Claude credentials could not be encoded.": "无法编码 Claude 凭据。",
        "Claude credentials could not be updated.": "无法更新 Claude 凭据。",
        "Claude is rate limited. Try again later.": "Claude 请求受限，请稍后再试。",
        "Claude returned an empty refreshed token.": "Claude 返回了空的刷新令牌。",
        "Claude returned an invalid refreshed token.": "Claude 返回了无效的刷新令牌。",
        "Claude session expired.": "Claude 会话已过期。",
        "Claude token is missing. Run `claude` to log in.": "缺少 Claude 令牌，请运行 `claude` 登录。",
        "Claude's login changed while refreshing. Try again.": "刷新期间 Claude 登录状态已变更，请重试。",
        "Claude's refreshed login could not be saved.": "无法保存刷新后的 Claude 登录凭据。",
        "Not logged in. Run `claude` to authenticate.": "未登录，请运行 `claude` 完成认证。",
        "Re-login for live usage. Run `claude` and sign in again.": "需重新登录以获取实时用量，请运行 `claude` 并重新登录。",
        "Session expired. Run `claude` to log in again.": "会话已过期，请运行 `claude` 重新登录。",
        "This Claude organization doesn't allow OAuth sign-ins, so its usage can't be read.": "当前 Claude 组织不允许 OAuth 登录，因此无法读取用量。",
        "Token expired. Run `claude` to log in again.": "令牌已过期，请运行 `claude` 重新登录。",

        "Codex could not be reached.": "无法连接 Codex。",
        "Codex credentials could not be encoded.": "无法编码 Codex 凭据。",
        "Codex is rate limited. Try again later.": "Codex 请求受限，请稍后再试。",
        "Codex login changed during refresh. Refresh again.": "刷新期间 Codex 登录状态已变更，请重新刷新。",
        "Codex returned an invalid refreshed token.": "Codex 返回了无效的刷新令牌。",
        "Codex's refreshed login could not be saved.": "无法保存刷新后的 Codex 登录凭据。",
        "Not logged in. Run `codex` to authenticate.": "未登录，请运行 `codex` 完成认证。",
        "Session expired. Run `codex` to log in again.": "会话已过期，请运行 `codex` 重新登录。",
        "Token conflict. Run `codex` to log in again.": "令牌冲突，请运行 `codex` 重新登录。",
        "Token expired. Run `codex` to log in again.": "令牌已过期，请运行 `codex` 重新登录。",
        "Token revoked. Run `codex` to log in again.": "令牌已被撤销，请运行 `codex` 重新登录。",
        "Usage not available for API key.": "使用 API 密钥登录时无法查看订阅用量。",

        "Command Code could not be reached.": "无法连接 Command Code。",
        "Command Code is rate limited. Try again later.": "Command Code 请求受限，请稍后再试。",
        "Command Code rejected its login. Run `cmd login`.": "Command Code 拒绝了当前登录凭据，请运行 `cmd login`。",
        "Command Code usage response changed.": "Command Code 用量响应格式已变更。",
        "Invalid Command Code URL.": "无效的 Command Code 地址。",
        "Not logged in. Run `cmd login`.": "未登录，请运行 `cmd login`。",

        "Copilot usage data is unavailable for this account.": "当前账号无法获取 Copilot 用量数据。",
        "GitHub Copilot could not be reached.": "无法连接 GitHub Copilot。",
        "GitHub Copilot is rate limited. Try again later.": "GitHub Copilot 请求受限，请稍后再试。",
        "GitHub token expired. Run `gh auth login` again.": "GitHub 令牌已过期，请重新运行 `gh auth login`。",
        "Not logged in. Sign in to GitHub Copilot or run `gh auth login`.": "未登录，请登录 GitHub Copilot 或运行 `gh auth login`。",

        "Cursor CLI session expired. Run `agent login`.": "Cursor CLI 会话已过期，请运行 `agent login`。",
        "Cursor could not be reached.": "无法连接 Cursor。",
        "Cursor could not refresh its session.": "Cursor 无法刷新会话。",
        "Cursor is rate limited. Try again later.": "Cursor 请求受限，请稍后再试。",
        "Cursor quota response changed.": "Cursor 配额响应格式已变更。",
        "Cursor session could not be saved.": "无法保存 Cursor 会话。",
        "Cursor session expired. Sign in again.": "Cursor 会话已过期，请重新登录。",
        "Cursor's editor login is encrypted. Sign in to the Cursor CLI with `agent login`.": "Cursor 编辑器登录凭据已加密，请使用 `agent login` 登录 Cursor CLI。",
        "No active Cursor subscription.": "无有效的 Cursor 订阅。",
        "Not logged in. Sign in through Cursor.": "未登录，请通过 Cursor 登录。",

        "Devin could not be reached.": "无法连接 Devin。",
        "Devin quota data is unavailable.": "Devin 配额数据不可用。",
        "Devin quota response changed.": "Devin 配额响应格式已变更。",
        "Devin server configuration is invalid.": "Devin 服务器配置无效。",
        "Devin session expired. Run `devin auth login`.": "Devin 会话已过期，请运行 `devin auth login`。",
        "Not logged in. Run `devin auth login`.": "未登录，请运行 `devin auth login`。",

        "Grok could not be reached.": "无法连接 Grok。",
        "Grok credentials could not be encoded.": "无法编码 Grok 凭据。",
        "Grok credentials could not be updated.": "无法更新 Grok 凭据。",
        "Grok is rate limited. Try again later.": "Grok 请求受限，请稍后再试。",
        "Grok login changed during refresh. Refresh again.": "刷新期间 Grok 登录状态已变更，请重新刷新。",
        "Grok quota response changed.": "Grok 配额响应格式已变更。",
        "Grok session expired. Run `grok login`.": "Grok 会话已过期，请运行 `grok login`。",
        "Grok team accounts have no personal quota.": "Grok 团队账号无个人配额数据。",
        "Grok weekly quota is unavailable for this account.": "当前账号无法获取 Grok 每周配额。",
        "Not logged in. Run `grok login`.": "未登录，请运行 `grok login`。",

        "Invalid Kiro URL.": "无效的 Kiro 地址。",
        "Kiro could not be reached.": "无法连接 Kiro。",
        "Kiro credentials could not be encoded.": "无法编码 Kiro 凭据。",
        "Kiro credentials could not be updated.": "无法更新 Kiro 凭据。",
        "Kiro is rate limited. Try again later.": "Kiro 请求受限，请稍后再试。",
        "Kiro login changed during refresh. Refresh again.": "刷新期间 Kiro 登录状态已变更，请重新刷新。",
        "Kiro needs you to sign in again. Open Kiro or run `kiro-cli login`.": "Kiro 需要重新登录，请打开 Kiro 或运行 `kiro-cli login`。",
        "Kiro rejected KIRO_API_KEY. Check the key.": "Kiro 拒绝了 KIRO_API_KEY，请检查密钥。",
        "Kiro session expired. Sign in through Kiro.": "Kiro 会话已过期，请通过 Kiro 登录。",
        "Not logged in. Sign in through Kiro.": "未登录，请通过 Kiro 登录。",

        "No Token Harbor key found. Run `tokenharbor connect`.": "未找到 Token Harbor 密钥，请运行 `tokenharbor connect`。",
        "Token Harbor could not be reached.": "无法连接 Token Harbor。",
        "Token Harbor is rate limited. Try again later.": "Token Harbor 请求受限，请稍后再试。",
        "Token Harbor rejected the API key.": "Token Harbor 拒绝了该 API 密钥。",
        "Token Harbor usage response changed.": "Token Harbor 用量响应格式已变更。",
        "Verify your Token Harbor email to read its usage.": "请先验证你的 Token Harbor 邮箱以读取用量。",

        "No GLM Coding Plan key found in Claude Code or OpenCode.": "未在 Claude Code 或 OpenCode 中找到 GLM Coding Plan 密钥。",
        "No active GLM Coding Plan on this Z.ai key.": "此 Z.ai 密钥下无有效的 GLM Coding Plan 套餐。",
        "Z.ai could not be reached.": "无法连接 Z.ai。",
        "Z.ai is rate limited. Try again later.": "Z.ai 请求受限，请稍后再试。",
        "Z.ai quota response changed.": "Z.ai 配额响应格式已变更。",
        "Z.ai rejected the API key.": "Z.ai 拒绝了该 API 密钥。",
        "Z.ai usage is unavailable.": "Z.ai 用量数据不可用。",

        // Gemini Provider & Session Controls
        "Import Login": "导入登录",
        "Import Gemini login from Gemini.app or browser": "从 Gemini 客户端或浏览器导入登录会话",
        "Paste Cookie": "粘贴 Cookie",
        "Save Cookie header copied from gemini.google.com/usage": "保存从 gemini.google.com/usage 复制的 Cookie",
        "Open gemini.google.com/usage": "打开 gemini.google.com/usage",
        "Re-import local login": "重新导入本地登录",
        "Paste Cookie from clipboard": "从剪贴板更新 Cookie",
        "Clear saved login": "清除已保存登录",
        "Gemini login options": "Gemini 登录选项",
        "Imported from %@": "已从 %@ 导入",
        "Cookie saved": "Cookie 已保存",
        "No valid Google Cookie in clipboard": "剪贴板中未检测到有效的 Google Cookie",
        "Invalid Gemini Cookie. Copy the Cookie header from gemini.google.com/usage.": "无效的 Gemini Cookie，请从 gemini.google.com/usage 复制 Cookie 请求头。",
        "Not logged in to Gemini. Import your login or paste a Cookie in Settings.": "未登录 Gemini，请在“设置”中导入登录或粘贴 Cookie。",
        "Gemini session expired. Import your login or paste a Cookie in Settings.": "Gemini 会话已过期，请在“设置”中重新导入登录或粘贴 Cookie。",
        "Gemini session expired. Sign in at gemini.google.com/usage and try again.": "Gemini 会话已过期，请先在 gemini.google.com/usage 登录后重试。",
        "No signed-in Gemini session found in Gemini.app or browsers.": "未在 Gemini 客户端或浏览器中找到已登录的会话。",
        "Gemini is rate limited. Try again later.": "Gemini 请求受限，请稍后再试。",
        "Google requires browser verification. Open gemini.google.com/usage in your browser, then refresh.": "Google 需要浏览器安全验证，请在浏览器打开 gemini.google.com/usage 完成验证后再刷新。",
        "This Google account reports no Gemini usage limits.": "当前 Google 账号未返回 Gemini 用量限额。",
        "Gemini usage response changed.": "Gemini 用量响应格式已变更。",
        "Gemini could not be reached.": "无法连接 Gemini。"
    ]
}
