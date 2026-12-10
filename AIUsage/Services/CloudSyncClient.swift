import CommonCrypto
import Foundation
import Security

struct CloudSyncConnection: Codable, Equatable, Sendable {
    let origin: URL
    let id: String
    let name: String
    let role: CloudSyncRole
    let account: String

    var keychainAccount: String { "\(origin.absoluteString)|\(id)" }
}

enum CloudSyncError: LocalizedError {
    case invalidURL, keychain, invalidResponse, invalidLogin, accountExists, invalidUsername, weakPassword
    case status(Int)

    var errorDescription: String? {
        switch self {
        case .invalidURL: L10n.tr("Enter the HTTPS address of your sync service.")
        case .keychain: L10n.tr("Could not access the sync key in Keychain.")
        case .invalidResponse: L10n.tr("The sync service returned an unexpected response.")
        case .invalidLogin: L10n.tr("Check your account and password.")
        case .accountExists: L10n.tr("This account name is taken. Sign in if it is yours.")
        case .invalidUsername: L10n.tr("Use 3–32 letters, numbers, underscores, or hyphens for your account name.")
        case .weakPassword: L10n.tr("Use a password with at least 12 characters and at most 256 UTF-8 bytes.")
        case .status(429): L10n.tr("Too many sync requests. Try again shortly.")
        case .status: L10n.tr("The sync service could not complete the request.")
        }
    }
}

struct CloudSyncClient: Sendable {
    static let defaultServer = "https://ai-usage-cloud-sync.ai-usage-cloud-sync.workers.dev"

    var session = URLSession(configuration: Self.configuration, delegate: NoRedirects(), delegateQueue: nil)

    private static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        return configuration
    }

    static func origin(from input: String) throws -> URL {
        guard var parts = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.scheme?.lowercased() == "https" ||
                (parts.scheme?.lowercased() == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host)),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else { throw CloudSyncError.invalidURL }
        parts.path = ""
        guard let url = parts.url else { throw CloudSyncError.invalidURL }
        return url
    }

    func authorize(
        origin: URL, account: String, password: String, name: String,
        role: CloudSyncRole, installationID: String, registering: Bool
    ) async throws -> (connection: CloudSyncConnection, token: String) {
        struct Credentials: Encodable {
            let account: String
            var verifier: String?
            var salt: String?
            var key: String?
            let name: String
            let role: CloudSyncRole
            let installationId: String
        }
        struct Account: Encodable { let account: String }
        struct Salt: Decodable { let salt: String }
        struct Authorization: Decodable {
            struct Device: Decodable {
                let id: String
                let name: String
                let role: CloudSyncRole
            }
            let account: String
            let device: Device
            let token: String
        }

        let account = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var credentials = Credentials(account: account, name: name, role: role, installationId: installationID)
        if !registering && account.contains("@") {
            credentials.key = password
        } else {
            guard account.range(of: #"^[a-z0-9][a-z0-9_-]{2,31}$"#, options: .regularExpression) != nil else {
                throw registering ? CloudSyncError.invalidUsername : CloudSyncError.invalidLogin
            }
            if registering {
                guard password.count >= 12, password.utf8.count <= 256 else { throw CloudSyncError.weakPassword }
                credentials.salt = try Self.randomSalt()
            }
            let salt: String
            if let localSalt = credentials.salt {
                salt = localSalt
            } else {
                do {
                    let (data, _) = try await send(
                        origin, path: ["account", "salt"], method: "POST", body: try encode(Account(account: account))
                    )
                    salt = try decode(Salt.self, from: data).salt
                } catch CloudSyncError.status(401) {
                    throw CloudSyncError.invalidLogin
                }
            }
            credentials.verifier = try await Task.detached(priority: .userInitiated) {
                try Self.deriveVerifier(password: password, salt: salt)
            }.value
        }
        try Task.checkCancellation()

        let authorization: Authorization
        do {
            let (data, _) = try await send(
                origin, path: ["device", registering ? "register" : "login"],
                method: "POST", body: try encode(credentials)
            )
            authorization = try decode(Authorization.self, from: data)
        } catch CloudSyncError.status(401) {
            throw CloudSyncError.invalidLogin
        } catch CloudSyncError.status(409) {
            throw CloudSyncError.accountExists
        }
        guard authorization.account == account,
              authorization.token.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil else {
            throw CloudSyncError.invalidResponse
        }
        let connection = CloudSyncConnection(
            origin: origin, id: authorization.device.id, name: authorization.device.name,
            role: authorization.device.role, account: authorization.account
        )
        return (connection, authorization.token)
    }

    private static func randomSalt() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = bytes.withUnsafeMutableBytes { buffer in
            guard let address = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, address)
        }
        guard status == errSecSuccess else { throw CloudSyncError.invalidResponse }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func deriveVerifier(password: String, salt: String) throws -> String {
        let encodedSalt = Array(salt.utf8)
        guard encodedSalt.count == 32, password.utf8.count <= 256 else { throw CloudSyncError.invalidResponse }
        var saltBytes: [UInt8] = []
        for index in stride(from: 0, to: encodedSalt.count, by: 2) {
            let pair = String(decoding: encodedSalt[index...index + 1], as: UTF8.self)
            guard let byte = UInt8(pair, radix: 16) else { throw CloudSyncError.invalidResponse }
            saltBytes.append(byte)
        }
        let passwordBytes = Array(password.utf8CString)
        var result = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), passwordBytes, passwordBytes.count - 1, saltBytes, saltBytes.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &result, 32
        )
        guard status == kCCSuccess else { throw CloudSyncError.invalidResponse }
        return result.map { String(format: "%02x", $0) }.joined()
    }

    func report(
        _ samples: [CloudSyncSample], at timestamp: Date,
        connection: CloudSyncConnection, token: String
    ) async throws {
        struct Report: Encodable { let reportedAt: Date; let providers: [CloudSyncSample] }
        _ = try await send(
            connection.origin, path: ["snapshots"], method: "POST", token: token,
            body: try encode(Report(reportedAt: timestamp, providers: samples))
        )
    }

    func dashboard(
        connection: CloudSyncConnection, token: String, etag: String?
    ) async throws -> (CloudSyncDashboard?, String?) {
        let (data, response) = try await send(connection.origin, path: ["dashboard"], token: token, etag: etag)
        if response.statusCode == 304 { return (nil, etag) }
        return (try decode(CloudSyncDashboard.self, from: data), response.value(forHTTPHeaderField: "ETag"))
    }

    func signOut(connection: CloudSyncConnection, token: String, installationID: String) async throws {
        struct Input: Encodable { let installationId: String }
        _ = try await send(
            connection.origin, path: ["device", "sign-out"], method: "POST", token: token,
            body: try encode(Input(installationId: installationID))
        )
    }

    private func send(
        _ origin: URL,
        path: [String],
        method: String = "GET",
        token: String? = nil,
        etag: String? = nil,
        body: Data? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let endpoint = path.reduce(origin.appendingPathComponent("v1")) { $0.appendingPathComponent($1) }
        var request = URLRequest(url: endpoint)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw CloudSyncError.invalidResponse }
        guard (200..<300).contains(response.statusCode) || (response.statusCode == 304 && etag != nil) else {
            throw CloudSyncError.status(response.statusCode)
        }
        return (data, response)
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Int64((date.timeIntervalSince1970 * 1_000).rounded()))
        }
        return try encoder.encode(value)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw CloudSyncError.invalidResponse
        }
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

enum CloudSyncKeychain {
    private static func query(_ connection: CloudSyncConnection) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.burakgon.aiusage.cloud-sync",
            kSecAttrAccount as String: connection.keychainAccount,
        ]
    }

    static func read(_ connection: CloudSyncConnection) throws -> String {
        var attributes = query(connection)
        attributes[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(attributes as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let token = String(data: data, encoding: .utf8) else {
            throw CloudSyncError.keychain
        }
        return token
    }

    static func save(_ token: String, connection: CloudSyncConnection) throws {
        let query = query(connection)
        let value = [kSecValueData as String: Data(token.utf8)]
        let status = SecItemAdd(query.merging(value) { _, new in new } as CFDictionary, nil)
        if status == errSecDuplicateItem,
           SecItemUpdate(query as CFDictionary, value as CFDictionary) == errSecSuccess {
            return
        }
        guard status == errSecSuccess else { throw CloudSyncError.keychain }
    }

    static func remove(_ connection: CloudSyncConnection) throws {
        let status = SecItemDelete(query(connection) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CloudSyncError.keychain }
    }
}
