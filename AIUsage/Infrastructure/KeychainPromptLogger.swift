import Foundation
import OSLog
import Security
import os

struct KeychainAccessContext: Sendable, Equatable {
    let caller: String
    let reason: String

    init(caller: String, reason: String) {
        self.caller = caller
        self.reason = reason
    }

    static let unspecified = KeychainAccessContext(
        caller: "unknown",
        reason: "unspecified keychain access"
    )
}

enum KeychainPromptScope {
    @TaskLocal static var trigger: String = "direct"
    @TaskLocal static var provider: String?
}

/// Append-only audit log for every code path that can trigger a macOS Keychain
/// authorization dialog (`/usr/bin/security` or interactive `SecItemCopyMatching`).
///
/// Privacy invariant: secret values, tokens, passwords, and cookies are never
/// accepted or written—only metadata identifying *who* requested access,
/// *which* Keychain service/account was queried, *why* a prompt could occur,
/// and how long the call took.
final class KeychainPromptLogger: @unchecked Sendable {
    static let shared = KeychainPromptLogger()
    static let defaultLogRelativePath = "Library/Logs/AI Usage/keychain-prompts.log"

    struct PromptToken: Sendable {
        let id: Int
        let startedAt: Date
        let provider: String
        let caller: String
        let service: String
        let account: String?
    }

    private struct State {
        var nextID = 0
    }

    private let logURL: URL?
    private let maxBytes: Int
    private let osLogger = Logger(
        subsystem: "com.burakgon.aiusage",
        category: "keychain-prompt"
    )
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let ioLock = NSLock()

    static var defaultLogURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(defaultLogRelativePath)
    }

    init(
        logURL: URL? = nil,
        maxBytes: Int = 512 * 1024,
        suppressInTests: Bool = true
    ) {
        if let logURL {
            self.logURL = logURL
        } else if suppressInTests,
                  ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            self.logURL = nil
        } else {
            self.logURL = Self.defaultLogURL
        }
        self.maxBytes = maxBytes
    }

    func beginPrompt(
        context: KeychainAccessContext,
        method: String,
        service: String,
        account: String?,
        cacheReason: String,
        silentCheck: String
    ) -> PromptToken {
        let now = Date()
        let id = state.withLock { state -> Int in
            state.nextID += 1
            return state.nextID
        }
        let provider = KeychainPromptScope.provider ?? Self.inferProvider(from: context.caller, service: service)
        let trigger = KeychainPromptScope.trigger
        let pid = ProcessInfo.processInfo.processIdentifier
        let accountText = account.map { "\"\(Self.sanitize($0))\"" } ?? "nil"

        let line =
            "[\(Self.formatTimestamp(now))] [PROMPT-START #\(id)] " +
            "version=\"\(Self.sanitize(AppVersion.displayText))\" " +
            "pid=\(pid) " +
            "trigger=\(Self.sanitize(trigger)) " +
            "provider=\(Self.sanitize(provider)) " +
            "caller=\(Self.sanitize(context.caller)) " +
            "method=\"\(Self.sanitize(method))\" " +
            "service=\"\(Self.sanitize(service))\" " +
            "account=\(accountText) " +
            "cache=\"\(Self.sanitize(cacheReason))\" " +
            "silentCheck=\"\(Self.sanitize(silentCheck))\" " +
            "reason=\"\(Self.sanitize(context.reason))\""

        emit(line)
        return PromptToken(
            id: id,
            startedAt: now,
            provider: provider,
            caller: context.caller,
            service: service,
            account: account
        )
    }

    func endPrompt(
        _ token: PromptToken,
        outcome: String,
        likelyDialogShown: Bool? = nil
    ) {
        let now = Date()
        let elapsedMs = max(0, Int((now.timeIntervalSince(token.startedAt) * 1_000).rounded()))
        let dialogShown = likelyDialogShown ?? (elapsedMs >= 500)

        let line =
            "[\(Self.formatTimestamp(now))] [PROMPT-END   #\(token.id)] " +
            "provider=\(Self.sanitize(token.provider)) " +
            "caller=\(Self.sanitize(token.caller)) " +
            "service=\"\(Self.sanitize(token.service))\" " +
            "duration_ms=\(elapsedMs) " +
            "likely_dialog=\(dialogShown) " +
            "outcome=\"\(Self.sanitize(outcome))\""

        emit(line)
    }

    static func describeOSStatus(_ status: OSStatus) -> String {
        let message = (SecCopyErrorMessageString(status, nil) as String?)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let message, !message.isEmpty {
            return "\(status) (\(message))"
        }
        return "\(status)"
    }

    static func isLikelyDialogOutcome(
        elapsedMs: Int,
        exitCode: Int32? = nil,
        osStatus: OSStatus? = nil
    ) -> Bool {
        if elapsedMs >= 500 {
            return true
        }
        if let exitCode, exitCode == 36 || exitCode == 51 || exitCode == 128 {
            return true
        }
        if let osStatus,
           osStatus == errSecUserCanceled ||
           osStatus == errSecAuthFailed ||
           osStatus == errSecInteractionNotAllowed {
            return true
        }
        return false
    }

    private func emit(_ line: String) {
        osLogger.notice("\(line, privacy: .public)")
        guard let logURL else { return }

        ioLock.lock()
        defer { ioLock.unlock() }

        let fileManager = FileManager.default
        let directory = logURL.deletingLastPathComponent()
        try? fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )

        if let attributes = try? fileManager.attributesOfItem(atPath: logURL.path),
           let fileSize = attributes[.size] as? NSNumber,
           fileSize.intValue >= maxBytes {
            let backupURL = logURL.appendingPathExtension("1")
            try? fileManager.removeItem(at: backupURL)
            try? fileManager.moveItem(at: logURL, to: backupURL)
        }

        guard let data = (line + "\n").data(using: .utf8) else { return }
        if !fileManager.fileExists(atPath: logURL.path) {
            fileManager.createFile(atPath: logURL.path, contents: data)
            return
        }
        guard let handle = try? FileHandle(forWritingTo: logURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    private static func formatTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        formatter.formatOptions = [
            .withFullDate,
            .withFullTime,
            .withFractionalSeconds,
            .withTimeZone,
            .withSpaceBetweenDateAndTime
        ]
        return formatter.string(from: date)
    }

    private static func sanitize(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\"", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func inferProvider(from caller: String, service: String) -> String {
        let loweredCaller = caller.lowercased()
        let loweredService = service.lowercased()
        if loweredCaller.contains("claude") || loweredService.contains("claude") {
            return "claude"
        }
        if loweredCaller.contains("codex") || loweredService.contains("codex") {
            return "codex"
        }
        if loweredCaller.contains("copilot") || loweredService.hasPrefix("gh:") {
            return "copilot"
        }
        if loweredCaller.contains("cursor") || loweredService.contains("cursor") {
            return "cursor"
        }
        if loweredCaller.contains("antigravity") || loweredService == "gemini" {
            return "antigravity"
        }
        if loweredCaller.contains("gemini") || loweredService.contains("safe storage") {
            return "gemini"
        }
        return "unknown"
    }
}
