import XCTest
@testable import AIUsage

final class KeychainPromptLoggerTests: XCTestCase {
    func testLogsPromptStartAndEndWithWhoAndWhyMetadata() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ai-usage-keychain-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let logURL = directory.appendingPathComponent("keychain-prompts.log")
        let logger = KeychainPromptLogger(logURL: logURL)

        KeychainPromptScope.$trigger.withValue("periodic_timer") {
            KeychainPromptScope.$provider.withValue("claude") {
                let token = logger.beginPrompt(
                    context: KeychainAccessContext(
                        caller: "ClaudeAuthStore.loadKeychainCredentials(currentUser)",
                        reason: "read Claude Code OAuth credentials for current user"
                    ),
                    method: "/usr/bin/security find-generic-password",
                    service: "Claude Code-credentials",
                    account: "albert",
                    cacheReason: "expired(prev=value, age=21610s)",
                    silentCheck: KeychainPromptLogger.describeOSStatus(errSecInteractionNotAllowed)
                )
                logger.endPrompt(
                    token,
                    outcome: "success",
                    likelyDialogShown: true
                )
            }
        }

        let contents = try String(contentsOf: logURL, encoding: .utf8)
        let lines = contents.split(whereSeparator: \.isNewline).map(String.init)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("[PROMPT-START #1]"))
        XCTAssertTrue(lines[0].contains("trigger=periodic_timer"))
        XCTAssertTrue(lines[0].contains("provider=claude"))
        XCTAssertTrue(lines[0].contains("caller=ClaudeAuthStore.loadKeychainCredentials(currentUser)"))
        XCTAssertTrue(lines[0].contains("service=\"Claude Code-credentials\""))
        XCTAssertTrue(lines[0].contains("account=\"albert\""))
        XCTAssertTrue(lines[0].contains("cache=\"expired(prev=value, age=21610s)\""))
        XCTAssertTrue(lines[0].contains("-25308"))
        XCTAssertTrue(lines[0].contains("reason=\"read Claude Code OAuth credentials for current user\""))

        XCTAssertTrue(lines[1].contains("[PROMPT-END   #1]"))
        XCTAssertTrue(lines[1].contains("likely_dialog=true"))
        XCTAssertTrue(lines[1].contains("outcome=\"success\""))
    }

    func testRotatesLogFileWhenMaxBytesExceeded() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ai-usage-keychain-rotate-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let logURL = directory.appendingPathComponent("keychain-prompts.log")
        let logger = KeychainPromptLogger(logURL: logURL, maxBytes: 120)

        let first = logger.beginPrompt(
            context: KeychainAccessContext(caller: "CopilotAuthStore.loadFromKeychain", reason: "first"),
            method: "/usr/bin/security find-generic-password",
            service: "gh:github.com",
            account: nil,
            cacheReason: "cold_miss",
            silentCheck: "-25308"
        )
        logger.endPrompt(first, outcome: "success", likelyDialogShown: false)

        let second = logger.beginPrompt(
            context: KeychainAccessContext(caller: "AntigravityAuthStore.load", reason: "second"),
            method: "/usr/bin/security find-generic-password",
            service: "gemini",
            account: "antigravity",
            cacheReason: "cold_miss",
            silentCheck: "-25308"
        )
        logger.endPrompt(second, outcome: "success", likelyDialogShown: false)

        let backupURL = logURL.appendingPathExtension("1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: logURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))
    }

    func testLikelyDialogOutcomeHeuristic() {
        XCTAssertTrue(KeychainPromptLogger.isLikelyDialogOutcome(elapsedMs: 600))
        XCTAssertFalse(KeychainPromptLogger.isLikelyDialogOutcome(elapsedMs: 45, exitCode: 0))
        XCTAssertTrue(KeychainPromptLogger.isLikelyDialogOutcome(elapsedMs: 20, exitCode: 128))
        XCTAssertTrue(KeychainPromptLogger.isLikelyDialogOutcome(elapsedMs: 20, osStatus: errSecUserCanceled))
    }
}
