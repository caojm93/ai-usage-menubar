import Foundation
import Observation
import UserNotifications

@MainActor
@Observable
final class CloudSyncController {
    private(set) var connection: CloudSyncConnection?
    private(set) var dashboard: CloudSyncDashboard?
    private(set) var lastSyncAt: Date?
    private(set) var isAuthenticating = false
    private(set) var isSyncing = false
    private(set) var isSigningOut = false
    private(set) var errorMessage: String?
    private(set) var nativeNotifications = false
    var source: String? {
        didSet {
            if let connection {
                defaults.set(source, forKey: sourceKey(connection))
            }
        }
    }

    var remoteDevices: [CloudSyncDevice] {
        dashboard?.devices.filter { $0.role != .viewer && $0.id != connection?.id } ?? []
    }

    var usesRemoteSource: Bool {
        connection?.role == .viewer || (connection?.role == .hybrid && source != nil)
    }

    var selectedDevice: CloudSyncDevice? {
        guard usesRemoteSource else { return nil }
        if let source, let selected = remoteDevices.first(where: { $0.id == source }) {
            return selected
        }
        if connection?.role == .viewer {
            return remoteDevices.first(where: { $0.id == dashboard?.monitorDeviceId }) ?? remoteDevices.first
        }
        return nil
    }

    @ObservationIgnored private let store: UsageStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let client = CloudSyncClient()
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var cadenceTask: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false
    @ObservationIgnored private var lastReportAt: Date?
    @ObservationIgnored private var lastSamples: [CloudSyncSample] = []
    @ObservationIgnored private var etag: String?
    private static let connectionKey = "cloudSync.connection"
    private static let installationKey = "cloudSync.installationID"
    private static let serviceKey = "cloudSync.service"

    var serviceAddress: String {
        connection?.origin.absoluteString ??
            defaults.string(forKey: Self.serviceKey) ?? CloudSyncClient.defaultServer
    }

    init(store: UsageStore, defaults: UserDefaults) {
        self.store = store
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.connectionKey),
           let connection = try? JSONDecoder().decode(CloudSyncConnection.self, from: data) {
            self.connection = connection
            source = defaults.string(forKey: sourceKey(connection))
            nativeNotifications = defaults.object(forKey: notificationKey(connection)) != nil
            store.setLocalCollectionEnabled(connection.role != .viewer)
        }
        store.onUsageChange = { [weak self] in
            guard let self, self.connection?.role != .viewer else { return }
            self.requestSync()
        }
    }

    func start() {
        guard connection != nil, cadenceTask == nil else { return }
        cadenceTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.requestSync()
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    return
                }
            }
        }
    }

    func stop() {
        cadenceTask?.cancel()
        cadenceTask = nil
        syncTask?.cancel()
        syncAgain = false
    }

    func authenticate(
        server: String, account: String, password: String, role: CloudSyncRole, name: String, registering: Bool
    ) async {
        guard connection == nil, !isAuthenticating else { return }
        isAuthenticating = true
        errorMessage = nil
        defer { isAuthenticating = false }
        do {
            let origin = try CloudSyncClient.origin(from: server)
            let cleanedName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
            let deviceName = cleanedName.isEmpty ? "Mac" : cleanedName
            let result = try await client.authorize(
                origin: origin, account: account, password: password, name: deviceName,
                role: role, installationID: installationID, registering: registering
            )
            let connection = result.connection
            do {
                try CloudSyncKeychain.save(result.token, connection: connection)
            } catch {
                try? await client.signOut(connection: connection, token: result.token, installationID: installationID)
                throw error
            }
            defaults.set(origin.absoluteString, forKey: Self.serviceKey)
            defaults.set(try JSONEncoder().encode(connection), forKey: Self.connectionKey)
            self.connection = connection
            source = defaults.string(forKey: sourceKey(connection))
            nativeNotifications = defaults.object(forKey: notificationKey(connection)) != nil
            token = result.token
            store.setLocalCollectionEnabled(connection.role != .viewer)
            start()
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    func signOut() async {
        guard let connection, !isSigningOut else { return }
        isSigningOut = true
        defer { isSigningOut = false }
        do {
            let key = try token ?? CloudSyncKeychain.read(connection)
            try await client.signOut(connection: connection, token: key, installationID: installationID)
            clearConnection(connection)
        } catch CloudSyncError.status(401) {
            clearConnection(connection)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func requestSync() {
        guard connection != nil, !isSigningOut else { return }
        if syncTask != nil {
            syncAgain = true
            return
        }
        syncTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.syncAgain = false
                await self.sync()
            } while self.syncAgain && !Task.isCancelled
            self.syncTask = nil
            if self.syncAgain { self.requestSync() }
        }
    }

    func setNativeNotifications(_ enabled: Bool) async {
        guard let connection else { return }
        if enabled {
            let authorized = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])) == true
            guard self.connection == connection else { return }
            guard authorized else {
                errorMessage = L10n.tr("Allow AI Usage notifications in System Settings.")
                return
            }
            defaults.set(Date(), forKey: notificationKey(connection))
        } else {
            defaults.removeObject(forKey: notificationKey(connection))
        }
        nativeNotifications = enabled
    }

    func menuBarGroups(
        preferences: AppPreferences, now: Date
    ) -> [MenuBarProviderReadings] {
        guard let selectedDevice else { return [] }
        let groups = preferences.menuBarProviderConfigurations
            .filter { selectedDevice.state(for: $0.provider, now: now)?.snapshot?.availableMenuBarItems.isEmpty == false }
        let configurations = groups.isEmpty
            ? preferences.providerOrder.compactMap { provider -> MenuBarProviderConfiguration? in
                guard let items = selectedDevice.state(for: provider, now: now)?.snapshot?.availableMenuBarItems,
                      let item = AppPreferences.defaultMenuBarItem(for: provider, in: items) else { return nil }
                return MenuBarProviderConfiguration(provider: provider, metrics: [item.metric])
            }
            : groups

        return configurations.compactMap { configuration in
            guard let state = selectedDevice.state(for: configuration.provider, now: now),
                  let snapshot = state.snapshot else { return nil }
            let mode = preferences.usageDisplayMode
            var metrics = configuration.metrics.filter { snapshot.menuBarValue(for: $0, displayMode: mode) != nil }
            if metrics.isEmpty, let fallback = AppPreferences.defaultMenuBarItem(
                for: configuration.provider, in: snapshot.availableMenuBarItems
            ) {
                metrics = [fallback.metric]
            }
            let readings = metrics.compactMap { metric in
                snapshot.menuBarValue(for: metric, displayMode: mode).map { value in
                    MenuBarReading(
                        provider: configuration.provider, metric: metric, value: value,
                        displayMode: mode, isStale: state.isStale,
                        isAtRisk: !state.isStale && snapshot.isAtRisk(metric, now: now)
                    )
                }
            }
            return MenuBarProviderReadings(
                provider: configuration.provider, selectedMetrics: configuration.metrics, readings: readings
            )
        }
    }

    private func sync() async {
        guard let connection, !isSigningOut else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let token = try token ?? CloudSyncKeychain.read(connection)
            self.token = token
            let currentTime = Date()
            if connection.role != .viewer, store.lastAttemptAt != nil {
                let samples = ProviderID.allCases.compactMap { provider -> CloudSyncSample? in
                    guard store.isProviderVisibleInDashboard(provider),
                          let state = store.states[provider],
                          let attemptedAt = store.attemptedAtByProvider[provider] else { return nil }
                    return CloudSyncSample(state: state, attemptedAt: attemptedAt)
                }
                let changed = samples.count != lastSamples.count || zip(samples, lastSamples).contains {
                    $0.materiallyDiffers(from: $1)
                }
                if changed || lastReportAt.map({ currentTime.timeIntervalSince($0) >= 10 * 60 }) != false {
                    try await client.report(samples, at: currentTime, connection: connection, token: token)
                    try Task.checkCancellation()
                    guard self.connection == connection else { return }
                    lastReportAt = currentTime
                    lastSamples = samples
                }
            }
            let (latest, etag) = try await client.dashboard(connection: connection, token: token, etag: etag)
            try Task.checkCancellation()
            guard self.connection == connection else { return }
            if let latest { dashboard = latest }
            self.etag = etag
            lastSyncAt = Date()
            errorMessage = nil
            if let dashboard {
                await notify(dashboard, connection: connection)
            }
        } catch CloudSyncError.status(401) {
            if !Task.isCancelled, self.connection == connection {
                clearConnection(connection)
                errorMessage = L10n.tr("This Mac’s cloud access was revoked.")
            }
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    private func notify(_ dashboard: CloudSyncDashboard, connection: CloudSyncConnection) async {
        guard let enabledAt = defaults.object(forKey: notificationKey(connection)) as? Date else { return }
        let cursor = "cloudSync.alertCursor.\(connection.keychainAccount)"
        let last = defaults.integer(forKey: cursor)
        let now = Date()
        for alert in dashboard.alerts.reversed() where alert.id > last && alert.createdAt >= enabledAt {
            guard self.connection == connection, nativeNotifications, !Task.isCancelled else { return }
            guard alert.canNotify(at: now, rules: dashboard.rules) else {
                defaults.set(alert.id, forKey: cursor)
                continue
            }
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.detail
            content.sound = .default
            do {
                try await UNUserNotificationCenter.current().add(
                    UNNotificationRequest(identifier: "cloud-alert-\(connection.id)-\(alert.id)", content: content, trigger: nil)
                )
                defaults.set(alert.id, forKey: cursor)
            } catch {
                return
            }
        }
    }

    private func clearConnection(_ connection: CloudSyncConnection) {
        stop()
        defer { store.setLocalCollectionEnabled(true) }
        defaults.set(connection.origin.absoluteString, forKey: Self.serviceKey)
        defaults.removeObject(forKey: Self.connectionKey)
        self.connection = nil
        source = nil
        token = nil
        dashboard = nil
        etag = nil
        lastSyncAt = nil
        lastSamples = []
        lastReportAt = nil
        nativeNotifications = false
        errorMessage = nil
        do {
            try CloudSyncKeychain.remove(connection)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var installationID: String {
        if let id = defaults.string(forKey: Self.installationKey) { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: Self.installationKey)
        return id
    }

    private func sourceKey(_ connection: CloudSyncConnection) -> String {
        "cloudSync.source.\(connection.keychainAccount)"
    }

    private func notificationKey(_ connection: CloudSyncConnection) -> String {
        "cloudSync.notifications.\(connection.keychainAccount)"
    }
}
