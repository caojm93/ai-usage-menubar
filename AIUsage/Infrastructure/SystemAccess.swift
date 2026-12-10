import Darwin
import Foundation
import LocalAuthentication
import os
import Security

protocol EnvironmentReading: Sendable {
    func value(for name: String) -> String?
}

struct ProcessEnvironmentReader: EnvironmentReading {
    let shell: LoginShellEnvironment

    init(shell: LoginShellEnvironment = .shared) {
        self.shell = shell
    }

    func value(for name: String) -> String? {
        if let value = ProcessInfo.processInfo.environment[name]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty {
            return value
        }
        return shell.value(for: name)
    }
}

final class LoginShellEnvironment: @unchecked Sendable {
    static let shared = LoginShellEnvironment()

    private static let supportedNames = [
        "CLAUDE_CONFIG_DIR",
        "CODEX_HOME",
        "COMMAND_CODE_API_KEY",
        "GEMINI_COOKIE",
        "KIRO_API_KEY",
        "PATH",
        "TOKENHARBOR_API_KEY",
        "ZAI_API_KEY"
    ]
    private static let beginMarker = "__AIUSAGE_ENV_BEGIN__"
    private static let endMarker = "__AIUSAGE_ENV_END__"

    private let runner: ProcessRunning
    private let stateLock = NSLock()
    private let captureLock = NSLock()
    private var cached: [String: String]?

    init(runner: ProcessRunning = SystemProcessRunner()) {
        self.runner = runner
    }

    func value(for name: String) -> String? {
        guard Self.supportedNames.contains(name) else { return nil }
        if let environment = cachedSnapshot() {
            return environment[name]
        }
        guard !Thread.isMainThread else { return nil }
        return capturedEnvironment()[name]
    }

    func prewarm() {
        Task.detached(priority: .utility) { [weak self] in
            _ = self?.capturedEnvironment()
        }
    }

    private func cachedSnapshot() -> [String: String]? {
        stateLock.withLock { cached }
    }

    private func capturedEnvironment() -> [String: String] {
        captureLock.lock()
        defer { captureLock.unlock() }
        if let environment = cachedSnapshot() {
            return environment
        }
        let environment = capture()
        stateLock.withLock { cached = environment }
        return environment
    }

    private func capture() -> [String: String] {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let names = Self.supportedNames.joined(separator: " ")
        let command = """
        printf '%s\\0' \(Self.beginMarker); \
        for name in \(names); do value=$(printenv "$name"); \
        if [ -n "$value" ]; then printf '%s=%s\\0' "$name" "$value"; fi; done; \
        printf '%s\\0' \(Self.endMarker)
        """
        guard let result = try? runner.run(
            executable: shell,
            arguments: ["-ilc", command],
            environment: [:],
            timeout: 5
        ), result.succeeded else {
            return [:]
        }
        return Self.parse(result.stdout)
    }

    static func parse(_ output: String) -> [String: String] {
        let tokens = output.components(separatedBy: "\0")
        guard let begin = tokens.firstIndex(of: beginMarker) else { return [:] }
        let end = tokens.firstIndex(of: endMarker) ?? tokens.count
        guard begin < end else { return [:] }

        var environment: [String: String] = [:]
        for token in tokens[(begin + 1)..<end] {
            guard let separator = token.firstIndex(of: "=") else { continue }
            let key = String(token[..<separator])
            let value = String(token[token.index(after: separator)...])
            if !key.isEmpty, !value.isEmpty {
                environment[key] = value
            }
        }
        return environment
    }
}

protocol ProviderAvailabilityChecking: Sendable {
    func installedProviders() async -> Set<ProviderID>?
}

struct SystemProviderAvailabilityChecker: ProviderAvailabilityChecking {
    private let environment: LoginShellEnvironment

    init(environment: LoginShellEnvironment = .shared) {
        self.environment = environment
    }

    func installedProviders() async -> Set<ProviderID>? {
        await Task.detached(priority: .utility) {
            let path = environment.value(for: "PATH") ?? ""

            return Set(ProviderID.allCases.filter { provider in
                if provider.isDetectedByCredential {
                    return Self.hasCredential(for: provider)
                }
                if provider == .gemini,
                   GeminiAuthStore.hasLocalInstallOrSessionIndicator() {
                    return true
                }
                let descriptor = provider.descriptor
                return descriptor.executableNames.contains {
                    Self.containsExecutable(named: $0, searchPath: path)
                } || descriptor.installationIndicators.contains {
                    Self.fileExists(at: $0)
                }
            })
        }.value
    }

    private static func fileExists(at path: String) -> Bool {
        FileManager.default.fileExists(atPath: expandHome(path))
    }

    private static func hasCredential(for provider: ProviderID) -> Bool {
        switch provider {
        case .zai:
            ZAIAuthStore().loadCredential() != nil
        case .tokenHarbor:
            TokenHarborAuthStore().loadCredential() != nil
        default:
            false
        }
    }

    private static func containsExecutable(
        named executable: String,
        searchPath: String
    ) -> Bool {
        searchPath
            .split(separator: ":", omittingEmptySubsequences: true)
            .contains { directory in
                let candidate = URL(fileURLWithPath: expandHome(String(directory)))
                    .appendingPathComponent(executable)
                    .path
                var isDirectory = ObjCBool(false)

                return FileManager.default.fileExists(
                    atPath: candidate,
                    isDirectory: &isDirectory
                ) &&
                    !isDirectory.boolValue &&
                    FileManager.default.isExecutableFile(atPath: candidate)
            }
    }
}

protocol TextFileAccessing: Sendable {
    func exists(_ path: String) -> Bool
    func readText(_ path: String) throws -> String
    func writeText(_ path: String, _ text: String) throws
}

struct LocalTextFileAccessor: TextFileAccessing {
    private static let privateFileMode = mode_t(S_IRUSR | S_IWUSR)

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: expandHome(path))
    }

    func readText(_ path: String) throws -> String {
        try String(contentsOfFile: expandHome(path), encoding: .utf8)
    }

    func writeText(_ path: String, _ text: String) throws {
        let expanded = expandHome(path)
        let parent = URL(fileURLWithPath: expanded).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let destination = URL(fileURLWithPath: expanded)
        let temporary = parent.appendingPathComponent(
            ".\(destination.lastPathComponent).\(UUID().uuidString).tmp"
        )
        let descriptor = temporary.path.withCString {
            Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, Self.privateFileMode)
        }
        guard descriptor >= 0 else { throw Self.currentPOSIXError() }

        var descriptorIsOpen = true
        var temporaryExists = true
        defer {
            if descriptorIsOpen { _ = Darwin.close(descriptor) }
            if temporaryExists {
                temporary.path.withCString { _ = Darwin.unlink($0) }
            }
        }

        guard Darwin.fchmod(descriptor, Self.privateFileMode) == 0 else {
            throw Self.currentPOSIXError()
        }
        try Self.writeAll(Data(text.utf8), to: descriptor)
        guard Darwin.fsync(descriptor) == 0 else { throw Self.currentPOSIXError() }
        let closeResult = Darwin.close(descriptor)
        descriptorIsOpen = false
        guard closeResult == 0 else { throw Self.currentPOSIXError() }

        let renameResult = temporary.path.withCString { source in
            expanded.withCString { destination in
                Darwin.rename(source, destination)
            }
        }
        guard renameResult == 0 else { throw Self.currentPOSIXError() }
        temporaryExists = false
    }

    private static func writeAll(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let result = Darwin.write(
                    descriptor,
                    baseAddress.advanced(by: offset),
                    buffer.count - offset
                )
                if result < 0 {
                    if errno == EINTR { continue }
                    throw currentPOSIXError()
                }
                guard result > 0 else { throw POSIXError(.EIO) }
                offset += result
            }
        }
    }

    private static func currentPOSIXError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

/// Process-wide cache and prompt serializer for macOS Keychain reads.
///
/// Prevents concurrent 5-minute background refreshes from spawning multiple
/// `/usr/bin/security` password prompts at once, remembers already-authorized
/// secrets in memory, tries a silent `SecItemCopyMatching` check first, and
/// backs off after a user cancel/denial instead of nagging repeatedly.
final class SystemKeychainCache: @unchecked Sendable {
    static let shared = SystemKeychainCache()

    private struct CacheKey: Hashable, Sendable {
        let service: String
        let account: String?
    }

    private enum CachedOutcome: Sendable {
        case value(String)
        case notFound
        case failed

        var label: String {
            switch self {
            case .value: "value"
            case .notFound: "notFound"
            case .failed: "failed"
            }
        }
    }

    private struct Entry: Sendable {
        let outcome: CachedOutcome
        let storedAt: Date
        let expiresAt: Date
    }

    private struct InvalidationRecord: Sendable {
        let at: Date
        let caller: String
        let reason: String
    }

    private struct CacheStore: Sendable {
        var entries: [CacheKey: Entry] = [:]
        var invalidations: [String: InvalidationRecord] = [:]
    }

    private enum CacheLookupResult: Sendable {
        case hit(CachedOutcome)
        case miss(reason: String)
    }

    private static let itemNotFoundExitCode: Int32 = 44
    private static let valueTTL: TimeInterval = 6 * 3_600
    private static let notFoundTTL: TimeInterval = 5 * 60
    private static let failureCooldownTTL: TimeInterval = 30 * 60

    private let state = OSAllocatedUnfairLock(initialState: CacheStore())
    /// Serializes `/usr/bin/security` invocations so at most one Keychain
    /// authorization prompt can appear at a time.
    private let promptLock = NSLock()

    func read(
        service: String,
        account: String?,
        processRunner: ProcessRunning,
        context: KeychainAccessContext = .unspecified,
        promptLogger: KeychainPromptLogger = .shared
    ) throws -> String? {
        let key = CacheKey(service: service, account: account)
        let initialCacheReason: String
        switch lookupCache(for: key) {
        case .hit(let cached):
            return try resolve(cached)
        case .miss(let reason):
            initialCacheReason = reason
        }

        // Fast non-interactive check: returns immediately with zero dialog
        // when the item is absent or already readable without prompting.
        let silentFailureStatus: OSStatus
        switch silentKeychainLookup(service: service, account: account) {
        case .found(let secret):
            store(.value(secret), for: key, ttl: Self.valueTTL)
            return secret
        case .notFound:
            store(.notFound, for: key, ttl: Self.notFoundTTL)
            return nil
        case .needsInteractive(let status):
            silentFailureStatus = status
        }

        promptLock.lock()
        defer { promptLock.unlock() }

        // Re-check cache in case another provider just read the same item
        // while we were waiting on `promptLock`.
        let cacheReason: String
        switch lookupCache(for: key) {
        case .hit(let cached):
            return try resolve(cached)
        case .miss(let reason):
            cacheReason = reason == "cold_miss" ? initialCacheReason : reason
        }

        var arguments = ["find-generic-password"]
        if let account, !account.isEmpty {
            arguments.append(contentsOf: ["-a", account])
        }
        arguments.append(contentsOf: ["-s", service, "-w"])

        let promptToken = promptLogger.beginPrompt(
            context: context,
            method: "/usr/bin/security find-generic-password",
            service: service,
            account: account,
            cacheReason: cacheReason,
            silentCheck: KeychainPromptLogger.describeOSStatus(silentFailureStatus)
        )

        let result: ProcessResult
        do {
            result = try processRunner.run(
                executable: "/usr/bin/security",
                arguments: arguments,
                environment: [:],
                timeout: 30
            )
        } catch {
            let elapsedMs = max(0, Int((Date().timeIntervalSince(promptToken.startedAt) * 1_000).rounded()))
            promptLogger.endPrompt(
                promptToken,
                outcome: "error(\(error.localizedDescription))",
                likelyDialogShown: KeychainPromptLogger.isLikelyDialogOutcome(elapsedMs: elapsedMs)
            )
            throw error
        }

        let elapsedMs = max(0, Int((Date().timeIntervalSince(promptToken.startedAt) * 1_000).rounded()))
        guard result.succeeded else {
            if result.exitCode == Self.itemNotFoundExitCode {
                promptLogger.endPrompt(
                    promptToken,
                    outcome: "not_found(exit=\(result.exitCode))",
                    likelyDialogShown: KeychainPromptLogger.isLikelyDialogOutcome(
                        elapsedMs: elapsedMs,
                        exitCode: result.exitCode
                    )
                )
                store(.notFound, for: key, ttl: Self.notFoundTTL)
                return nil
            }
            promptLogger.endPrompt(
                promptToken,
                outcome: "failed(exit=\(result.exitCode))",
                likelyDialogShown: KeychainPromptLogger.isLikelyDialogOutcome(
                    elapsedMs: elapsedMs,
                    exitCode: result.exitCode
                )
            )
            store(.failed, for: key, ttl: Self.failureCooldownTTL)
            throw KeychainError.readFailed
        }

        let value = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            promptLogger.endPrompt(
                promptToken,
                outcome: "empty_value",
                likelyDialogShown: KeychainPromptLogger.isLikelyDialogOutcome(elapsedMs: elapsedMs)
            )
            store(.notFound, for: key, ttl: Self.notFoundTTL)
            return nil
        }
        promptLogger.endPrompt(
            promptToken,
            outcome: "success",
            likelyDialogShown: KeychainPromptLogger.isLikelyDialogOutcome(elapsedMs: elapsedMs)
        )
        store(.value(value), for: key, ttl: Self.valueTTL)
        return value
    }

    func invalidate(
        service: String,
        context: KeychainAccessContext = .unspecified
    ) {
        let now = Date()
        state.withLock { store in
            store.entries = store.entries.filter { $0.key.service != service }
            store.invalidations[service] = InvalidationRecord(
                at: now,
                caller: context.caller,
                reason: context.reason
            )
        }
    }

    private func lookupCache(for key: CacheKey) -> CacheLookupResult {
        let now = Date()
        return state.withLock { store in
            if let entry = store.entries[key] {
                if entry.expiresAt > now {
                    return .hit(entry.outcome)
                }
                let age = max(0, Int(now.timeIntervalSince(entry.storedAt).rounded()))
                store.entries.removeValue(forKey: key)
                return .miss(reason: "expired(prev=\(entry.outcome.label), age=\(age)s)")
            }
            if let invalidation = store.invalidations[key.service] {
                let age = max(0, Int(now.timeIntervalSince(invalidation.at).rounded()))
                return .miss(
                    reason: "invalidated(by=\(invalidation.caller), age=\(age)s, detail=\(invalidation.reason))"
                )
            }
            return .miss(reason: "cold_miss")
        }
    }

    private func store(_ outcome: CachedOutcome, for key: CacheKey, ttl: TimeInterval) {
        let now = Date()
        let expiry = now.addingTimeInterval(ttl)
        state.withLock { store in
            store.entries[key] = Entry(
                outcome: outcome,
                storedAt: now,
                expiresAt: expiry
            )
            store.invalidations.removeValue(forKey: key.service)
        }
    }

    private func resolve(_ outcome: CachedOutcome) throws -> String? {
        switch outcome {
        case .value(let secret):
            return secret
        case .notFound:
            return nil
        case .failed:
            throw KeychainError.readFailed
        }
    }

    private enum SilentLookupResult {
        case found(String)
        case notFound
        case needsInteractive(OSStatus)
    }

    private func silentKeychainLookup(
        service: String,
        account: String?
    ) -> SilentLookupResult {
        let context = LAContext()
        context.interactionNotAllowed = true

        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true,
            kSecUseAuthenticationContext as String: context
        ]
        if let account, !account.isEmpty {
            query[kSecAttrAccount as String] = account
        }

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess,
           let data = item as? Data,
           let text = String(data: data, encoding: .utf8)?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            return .found(text)
        }
        if status == errSecItemNotFound {
            return .notFound
        }
        return .needsInteractive(status)
    }
}

protocol KeychainAccessing: Sendable {
    func readGenericPassword(service: String) throws -> String?
    func writeGenericPassword(service: String, value: String) throws
    func readGenericPasswordForCurrentUser(service: String) throws -> String?
    func writeGenericPasswordForCurrentUser(service: String, value: String) throws

    func readGenericPassword(
        service: String,
        context: KeychainAccessContext
    ) throws -> String?
    func writeGenericPassword(
        service: String,
        value: String,
        context: KeychainAccessContext
    ) throws
    func readGenericPasswordForCurrentUser(
        service: String,
        context: KeychainAccessContext
    ) throws -> String?
    func writeGenericPasswordForCurrentUser(
        service: String,
        value: String,
        context: KeychainAccessContext
    ) throws
}

extension KeychainAccessing {
    func readGenericPassword(
        service: String,
        context: KeychainAccessContext
    ) throws -> String? {
        try readGenericPassword(service: service)
    }

    func writeGenericPassword(
        service: String,
        value: String,
        context: KeychainAccessContext
    ) throws {
        try writeGenericPassword(service: service, value: value)
    }

    func readGenericPasswordForCurrentUser(
        service: String,
        context: KeychainAccessContext
    ) throws -> String? {
        try readGenericPasswordForCurrentUser(service: service)
    }

    func writeGenericPasswordForCurrentUser(
        service: String,
        value: String,
        context: KeychainAccessContext
    ) throws {
        try writeGenericPasswordForCurrentUser(service: service, value: value)
    }
}

struct SecurityKeychainAccessor: KeychainAccessing {
    private static let itemNotFoundExitCode: Int32 = 44
    let processRunner: ProcessRunning
    let promptLogger: KeychainPromptLogger

    init(
        processRunner: ProcessRunning = SystemProcessRunner(),
        promptLogger: KeychainPromptLogger = .shared
    ) {
        self.processRunner = processRunner
        self.promptLogger = promptLogger
    }

    func readGenericPassword(service: String) throws -> String? {
        try readGenericPassword(service: service, context: .unspecified)
    }

    func readGenericPassword(
        service: String,
        context: KeychainAccessContext
    ) throws -> String? {
        if processRunner is SystemProcessRunner {
            return try SystemKeychainCache.shared.read(
                service: service,
                account: nil,
                processRunner: processRunner,
                context: context,
                promptLogger: promptLogger
            )
        }
        return try readPassword(["find-generic-password", "-s", service, "-w"])
    }

    func readGenericPasswordForCurrentUser(service: String) throws -> String? {
        try readGenericPasswordForCurrentUser(service: service, context: .unspecified)
    }

    func readGenericPasswordForCurrentUser(
        service: String,
        context: KeychainAccessContext
    ) throws -> String? {
        let account = currentUserAccount()
        if processRunner is SystemProcessRunner {
            return try SystemKeychainCache.shared.read(
                service: service,
                account: account,
                processRunner: processRunner,
                context: context,
                promptLogger: promptLogger
            )
        }
        return try readPassword([
            "find-generic-password",
            "-a", account,
            "-s", service,
            "-w"
        ])
    }

    func writeGenericPassword(service: String, value: String) throws {
        try writeGenericPassword(service: service, value: value, context: .unspecified)
    }

    func writeGenericPassword(
        service: String,
        value: String,
        context: KeychainAccessContext
    ) throws {
        try writePassword(
            ["add-generic-password", "-U", "-s", service, "-w", value],
            service: service,
            account: nil,
            context: context
        )
        if processRunner is SystemProcessRunner {
            SystemKeychainCache.shared.invalidate(service: service, context: context)
        }
    }

    func writeGenericPasswordForCurrentUser(service: String, value: String) throws {
        try writeGenericPasswordForCurrentUser(
            service: service,
            value: value,
            context: .unspecified
        )
    }

    func writeGenericPasswordForCurrentUser(
        service: String,
        value: String,
        context: KeychainAccessContext
    ) throws {
        let account = currentUserAccount()
        try writePassword(
            [
                "add-generic-password",
                "-U",
                "-a", account,
                "-s", service,
                "-w", value
            ],
            service: service,
            account: account,
            context: context
        )
        if processRunner is SystemProcessRunner {
            SystemKeychainCache.shared.invalidate(service: service, context: context)
        }
    }

    private func readPassword(_ arguments: [String]) throws -> String? {
        let result = try processRunner.run(
            executable: "/usr/bin/security",
            arguments: arguments,
            environment: [:],
            timeout: 30
        )
        guard result.succeeded else {
            if result.exitCode == Self.itemNotFoundExitCode { return nil }
            throw KeychainError.readFailed
        }
        let value = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func writePassword(
        _ arguments: [String],
        service: String,
        account: String?,
        context: KeychainAccessContext
    ) throws {
        let promptToken: KeychainPromptLogger.PromptToken?
        if processRunner is SystemProcessRunner {
            promptToken = promptLogger.beginPrompt(
                context: context,
                method: "/usr/bin/security add-generic-password -U",
                service: service,
                account: account,
                cacheReason: "write_bypass",
                silentCheck: "skipped(write)"
            )
        } else {
            promptToken = nil
        }

        let result: ProcessResult
        do {
            result = try processRunner.run(
                executable: "/usr/bin/security",
                arguments: arguments,
                environment: [:],
                timeout: 30
            )
        } catch {
            if let promptToken {
                let elapsedMs = max(0, Int((Date().timeIntervalSince(promptToken.startedAt) * 1_000).rounded()))
                promptLogger.endPrompt(
                    promptToken,
                    outcome: "error(\(error.localizedDescription))",
                    likelyDialogShown: KeychainPromptLogger.isLikelyDialogOutcome(elapsedMs: elapsedMs)
                )
            }
            throw error
        }

        if let promptToken {
            let elapsedMs = max(0, Int((Date().timeIntervalSince(promptToken.startedAt) * 1_000).rounded()))
            promptLogger.endPrompt(
                promptToken,
                outcome: result.succeeded ? "success" : "failed(exit=\(result.exitCode))",
                likelyDialogShown: KeychainPromptLogger.isLikelyDialogOutcome(
                    elapsedMs: elapsedMs,
                    exitCode: result.succeeded ? nil : result.exitCode
                )
            )
        }

        guard result.succeeded else {
            throw KeychainError.writeFailed
        }
    }

    private func currentUserAccount() -> String {
        let processUser = ProcessInfo.processInfo.environment["USER"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return processUser?.isEmpty == false ? processUser! : NSUserName()
    }
}

enum KeychainError: LocalizedError {
    case readFailed
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .readFailed: "Keychain could not be read."
        case .writeFailed: "Keychain could not be updated."
        }
    }
}

func expandHome(_ path: String) -> String {
    guard path == "~" || path.hasPrefix("~/") else { return path }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return path == "~" ? home : home + String(path.dropFirst())
}
