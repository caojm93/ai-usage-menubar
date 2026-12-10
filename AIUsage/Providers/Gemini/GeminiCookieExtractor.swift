import CommonCrypto
import CryptoKit
import Foundation
import LocalAuthentication
import os
import Security

struct GeminiCookieCandidate: Equatable, Sendable {
    let cookieHeader: String
    let source: String
}

protocol GeminiCookieExtracting: Sendable {
    func candidates(interactive: Bool) -> [GeminiCookieCandidate]
    func lazyCandidates(interactive: Bool) -> AnySequence<GeminiCookieCandidate>
}

extension GeminiCookieExtracting {
    func lazyCandidates(interactive: Bool) -> AnySequence<GeminiCookieCandidate> {
        AnySequence(candidates(interactive: interactive))
    }
}

enum GeminiCookieNormalizer {
    static let authCookieNames: Set<String> = [
        "__Secure-1PSID",
        "__Secure-3PSID",
        "SID",
        "__Host-1PLSID",
        "__Host-3PLSID",
        "SAPISID",
        "__Secure-1PAPISID",
        "__Secure-3PAPISID"
    ]

    static let matchingHosts: Set<String> = [
        "gemini.google.com",
        ".gemini.google.com",
        "google.com",
        ".google.com"
    ]

    /// Normalizes a manually pasted `Cookie` header or bare `__Secure-1PSID`
    /// session value, returning `nil` if empty or invalid.
    static func normalizeManualInput(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 32_768 else { return nil }

        if text.lowercased().hasPrefix("cookie:") {
            text = String(text.dropFirst("cookie:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if (text.hasPrefix("\"") && text.hasSuffix("\"")) ||
            (text.hasPrefix("'") && text.hasSuffix("'")) {
            text = String(text.dropFirst().dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { return nil }
        guard !text.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }) else {
            return nil
        }

        if !text.contains("=") {
            let wrapped = "__Secure-1PSID=\(text)"
            return hasGoogleSessionCookies(wrapped) ? wrapped : nil
        }

        var pairs: [String] = []
        var seen: Set<String> = []
        for segment in text.split(separator: ";") {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !value.isEmpty, seen.insert(name).inserted else {
                continue
            }
            pairs.append("\(name)=\(value)")
        }
        let joined = pairs.joined(separator: "; ")
        return hasGoogleSessionCookies(joined) ? joined : nil
    }

    /// Cookies that keep a Google web session valid; always sent first.
    static let essentialCookieNames: [String] = [
        "__Secure-1PSID", "__Secure-3PSID", "SID", "HSID", "SSID", "APISID", "SAPISID",
        "__Secure-1PAPISID", "__Secure-3PAPISID", "__Secure-1PSIDTS", "__Secure-3PSIDTS",
        "__Secure-1PSIDCC", "__Secure-3PSIDCC", "SIDCC", "__Host-1PLSID", "__Host-3PLSID",
        "LSID", "NID", "AEC", "SOCS", "__Secure-ENID"
    ]

    static let maxRequestCookieBytes = 7_168

    /// Cleans a stored or discovered header before it goes on the wire:
    /// drops malformed or non-ASCII pairs, keeps the first value per name,
    /// and keeps the header under Google's frontend limit (a too-large
    /// `Cookie` header gets HTTP 400) by sending session cookies first.
    static func sanitizedRequestHeader(_ header: String) -> String {
        var pairs: [(name: String, value: String)] = []
        var seen: Set<String> = []
        for segment in header.split(separator: ";") {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let name = String(parts[0]).trimmingCharacters(in: .whitespaces)
            let value = String(parts[1]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !value.isEmpty,
                  name.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F && $0 != 0x3D && $0 != 0x2C }),
                  value.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F && $0 != 0x3B }),
                  seen.insert(name).inserted else {
                continue
            }
            pairs.append((name, value))
        }
        guard !pairs.isEmpty else { return header }

        let joined = pairs.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        if joined.utf8.count <= maxRequestCookieBytes {
            return joined
        }

        let rank = Dictionary(
            uniqueKeysWithValues: essentialCookieNames.enumerated().map { ($1, $0) }
        )
        let ordered = pairs.enumerated().sorted { lhs, rhs in
            let l = rank[lhs.element.name] ?? (essentialCookieNames.count + lhs.offset)
            let r = rank[rhs.element.name] ?? (essentialCookieNames.count + rhs.offset)
            return l < r
        }.map(\.element)

        var kept: [String] = []
        var size = 0
        for pair in ordered {
            let item = "\(pair.name)=\(pair.value)"
            let added = item.utf8.count + (kept.isEmpty ? 0 : 2)
            if size + added > maxRequestCookieBytes, rank[pair.name] == nil {
                continue
            }
            kept.append(item)
            size += added
        }
        return kept.joined(separator: "; ")
    }

    static func hasGoogleSessionCookies(_ header: String) -> Bool {
        for segment in header.split(separator: ";") {
            let pair = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty, authCookieNames.contains(name) {
                return true
            }
        }
        return false
    }

    static func isMatchingGoogleDomain(_ domain: String) -> Bool {
        let lower = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return matchingHosts.contains(lower)
    }

    static func hostPriority(_ domain: String) -> Int {
        let lower = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "gemini.google.com" { return 3 }
        if lower == ".gemini.google.com" { return 2 }
        return 1
    }
}

/// Pure-Swift parser for macOS `Cookies.binarycookies` files used by
/// `HTTPCookieStorage`, `WKWebView`, and Safari.
enum GeminiBinaryCookiesParser {
    struct CookieRecord: Equatable, Sendable {
        let domain: String
        let name: String
        let path: String
        let value: String
        let expiresAt: Date?
    }

    static func extractGoogleCookieHeader(from data: Data, now: Date) -> String? {
        let records = parse(data)
        guard !records.isEmpty else { return nil }

        var chosen: [String: (value: String, priority: Int)] = [:]
        var orderedNames: [String] = []

        for record in records {
            guard GeminiCookieNormalizer.isMatchingGoogleDomain(record.domain) else {
                continue
            }
            let normalizedPath = record.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalizedPath.isEmpty || normalizedPath == "/" else {
                continue
            }
            if let expiresAt = record.expiresAt, expiresAt <= now {
                continue
            }
            guard isSafeCookieToken(record.name),
                  isSafeCookieValue(record.value) else {
                continue
            }
            let priority = GeminiCookieNormalizer.hostPriority(record.domain)
            if let existing = chosen[record.name] {
                if priority > existing.priority {
                    chosen[record.name] = (record.value, priority)
                }
            } else {
                orderedNames.append(record.name)
                chosen[record.name] = (record.value, priority)
            }
        }

        let pairs = orderedNames.compactMap { name -> String? in
            guard let entry = chosen[name] else { return nil }
            return "\(name)=\(entry.value)"
        }
        let header = pairs.joined(separator: "; ")
        return GeminiCookieNormalizer.hasGoogleSessionCookies(header) ? header : nil
    }

    static func parse(_ data: Data) -> [CookieRecord] {
        let bytes = [UInt8](data)
        guard bytes.count >= 12,
              bytes[0] == 0x63, bytes[1] == 0x6F,
              bytes[2] == 0x6F, bytes[3] == 0x6B,
              let pageCountU32 = readUInt32BE(bytes, at: 4) else {
            return []
        }

        let pageCount = Int(pageCountU32)
        guard pageCount > 0, pageCount <= 16_384 else { return [] }
        let tableEnd = 8 + pageCount * 4
        guard tableEnd <= bytes.count else { return [] }

        var pageSizes: [Int] = []
        pageSizes.reserveCapacity(pageCount)
        for index in 0..<pageCount {
            guard let size = readUInt32BE(bytes, at: 8 + index * 4) else {
                return []
            }
            pageSizes.append(Int(size))
        }

        var records: [CookieRecord] = []
        var pageStart = tableEnd
        for pageSize in pageSizes {
            guard pageSize >= 12, pageStart + pageSize <= bytes.count else {
                break
            }
            let pageEnd = pageStart + pageSize
            if let pageHeader = readUInt32BE(bytes, at: pageStart),
               pageHeader == 0x0000_0100,
               let cookieCountU32 = readUInt32LE(bytes, at: pageStart + 4) {
                let cookieCount = Int(cookieCountU32)
                let offsetsEnd = pageStart + 8 + cookieCount * 4
                if cookieCount > 0, cookieCount <= 65_536, offsetsEnd <= pageEnd {
                    for cookieIndex in 0..<cookieCount {
                        guard let relOffset = readUInt32LE(
                            bytes,
                            at: pageStart + 8 + cookieIndex * 4
                        ) else {
                            continue
                        }
                        let recordStart = pageStart + Int(relOffset)
                        if let record = parseRecord(
                            bytes,
                            start: recordStart,
                            pageEnd: pageEnd
                        ) {
                            records.append(record)
                        }
                    }
                }
            }
            pageStart = pageEnd
        }
        return records
    }

    private static func parseRecord(
        _ bytes: [UInt8],
        start: Int,
        pageEnd: Int
    ) -> CookieRecord? {
        guard start + 48 <= pageEnd,
              let sizeU32 = readUInt32LE(bytes, at: start) else {
            return nil
        }
        let size = Int(sizeU32)
        let recordEnd = min(pageEnd, start + max(size, 48))
        guard start + 48 <= recordEnd,
              let urlOffset = readUInt32LE(bytes, at: start + 16),
              let nameOffset = readUInt32LE(bytes, at: start + 20),
              let pathOffset = readUInt32LE(bytes, at: start + 24),
              let valueOffset = readUInt32LE(bytes, at: start + 28),
              let expiryBits = readUInt64LE(bytes, at: start + 40) else {
            return nil
        }

        guard let domain = readCString(bytes, from: start + Int(urlOffset), end: recordEnd),
              let name = readCString(bytes, from: start + Int(nameOffset), end: recordEnd),
              let path = readCString(bytes, from: start + Int(pathOffset), end: recordEnd),
              let value = readCString(bytes, from: start + Int(valueOffset), end: recordEnd),
              !domain.isEmpty,
              !name.isEmpty,
              !value.isEmpty else {
            return nil
        }

        let expirySeconds = Double(bitPattern: expiryBits)
        let expiresAt: Date? = expirySeconds.isFinite && expirySeconds > 0
            ? Date(timeIntervalSinceReferenceDate: expirySeconds)
            : nil

        return CookieRecord(
            domain: domain,
            name: name,
            path: path,
            value: value,
            expiresAt: expiresAt
        )
    }

    private static func readCString(
        _ bytes: [UInt8],
        from offset: Int,
        end: Int
    ) -> String? {
        guard offset >= 0, offset < end else { return nil }
        var cursor = offset
        while cursor < end && bytes[cursor] != 0 {
            cursor += 1
        }
        return String(bytes: bytes[offset..<cursor], encoding: .utf8)
    }

    private static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return (UInt32(bytes[offset]) << 24) |
            (UInt32(bytes[offset + 1]) << 16) |
            (UInt32(bytes[offset + 2]) << 8) |
            UInt32(bytes[offset + 3])
    }

    private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return UInt32(bytes[offset]) |
            (UInt32(bytes[offset + 1]) << 8) |
            (UInt32(bytes[offset + 2]) << 16) |
            (UInt32(bytes[offset + 3]) << 24)
    }

    private static func readUInt64LE(_ bytes: [UInt8], at offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= bytes.count,
              let low = readUInt32LE(bytes, at: offset),
              let high = readUInt32LE(bytes, at: offset + 4) else {
            return nil
        }
        return UInt64(low) | (UInt64(high) << 32)
    }

    fileprivate static func isSafeCookieToken(_ text: String) -> Bool {
        !text.isEmpty && !text.utf8.contains {
            $0 <= 0x20 || $0 == 0x7F || $0 == 0x3B || $0 == 0x3D
        }
    }

    fileprivate static func isSafeCookieValue(_ text: String) -> Bool {
        !text.isEmpty && !text.utf8.contains {
            $0 < 0x20 || $0 == 0x7F || $0 == 0x3B
        }
    }
}

/// Chromium `v10`/`v11` Safe Storage cookie decryption on macOS, including
/// Chrome 130+ (`meta` v24) 32-byte `SHA256(host_key)` domain binding prefix.
enum GeminiChromiumCrypto {
    private static let v10Prefix = Data([0x76, 0x31, 0x30])
    private static let v11Prefix = Data([0x76, 0x31, 0x31])

    static func derivedKey(passphrase: String) -> Data? {
        guard let saltData = "saltysalt".data(using: .utf8) else { return nil }
        var keyData = Data(repeating: 0, count: kCCKeySizeAES128)
        let keyLength = keyData.count
        let status = keyData.withUnsafeMutableBytes { keyBytes in
            passwordBytes(passphrase) { passPtr, passLen in
                saltData.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passPtr,
                        passLen,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress,
                        saltData.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                        1003,
                        keyBytes.bindMemory(to: UInt8.self).baseAddress,
                        keyLength
                    )
                }
            }
        }
        return status == kCCSuccess ? keyData : nil
    }

    static func decryptCookieValue(
        encrypted: Data,
        passphrase: String,
        hostKey: String
    ) -> String? {
        guard let key = derivedKey(passphrase: passphrase) else { return nil }
        return decryptCookieValue(encrypted: encrypted, key: key, hostKey: hostKey)
    }

    static func decryptCookieValue(
        encrypted: Data,
        key: Data,
        hostKey: String
    ) -> String? {
        guard encrypted.count > 3, key.count == kCCKeySizeAES128 else {
            return nil
        }
        let prefix = encrypted.prefix(3)
        guard prefix == v10Prefix || prefix == v11Prefix else {
            return nil
        }
        let ciphertext = Data(encrypted.dropFirst(3))
        guard !ciphertext.isEmpty else { return nil }

        let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
        var outLength = 0
        var outData = Data(repeating: 0, count: ciphertext.count + kCCBlockSizeAES128)
        let outCapacity = outData.count

        let status = outData.withUnsafeMutableBytes { outBytes in
            ciphertext.withUnsafeBytes { cipherBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            cipherBytes.baseAddress,
                            ciphertext.count,
                            outBytes.baseAddress,
                            outCapacity,
                            &outLength
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        outData.count = outLength

        var payload = outData
        if !hostKey.isEmpty, payload.count >= 32 {
            let expectedDigest = Data(SHA256.hash(data: Data(hostKey.utf8)))
            if payload.prefix(32) == expectedDigest {
                payload = Data(payload.dropFirst(32))
            }
        }

        if let direct = cleanUTF8Value(payload) {
            return direct
        }
        if payload.count > 32,
           let stripped = cleanUTF8Value(Data(payload.dropFirst(32))) {
            return stripped
        }
        return nil
    }

    private static func cleanUTF8Value(_ data: Data) -> String? {
        guard let decoded = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GeminiBinaryCookiesParser.isSafeCookieValue(trimmed) else {
            return nil
        }
        return trimmed
    }

    private static func passwordBytes<R>(
        _ password: String,
        _ body: (UnsafePointer<Int8>?, Int) -> R
    ) -> R {
        let utf8 = Array(password.utf8CString)
        return utf8.withUnsafeBufferPointer { buffer in
            body(buffer.baseAddress, max(buffer.count - 1, 0))
        }
    }
}

/// Reads Safe Storage passphrases using `LAContext.interactionNotAllowed` so
/// background refreshes never trigger macOS Keychain authorization dialogs.
struct GeminiSafeStorageKeyReader: Sendable {
    private struct CacheKey: Hashable, Sendable {
        let service: String
        let account: String?
        let interactive: Bool
    }

    private struct CacheEntry: Sendable {
        let passphrase: String?
        let expiresAt: Date
    }

    private static let cache = OSAllocatedUnfairLock(
        initialState: [CacheKey: CacheEntry]()
    )

    func passphrase(
        service: String,
        account: String?,
        interactive: Bool
    ) -> String? {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return nil
        }

        let now = Date()
        let key = CacheKey(
            service: service,
            account: account,
            interactive: interactive
        )
        let cacheStatus: String
        if let cached = Self.cache.withLock({ store -> CacheEntry? in
            if let entry = store[key], entry.expiresAt > now {
                return entry
            }
            return nil
        }) {
            return cached.passphrase
        } else {
            cacheStatus = Self.cache.withLock { store -> String in
                if let expired = store.removeValue(forKey: key) {
                    let age = max(0, Int(now.timeIntervalSince(expired.expiresAt).rounded()))
                    return "expired(over=\(age)s)"
                }
                return "cold_miss"
            }
        }

        let silentQuery = Self.makeQuery(
            service: service,
            account: account,
            interactionNotAllowed: true
        )
        var silentItem: CFTypeRef?
        let silentStatus = SecItemCopyMatching(silentQuery as CFDictionary, &silentItem)

        let resolved: String?
        if silentStatus == errSecSuccess,
           let data = silentItem as? Data,
           let text = String(data: data, encoding: .utf8)?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            resolved = text
        } else if silentStatus == errSecItemNotFound || !interactive {
            resolved = nil
        } else {
            let promptToken = KeychainPromptLogger.shared.beginPrompt(
                context: KeychainAccessContext(
                    caller: "GeminiSafeStorageKeyReader.passphrase",
                    reason: "decrypt browser Safe Storage cookies for interactive Gemini import"
                ),
                method: "SecItemCopyMatching (interactive=true)",
                service: service,
                account: account,
                cacheReason: cacheStatus,
                silentCheck: KeychainPromptLogger.describeOSStatus(silentStatus)
            )
            let interactiveQuery = Self.makeQuery(
                service: service,
                account: account,
                interactionNotAllowed: false
            )
            var item: CFTypeRef?
            let status = SecItemCopyMatching(interactiveQuery as CFDictionary, &item)
            let elapsedMs = max(0, Int((Date().timeIntervalSince(promptToken.startedAt) * 1_000).rounded()))
            if status == errSecSuccess,
               let data = item as? Data,
               let text = String(data: data, encoding: .utf8)?
                   .trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                resolved = text
                KeychainPromptLogger.shared.endPrompt(
                    promptToken,
                    outcome: "success",
                    likelyDialogShown: KeychainPromptLogger.isLikelyDialogOutcome(
                        elapsedMs: elapsedMs,
                        osStatus: status
                    )
                )
            } else {
                resolved = nil
                KeychainPromptLogger.shared.endPrompt(
                    promptToken,
                    outcome: "status=\(KeychainPromptLogger.describeOSStatus(status))",
                    likelyDialogShown: KeychainPromptLogger.isLikelyDialogOutcome(
                        elapsedMs: elapsedMs,
                        osStatus: status
                    )
                )
            }
        }

        let ttl: TimeInterval = resolved != nil ? 6 * 3_600 : 30 * 60
        Self.cache.withLock { store in
            store[key] = CacheEntry(
                passphrase: resolved,
                expiresAt: now.addingTimeInterval(ttl)
            )
            if resolved != nil, interactive {
                let silentKey = CacheKey(
                    service: service,
                    account: account,
                    interactive: false
                )
                store[silentKey] = CacheEntry(
                    passphrase: resolved,
                    expiresAt: now.addingTimeInterval(ttl)
                )
            }
        }
        return resolved
    }

    private static func makeQuery(
        service: String,
        account: String?,
        interactionNotAllowed: Bool
    ) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = interactionNotAllowed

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
        return query
    }
}

struct SystemGeminiCookieExtractor: GeminiCookieExtracting {
    private struct ChromiumSource {
        let label: String
        let basePath: String
        let safeStorageLabels: [(service: String, account: String?)]
    }

    private enum LazyStep {
        case binaryCookies(path: String, source: String)
        case sqlite(
            path: String,
            source: String,
            safeStorageLabels: [(service: String, account: String?)],
            interactive: Bool
        )
    }

    let runner: ProcessRunning
    let safeStorage: GeminiSafeStorageKeyReader
    let dateProvider: DateProviding
    let homeDirectory: String

    init(
        runner: ProcessRunning = SystemProcessRunner(),
        safeStorage: GeminiSafeStorageKeyReader = GeminiSafeStorageKeyReader(),
        dateProvider: DateProviding = SystemDateProvider(),
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) {
        self.runner = runner
        self.safeStorage = safeStorage
        self.dateProvider = dateProvider
        self.homeDirectory = homeDirectory
    }

    /// Lazily reads cookie sources one at a time, starting with zero-prompt
    /// stores (`Gemini.app` binarycookies, Safari, Firefox) and only touching
    /// Chromium Safe Storage if earlier sources did not work.
    func lazyCandidates(interactive: Bool) -> AnySequence<GeminiCookieCandidate> {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil,
           homeDirectory == FileManager.default.homeDirectoryForCurrentUser.path {
            return AnySequence([])
        }

        let now = dateProvider.now()
        var steps: [LazyStep] = []

        // 1. Zero-prompt sources first
        for binaryPath in geminiDesktopBinaryCookiePaths() {
            steps.append(.binaryCookies(path: binaryPath, source: "Gemini.app"))
        }
        for safariPath in safariBinaryCookiePaths() {
            steps.append(.binaryCookies(path: safariPath, source: "Safari"))
        }
        for firefoxDB in firefoxCookiePaths() {
            steps.append(.sqlite(
                path: firefoxDB,
                source: "Firefox",
                safeStorageLabels: [],
                interactive: false
            ))
        }

        // 2. Gemini.app SQLite (if Chromium-backed)
        for sqlitePath in geminiDesktopSQLiteCookiePaths() {
            steps.append(.sqlite(
                path: sqlitePath,
                source: "Gemini.app",
                safeStorageLabels: [
                    ("Gemini Safe Storage", nil),
                    ("Google Gemini Safe Storage", nil),
                    ("Chrome Safe Storage", "Chrome")
                ],
                interactive: interactive
            ))
        }

        // 3. Chromium browsers one by one
        for source in chromiumSources() {
            for dbPath in chromiumProfileCookiePaths(basePath: source.basePath) {
                steps.append(.sqlite(
                    path: dbPath,
                    source: source.label,
                    safeStorageLabels: source.safeStorageLabels,
                    interactive: interactive
                ))
            }
        }

        let plannedSteps = steps
        return AnySequence {
            var index = 0
            var seenHeaders: Set<String> = []
            return AnyIterator {
                while index < plannedSteps.count {
                    let step = plannedSteps[index]
                    index += 1
                    let resolved: (header: String?, source: String)
                    switch step {
                    case let .binaryCookies(path, source):
                        let header = (try? Data(contentsOf: URL(fileURLWithPath: path)))
                            .flatMap {
                                GeminiBinaryCookiesParser.extractGoogleCookieHeader(
                                    from: $0,
                                    now: now
                                )
                            }
                        resolved = (header, source)
                    case let .sqlite(path, source, labels, allowPrompt):
                        let header = extractSQLiteCookieHeader(
                            at: path,
                            safeStorageLabels: labels,
                            interactive: allowPrompt
                        )
                        resolved = (header, source)
                    }

                    if let header = resolved.header,
                       GeminiCookieNormalizer.hasGoogleSessionCookies(header),
                       seenHeaders.insert(header).inserted {
                        return GeminiCookieCandidate(
                            cookieHeader: header,
                            source: resolved.source
                        )
                    }
                }
                return nil
            }
        }
    }

    func candidates(interactive: Bool) -> [GeminiCookieCandidate] {
        Array(lazyCandidates(interactive: interactive))
    }

    private func geminiDesktopBinaryCookiePaths() -> [String] {
        let fm = FileManager.default
        var paths: [String] = []

        for parent in [
            "\(homeDirectory)/Library/HTTPStorages",
            "\(homeDirectory)/Library/WebKit",
            "\(homeDirectory)/Library/Containers"
        ] {
            guard let entries = try? fm.contentsOfDirectory(atPath: parent) else {
                continue
            }
            for entry in entries where entry.localizedCaseInsensitiveContains("gemini") {
                paths.append(contentsOf: findFiles(
                    under: "\(parent)/\(entry)",
                    maxDepth: 5,
                    matching: { $0.lowercased().hasSuffix(".binarycookies") }
                ))
            }
        }

        paths.append(contentsOf: findFiles(
            under: "\(homeDirectory)/Library/Application Support/Google/Gemini",
            maxDepth: 4,
            matching: { $0.lowercased().hasSuffix(".binarycookies") }
        ))

        return uniqueExistingPaths(paths)
    }

    private func geminiDesktopSQLiteCookiePaths() -> [String] {
        let names: Set<String> = ["cookies", "cookies.sqlite", "httpstorages.sqlite"]
        var paths = findFiles(
            under: "\(homeDirectory)/Library/Application Support/Google/Gemini",
            maxDepth: 4,
            matching: { names.contains($0.lowercased()) }
        )
        for parent in [
            "\(homeDirectory)/Library/HTTPStorages",
            "\(homeDirectory)/Library/WebKit"
        ] {
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: parent) {
                for entry in entries where entry.localizedCaseInsensitiveContains("gemini") {
                    paths.append(contentsOf: findFiles(
                        under: "\(parent)/\(entry)",
                        maxDepth: 4,
                        matching: { names.contains($0.lowercased()) }
                    ))
                }
            }
        }
        return uniqueExistingPaths(paths)
    }

    private func safariBinaryCookiePaths() -> [String] {
        uniqueExistingPaths([
            "\(homeDirectory)/Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies",
            "\(homeDirectory)/Library/Containers/com.apple.Safari/Data/Library/WebKit/WebsiteData/Default/Cookies/Cookies.binarycookies",
            "\(homeDirectory)/Library/Cookies/Cookies.binarycookies"
        ])
    }

    private func firefoxCookiePaths() -> [String] {
        uniqueExistingPaths(findFiles(
            under: "\(homeDirectory)/Library/Application Support/Firefox/Profiles",
            maxDepth: 3,
            matching: { $0 == "cookies.sqlite" }
        ))
    }

    private func chromiumSources() -> [ChromiumSource] {
        let appSupport = "\(homeDirectory)/Library/Application Support"
        return [
            ChromiumSource(
                label: "Arc",
                basePath: "\(appSupport)/Arc/User Data",
                safeStorageLabels: [
                    ("Arc Safe Storage", "Arc"),
                    ("Arc Safe Storage", nil)
                ]
            ),
            ChromiumSource(
                label: "Chrome",
                basePath: "\(appSupport)/Google/Chrome",
                safeStorageLabels: [
                    ("Chrome Safe Storage", "Chrome"),
                    ("Chrome Safe Storage", nil)
                ]
            ),
            ChromiumSource(
                label: "Edge",
                basePath: "\(appSupport)/Microsoft Edge",
                safeStorageLabels: [
                    ("Microsoft Edge Safe Storage", "Microsoft Edge"),
                    ("Microsoft Edge Safe Storage", nil)
                ]
            ),
            ChromiumSource(
                label: "Brave",
                basePath: "\(appSupport)/BraveSoftware/Brave-Browser",
                safeStorageLabels: [
                    ("Brave Safe Storage", "Brave"),
                    ("Brave Safe Storage", nil)
                ]
            ),
            ChromiumSource(
                label: "Chromium",
                basePath: "\(appSupport)/Chromium",
                safeStorageLabels: [
                    ("Chromium Safe Storage", "Chromium"),
                    ("Chromium Safe Storage", nil)
                ]
            ),
            ChromiumSource(
                label: "Vivaldi",
                basePath: "\(appSupport)/Vivaldi",
                safeStorageLabels: [
                    ("Vivaldi Safe Storage", "Vivaldi"),
                    ("Vivaldi Safe Storage", nil)
                ]
            ),
            ChromiumSource(
                label: "Opera",
                basePath: "\(appSupport)/com.operasoftware.Opera",
                safeStorageLabels: [
                    ("Opera Safe Storage", "Opera"),
                    ("Opera Safe Storage", nil)
                ]
            )
        ]
    }

    private func chromiumProfileCookiePaths(basePath: String) -> [String] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: basePath) else {
            return []
        }
        let profileDirs = entries.filter {
            $0 == "Default" || $0.hasPrefix("Profile ")
        }.sorted { lhs, rhs in
            if lhs == "Default" { return true }
            if rhs == "Default" { return false }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }

        var paths: [String] = []
        for dir in profileDirs {
            for relative in ["Network/Cookies", "Cookies"] {
                let candidate = "\(basePath)/\(dir)/\(relative)"
                if fm.fileExists(atPath: candidate) {
                    paths.append(candidate)
                }
            }
        }
        return paths
    }

    private func extractSQLiteCookieHeader(
        at databasePath: String,
        safeStorageLabels: [(service: String, account: String?)],
        interactive: Bool
    ) -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: databasePath),
              fm.isExecutableFile(atPath: "/usr/bin/sqlite3") else {
            return nil
        }

        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("aiusage-gemini-\(UUID().uuidString)", isDirectory: true)
        guard (try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true)) != nil else {
            return nil
        }
        defer { try? fm.removeItem(at: tempDir) }

        let tempDB = tempDir.appendingPathComponent("cookies.sqlite").path
        guard (try? fm.copyItem(atPath: databasePath, toPath: tempDB)) != nil else {
            return nil
        }
        // Copy WAL/SHM companions when present so uncommitted live browser cookies are visible.
        for suffix in ["-wal", "-shm"] {
            let companion = databasePath + suffix
            if fm.fileExists(atPath: companion) {
                try? fm.copyItem(atPath: companion, toPath: tempDB + suffix)
            }
        }

        let hostList = "'gemini.google.com', '.gemini.google.com', 'google.com', '.google.com'"
        let queries = [
            "SELECT name, value, hex(encrypted_value), host_key FROM cookies WHERE LOWER(host_key) IN (\(hostList)) AND (path = '/' OR path = '') ORDER BY LENGTH(host_key) DESC, expires_utc DESC, name;",
            "SELECT name, value, '', host FROM moz_cookies WHERE LOWER(host) IN (\(hostList)) AND (path = '/' OR path = '') ORDER BY LENGTH(host) DESC, expiry DESC, name;",
            "SELECT name, value, hex(encrypted_value), domain FROM Cookies WHERE LOWER(domain) IN (\(hostList)) ORDER BY LENGTH(domain) DESC, name;"
        ]

        var didResolveKey = false
        var cachedKey: Data?

        func resolveKey() -> Data? {
            if didResolveKey {
                return cachedKey
            }
            didResolveKey = true
            for item in safeStorageLabels {
                if let passphrase = safeStorage.passphrase(
                    service: item.service,
                    account: item.account,
                    interactive: interactive
                ),
                   let key = GeminiChromiumCrypto.derivedKey(passphrase: passphrase) {
                    cachedKey = key
                    return key
                }
            }
            return nil
        }

        for query in queries {
            guard let result = try? runner.run(
                executable: "/usr/bin/sqlite3",
                arguments: ["-readonly", "-separator", "\t", tempDB, query],
                environment: [:],
                timeout: 5
            ), result.succeeded, !result.stdout.isEmpty else {
                continue
            }

            var pairs: [String] = []
            var seenNames: Set<String> = []
            for line in result.stdout.split(whereSeparator: \.isNewline) {
                let parts = line.split(
                    separator: "\t",
                    maxSplits: 3,
                    omittingEmptySubsequences: false
                )
                guard parts.count >= 4 else { continue }
                let name = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                guard GeminiBinaryCookiesParser.isSafeCookieToken(name),
                      !seenNames.contains(name) else {
                    continue
                }
                let plain = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                let encryptedHex = parts[2].trimmingCharacters(in: .whitespacesAndNewlines)
                let hostKey = parts[3].trimmingCharacters(in: .whitespacesAndNewlines)

                let resolvedValue: String?
                if !plain.isEmpty, GeminiBinaryCookiesParser.isSafeCookieValue(plain) {
                    resolvedValue = plain
                } else if !encryptedHex.isEmpty,
                          let encryptedData = Self.hexData(encryptedHex),
                          let key = resolveKey() {
                    resolvedValue = GeminiChromiumCrypto.decryptCookieValue(
                        encrypted: encryptedData,
                        key: key,
                        hostKey: hostKey
                    )
                } else {
                    resolvedValue = nil
                }

                if let resolvedValue, !resolvedValue.isEmpty {
                    seenNames.insert(name)
                    pairs.append("\(name)=\(resolvedValue)")
                }
            }

            let header = pairs.joined(separator: "; ")
            if GeminiCookieNormalizer.hasGoogleSessionCookies(header) {
                return header
            }
        }
        return nil
    }

    private func findFiles(
        under rootPath: String,
        maxDepth: Int,
        matching predicate: (String) -> Bool
    ) -> [String] {
        let fm = FileManager.default
        var isDir = ObjCBool(false)
        guard fm.fileExists(atPath: rootPath, isDirectory: &isDir), isDir.boolValue else {
            return []
        }

        let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
        let rootComponentsCount = rootURL.standardizedFileURL.pathComponents.count
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsPackageDescendants]
        ) else {
            return []
        }

        var matches: [String] = []
        for case let url as URL in enumerator {
            let depth = url.standardizedFileURL.pathComponents.count - rootComponentsCount
            if depth > maxDepth {
                enumerator.skipDescendants()
                continue
            }
            if predicate(url.lastPathComponent) {
                matches.append(url.path)
            }
        }
        return matches.sorted()
    }

    private func uniqueExistingPaths(_ paths: [String]) -> [String] {
        let fm = FileManager.default
        var seen: Set<String> = []
        var existing: [String] = []
        for path in paths where seen.insert(path).inserted {
            var isDir = ObjCBool(false)
            if fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue {
                existing.append(path)
            }
        }
        return existing
    }

    private static func hexData(_ hex: String) -> Data? {
        guard !hex.isEmpty, hex.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else {
                return nil
            }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }
}
