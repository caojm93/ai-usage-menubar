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
            maxPanelHeight: maxPanelHeight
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
                    if let updated = store.lastSuccessfulRefreshAt {
                        HStack(spacing: 3) {
                            Text(L10n.tr("Updated"))
                            Text(updated, style: .relative)
                        }
                    } else if store.lastAttemptAt != nil {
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
                    store.refreshNow()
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

    private var freshnessSymbol: String {
        store.lastSuccessfulRefreshAt == nil ? "clock" : "checkmark.circle.fill"
    }

    private var freshnessTint: Color {
        store.lastSuccessfulRefreshAt == nil ? .secondary : UsagePalette.success
    }

    private var isRefreshing: Bool {
        store.states.values.contains(where: \.isRefreshing)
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
            ForEach(visibleProviders) { provider in
                if let state = store.states[provider] {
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
        providerOrder.filter(store.isProviderVisibleInDashboard)
    }

    private var header: some View {
        HStack(alignment: .center) {
            Text(L10n.tr("AI Usage"))
                .font(.headline.weight(.semibold))

            Spacer()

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
