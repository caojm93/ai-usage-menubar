import AppKit
import SwiftUI

struct DashboardView: View {
    @Environment(\.appLanguage) private var appLanguage
    @Bindable var store: UsageStore
    @Bindable var launchAtLogin: LaunchAtLoginController
    @Binding var usageDisplayMode: UsageDisplayMode
    @Binding var refreshInterval: RefreshIntervalOption
    let availableUpdateVersion: String?
    let isCheckingForUpdates: Bool
    var checkForUpdates: @MainActor () -> Void = {}
    var openSettings: @MainActor () -> Void = {}
    var providerOrder: [ProviderID] = ProviderID.allCases
    var now: Date? = nil
    var maxPanelHeight: CGFloat? = nil
    var cloudSync: CloudSyncController? = nil

    var body: some View {
        let _ = appLanguage
        // Keep the container on the footer only. One spanning the scroll view
        // lets the provider cards' glass escape the scroll clip and draw over
        // the header and footer.
        DashboardContentView(
            store: store,
            usageDisplayMode: $usageDisplayMode,
            providerOrder: providerOrder,
            now: now,
            maxPanelHeight: maxPanelHeight,
            cloudSync: cloudSync
        )
        .safeAreaBar(edge: .bottom, spacing: 0) {
            GlassEffectContainer(spacing: 10) {
                footer
            }
        }
        .frame(width: 392)
        .onAppear {
            store.setRefreshInterval(refreshInterval)
            store.start()
        }
        .onChange(of: refreshInterval) { _, interval in
            store.setRefreshInterval(interval)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: freshnessSymbol)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(freshnessTint)

                Group {
                    if let updated = displayedRefreshDate {
                        HStack(spacing: 3) {
                            Text(L10n.tr("Updated"))
                            Text(updated, style: .relative)
                        }
                    } else if cloudSync?.usesRemoteSource == true || store.lastAttemptAt != nil {
                        Text(L10n.tr("Not updated"))
                    } else {
                        Text(L10n.tr("Waiting to refresh"))
                    }
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)

            Spacer()

            if let version = availableUpdateVersion {
                Button(action: checkForUpdates) {
                    Label(L10n.tr("Update"), systemImage: "arrow.down.circle.fill")
                        .foregroundStyle(.white)
                }
                .buttonStyle(.glassProminent)
                .tint(UsagePalette.accent)
                .controlSize(.small)
                .disabled(isCheckingForUpdates)
                .help(L10n.format("Update AI Usage to %@", version))
            }

            HStack(spacing: 0) {
                Button {
                    if cloudSync?.usesRemoteSource == true {
                        cloudSync?.requestSync()
                    } else {
                        store.refreshNow()
                    }
                } label: {
                    RefreshButtonLabel(isRefreshing: isRefreshing)
                }
                .help(L10n.tr(isRefreshing ? "Refreshing usage" : "Refresh now"))
                .disabled(isRefreshing)

                Color(nsColor: .separatorColor)
                    .opacity(0.35)
                    .frame(width: 0.5, height: 14)

                Button(action: openSettings) {
                    SettingsButtonLabel()
                }
                .help(L10n.tr("Settings"))
                .accessibilityLabel(L10n.tr("Settings"))
                .accessibilityHint(L10n.tr("Shows settings in the menu bar panel"))
            }
            .buttonStyle(.plain)
            .glassEffect(.regular, in: .capsule)
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 7)
    }

    private var displayedRefreshDate: Date? {
        if let cloudSync, cloudSync.usesRemoteSource {
            return cloudSync.selectedDevice?.providers.compactMap(\.fetchedAt).max()
        }
        return store.lastSuccessfulRefreshAt
    }

    private var freshnessSymbol: String {
        displayedRefreshDate == nil ? "clock" : "checkmark.circle.fill"
    }

    private var freshnessTint: Color {
        displayedRefreshDate == nil ? .secondary : UsagePalette.success
    }

    private var isRefreshing: Bool {
        if cloudSync?.usesRemoteSource == true { return cloudSync?.isSyncing == true }
        return store.states.values.contains(where: \.isRefreshing)
    }
}

struct SettingsButtonLabel: View {
    @State private var isHovered = false

    var body: some View {
        Image(systemName: "gearshape")
            .font(.system(size: RefreshButtonLabel.symbolSize, weight: .medium))
            .foregroundStyle(isHovered ? .primary : .secondary)
            .frame(width: RefreshButtonLabel.size, height: RefreshButtonLabel.size)
            .background(
                Circle()
                    .fill(.primary.opacity(isHovered ? 0.08 : 0))
            )
            .contentShape(Circle())
            .onHover { isHovered = $0 }
    }
}

struct RefreshButtonLabel: View {
    static let size: CGFloat = 28
    static let symbolSize: CGFloat = 14

    let isRefreshing: Bool
    @State private var isHovered = false

    var body: some View {
        ZStack {
            if isRefreshing {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Image(systemName: "arrow.clockwise")
            }
        }
        .font(.system(size: Self.symbolSize, weight: .medium))
        .foregroundStyle(isHovered && !isRefreshing ? .primary : .secondary)
        .frame(width: Self.size, height: Self.size)
        .background(
            Circle()
                .fill(.primary.opacity(isHovered && !isRefreshing ? 0.08 : 0))
        )
        .contentShape(Circle())
        .onHover { isHovered = $0 }
        .accessibilityLabel(L10n.tr(isRefreshing ? "Refreshing usage" : "Refresh now"))
    }
}

struct DashboardContentView: View {
    @Environment(\.appLanguage) private var appLanguage
    @Bindable var store: UsageStore
    @Binding var usageDisplayMode: UsageDisplayMode
    var providerOrder: [ProviderID] = ProviderID.allCases
    var now: Date? = nil
    var maxPanelHeight: CGFloat? = nil
    var cloudSync: CloudSyncController? = nil

    @State private var measuredRowsHeight: CGFloat = 0

    var body: some View {
        let _ = appLanguage
        VStack(spacing: 8) {
            header
            providerRows
        }
        .padding([.horizontal, .top], 10)
        .padding(.bottom, 6)
    }

    private var maxRowsHeight: CGFloat? {
        guard let maxPanelHeight else { return nil }
        return max(360, maxPanelHeight - 110)
    }

    @ViewBuilder
    private var providerRows: some View {
        if let maxRowsHeight, measuredRowsHeight > maxRowsHeight {
            ScrollView {
                measuredProviderRows
            }
            .frame(height: maxRowsHeight)
            .scrollIndicators(.hidden)
        } else {
            measuredProviderRows
        }
    }

    private var measuredProviderRows: some View {
        providerRowsContent
            .onGeometryChange(for: CGFloat.self) { proxy in
                ceil(proxy.size.height)
            } action: { height in
                if abs(measuredRowsHeight - height) > 0.5 {
                    measuredRowsHeight = height
                }
            }
    }

    private var providerRowsContent: some View {
        VStack(spacing: 8) {
            if cloudSync?.usesRemoteSource == true && visibleProviders.isEmpty {
                ContentUnavailableView(
                    L10n.tr("No remote readings yet"),
                    systemImage: "desktopcomputer",
                    description: Text(cloudSync?.errorMessage ?? L10n.tr("Pair a collector Mac to see its usage here."))
                )
                .frame(maxWidth: .infinity)
            }
            ForEach(visibleProviders) { provider in
                if let state = displayedState(for: provider) {
                    ProviderSectionView(
                        state: state,
                        displayMode: usageDisplayMode,
                        now: now
                    )
                }
            }
        }
    }

    private var visibleProviders: [ProviderID] {
        if cloudSync?.usesRemoteSource == true {
            return providerOrder.filter { displayedState(for: $0) != nil }
        }
        return providerOrder.filter(store.isProviderVisibleInDashboard)
    }

    private func displayedState(for provider: ProviderID) -> ProviderState? {
        if let cloudSync, cloudSync.usesRemoteSource {
            return cloudSync.selectedDevice?.state(for: provider, now: now ?? Date())
        }
        return store.states[provider]
    }

    private var header: some View {
        HStack(alignment: .center) {
            Text(L10n.tr("AI Usage"))
                .font(.headline.weight(.semibold))

            Spacer()

            if let cloudSync, let role = cloudSync.connection?.role, role != .collector {
                Menu {
                    if role == .hybrid {
                        Button(L10n.tr("This Mac")) { cloudSync.source = nil }
                    } else {
                        Button(L10n.tr("Default collector")) { cloudSync.source = nil }
                    }
                    ForEach(cloudSync.remoteDevices) { device in
                        Button(device.name) { cloudSync.source = device.id }
                    }
                } label: {
                    Label(
                        cloudSync.usesRemoteSource
                            ? cloudSync.selectedDevice?.name ?? L10n.tr("Remote Mac")
                            : L10n.tr("This Mac"),
                        systemImage: cloudSync.usesRemoteSource ? "desktopcomputer" : "laptopcomputer"
                    )
                    .lineLimit(1)
                }
                .controlSize(.mini)
                .menuStyle(.borderlessButton)
                .frame(maxWidth: 150, alignment: .trailing)
                .accessibilityLabel(L10n.tr("Usage data source"))
            }

            Text(AppVersion.displayText)
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(.primary.opacity(0.06), in: Capsule())
                .help(AppVersion.detailedText)
        }
        .padding(.horizontal, 4)
        .frame(height: 26)
    }
}
