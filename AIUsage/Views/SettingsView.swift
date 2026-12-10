import AppKit
import SwiftUI

struct SettingsView: View {
    @Environment(\.appLanguage) private var appLanguage
    @Bindable var store: UsageStore
    @Bindable var preferences: AppPreferences
    @Bindable var launchAtLogin: LaunchAtLoginController
    @Bindable var updateController: UpdateController
    var showDashboard: @MainActor () -> Void = {}
    var maxPanelHeight: CGFloat? = nil
    var cloudSync: CloudSyncController? = nil

    @State private var syncExpanded = false
    @State private var syncPanelHeight: CGFloat = 34
    @State private var rowFrames = ProviderRowFrameStore()
    @State private var draggingProvider: ProviderID?
    @State private var measuredRowsHeight: CGFloat = 0

    var body: some View {
        let _ = appLanguage
        GlassEffectContainer(spacing: 10) {
            VStack(alignment: .leading, spacing: 11) {
                header
                providersSection
                generalSection
                if let cloudSync {
                    CloudSyncSettingsView(sync: cloudSync, isExpanded: $syncExpanded)
                        .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: {
                            syncPanelHeight = $0
                        }
                }
                footer
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(width: MenuBarPanelRoute.settings.width, alignment: .top)
        .onAppear {
            store.setTrackedProviders(preferences.trackedProviderIDs)
            store.setRefreshInterval(preferences.refreshInterval)
        }
        .task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            launchAtLogin.synchronize()
        }
        .onChange(of: preferences.refreshInterval) { _, interval in
            store.setRefreshInterval(interval)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button(action: showDashboard) {
                BackButtonLabel()
            }
            .buttonStyle(.plain)
            .glassEffect(.regular, in: .circle)
            .help(L10n.tr("Back to usage"))
            .accessibilityLabel(L10n.tr("Back to usage"))
            .accessibilityHint(L10n.tr("Shows the usage dashboard"))

            Text(L10n.tr("Settings"))
                .font(.title3.weight(.semibold))

            Spacer()

            PillMenuContainer(
                title: preferences.language.menuTitle,
                leadingSystemImage: "globe",
                helpText: L10n.tr("Language")
            ) {
                ForEach(AppLanguage.allCases) { language in
                    Button {
                        preferences.language = language
                    } label: {
                        if preferences.language == language {
                            Label(language.menuTitle, systemImage: "checkmark")
                        } else {
                            Text(language.menuTitle)
                        }
                    }
                }
            }
        }
    }

    private var providersSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader(
                title: L10n.tr("Providers"),
                systemImage: "switch.2",
                detail: L10n.tr(
                    "Choose what to track and what appears in the menu bar."
                )
            )

            providerRows
                .padding(.horizontal, 12)
                .padding(.vertical, 3)
                .glassEffect(.regular, in: .rect(cornerRadius: 14))
        }
    }

    private var providerRows: some View {
        providerRowsContent(preferences.providerOrder.map(\.descriptor))
    }

    private var maxProviderRowsHeight: CGFloat? {
        guard let maxPanelHeight else { return nil }
        let syncHeight = cloudSync == nil ? 0 : syncPanelHeight
        return max(140, maxPanelHeight - 280 - syncHeight)
    }

    private func providerRowsContent(
        _ descriptors: [ProviderDescriptor]
    ) -> some View {
        VStack(spacing: 0) {
            ProviderSettingsHeader()

            Divider()

            if let maxProviderRowsHeight, measuredRowsHeight > maxProviderRowsHeight {
                ScrollView {
                    measuredProviderRowsList(descriptors)
                }
                .frame(height: maxProviderRowsHeight)
                .scrollIndicators(.visible)
            } else {
                measuredProviderRowsList(descriptors)
            }
        }
    }

    private func measuredProviderRowsList(
        _ descriptors: [ProviderDescriptor]
    ) -> some View {
        providerRowsList(descriptors)
            .onGeometryChange(for: CGFloat.self) { proxy in
                ceil(proxy.size.height)
            } action: { height in
                if abs(measuredRowsHeight - height) > 0.5 {
                    measuredRowsHeight = height
                }
            }
    }

    private func providerRowsList(
        _ descriptors: [ProviderDescriptor]
    ) -> some View {
        VStack(spacing: 0) {
            ForEach(descriptors) { descriptor in
                let availableItems = store.availableMenuBarItems(
                    for: descriptor.id
                )
                ProviderSettingsRow(
                    descriptor: descriptor,
                    state: store.states[descriptor.id],
                    isTracking: preferences.isTracking(descriptor.id),
                    isVisible:
                        store.states[descriptor.id]?.isToolInstalled != false &&
                        preferences.isProviderShownInMenuBar(descriptor.id),
                    selectedMetrics: Set(
                        preferences.selectedMenuBarMetrics(
                            for: descriptor.id
                        )
                    ),
                    availableItems: availableItems,
                    setTracking: { enabled in
                        preferences.setTracking(
                            enabled,
                            for: descriptor.id
                        )
                        store.setTrackedProviders(
                            preferences.trackedProviderIDs
                        )
                    },
                    setVisible: { enabled in
                        preferences.setMenuBarVisibility(
                            enabled,
                            for: descriptor.id,
                            availableItems: availableItems
                        )
                    },
                    setMetric: { item, enabled in
                        preferences.setMenuBarMetric(
                            enabled,
                            item: item,
                            availableItems: availableItems
                        )
                    },
                    refreshProvider: {
                        store.refreshNow()
                    },
                    isDragging: draggingProvider == descriptor.id,
                    reportFrame: { rowFrames.frames[descriptor.id] = $0 },
                    dragChanged: { handleDrag(of: descriptor.id, at: $0) },
                    dragEnded: { draggingProvider = nil },
                    move: { offset in
                        withAnimation(.snappy(duration: 0.2)) {
                            preferences.moveProvider(descriptor.id, by: offset)
                        }
                    },
                    rowsSpace: Self.rowsSpace
                )

                if descriptor.id != descriptors.last?.id {
                    Divider()
                }
            }
        }
        .coordinateSpace(.named(Self.rowsSpace))
    }

    private static let rowsSpace = "providerRows"

    /// Live reorder: the dragged provider takes the place of the row the
    /// pointer has moved past.
    private func handleDrag(of provider: ProviderID, at point: CGPoint) {
        draggingProvider = provider
        guard let target = ProviderRowDrag.target(
            of: provider,
            at: point.y,
            order: preferences.providerOrder,
            frames: rowFrames.frames
        ) else { return }
        withAnimation(.snappy(duration: 0.2)) {
            preferences.moveProvider(provider, to: target)
        }
    }

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader(
                title: L10n.tr("General"),
                systemImage: "slider.horizontal.3"
            )

            VStack(spacing: 0) {
                generalRow(
                    title: L10n.tr("Numbers"),
                    systemImage: "percent"
                ) {
                    UsageModeSegmentedControl(
                        selection: $preferences.usageDisplayMode
                    )
                }

                Divider()

                generalRow(
                    title: L10n.tr("Refresh"),
                    systemImage: "arrow.clockwise"
                ) {
                    PillMenuContainer(
                        title: preferences.refreshInterval.title,
                        helpText: L10n.tr("Refresh")
                    ) {
                        ForEach(RefreshIntervalOption.allCases) { option in
                            Button {
                                preferences.refreshInterval = option
                            } label: {
                                if preferences.refreshInterval == option {
                                    Label(option.title, systemImage: "checkmark")
                                } else {
                                    Text(option.title)
                                }
                            }
                        }
                    }
                }

                Divider()

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            Image(systemName: "power.circle")
                                .font(.system(size: 13, weight: .medium))
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(.secondary)
                                .frame(width: 16)

                            Text(L10n.tr("Launch at Login"))
                                .font(.subheadline)
                        }

                        if launchAtLogin.requiresApproval {
                            Text(L10n.tr("Approval needed in System Settings"))
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .padding(.leading, 23)
                        } else if let error = launchAtLogin.errorMessage {
                            Text(error)
                                .font(.caption2)
                                .foregroundStyle(.red)
                                .padding(.leading, 23)
                        }
                    }

                    Spacer()

                    Toggle(
                        L10n.tr("Launch at Login"),
                        isOn: Binding(
                            get: { launchAtLogin.isEnabled },
                            set: { launchAtLogin.setEnabled($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
                .padding(.vertical, 6)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 3)
            .glassEffect(.regular, in: .rect(cornerRadius: 14))
        }
    }

    private func generalRow<Accessory: View>(
        title: String,
        systemImage: String,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                    .frame(width: 16)

                Text(title)
                    .font(.subheadline)
            }

            Spacer()

            accessory()
        }
        .padding(.vertical, 5)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if updateController.isSupported {
                Button {
                    updateController.checkForUpdates()
                } label: {
                    CapsuleActionLabel(
                        title: L10n.tr("Check for Updates…"),
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                }
                .buttonStyle(.plain)
                .glassEffect(.regular, in: .capsule)
                .disabled(updateController.isChecking)

                if updateController.isChecking {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            Text("AI Usage \(AppVersion.displayText)")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.primary.opacity(0.05), in: Capsule())
                .help(AppVersion.detailedText)

            Spacer()

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                CapsuleActionLabel(
                    title: L10n.tr("Quit AI Usage"),
                    systemImage: "power"
                )
            }
            .buttonStyle(.plain)
            .glassEffect(.regular, in: .capsule)
        }
        .padding(.top, 1)
    }

    private func sectionHeader(
        title: String,
        systemImage: String,
        detail: String? = nil
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
}

private struct BackButtonLabel: View {
    @State private var isHovered = false

    var body: some View {
        Image(systemName: "chevron.left")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(isHovered ? .primary : .secondary)
            .frame(width: 28, height: 28)
            .background(
                Circle()
                    .fill(.primary.opacity(isHovered ? 0.08 : 0))
            )
            .contentShape(Circle())
            .onHover { isHovered = $0 }
    }
}

private struct CapsuleActionLabel: View {
    let title: String
    let systemImage: String
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isHovered ? .primary : .secondary)
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(.primary.opacity(isHovered ? 0.08 : 0))
        )
        .contentShape(Capsule())
        .onHover { isHovered = $0 }
    }
}

private struct PillMenuContainer<MenuContent: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    var leadingSystemImage: String? = nil
    let helpText: String
    @ViewBuilder let content: () -> MenuContent

    @State private var isHovered = false

    var body: some View {
        Menu {
            content()
        } label: {
            HStack(spacing: 5) {
                if let leadingSystemImage {
                    Image(systemName: leadingSystemImage)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(
                    .primary.opacity(
                        isHovered
                            ? (colorScheme == .dark ? 0.16 : 0.10)
                            : (colorScheme == .dark ? 0.10 : 0.06)
                    )
                )
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    .primary.opacity(isHovered ? 0.18 : 0.11),
                    lineWidth: 0.5
                )
        )
        .contentShape(Capsule())
        .onHover { isHovered = $0 }
        .help(helpText)
        .accessibilityLabel(helpText)
    }
}

private struct UsageModeSegmentedControl: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var selection: UsageDisplayMode
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(UsageDisplayMode.allCases) { mode in
                let isSelected = selection == mode
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        selection = mode
                    }
                } label: {
                    Text(mode.title)
                        .font(
                            .system(
                                size: 12,
                                weight: isSelected ? .semibold : .medium
                            )
                        )
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .frame(minWidth: 50)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(thumbFill)
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(
                                                thumbBorder,
                                                lineWidth: 0.5
                                            )
                                    )
                                    .shadow(
                                        color: .black.opacity(
                                            colorScheme == .dark ? 0.28 : 0.08
                                        ),
                                        radius: 2,
                                        y: 1
                                    )
                                    .matchedGeometryEffect(
                                        id: "usageModeThumb",
                                        in: namespace
                                    )
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2.5)
        .background(
            Capsule()
                .fill(.primary.opacity(colorScheme == .dark ? 0.12 : 0.06))
        )
        .overlay(
            Capsule()
                .strokeBorder(.primary.opacity(0.09), lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("Usage numbers"))
    }

    private var thumbFill: Color {
        colorScheme == .dark
            ? .white.opacity(0.20)
            : .white.opacity(0.96)
    }

    private var thumbBorder: Color {
        colorScheme == .dark
            ? .white.opacity(0.16)
            : .black.opacity(0.06)
    }
}

private struct MetricChipButton: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let isSelected: Bool
    let isEnabled: Bool
    let helpText: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8.5, weight: .bold))
                }
                Text(title)
                    .font(
                        .system(
                            size: 11,
                            weight: isSelected ? .medium : .regular
                        )
                    )
            }
            .foregroundStyle(foregroundStyle)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(
                Capsule()
                    .fill(backgroundFill)
            )
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: 0.75)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { isHovered = $0 }
        .help(helpText)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var foregroundStyle: Color {
        if isSelected {
            return UsagePalette.accent
        }
        return isHovered && isEnabled ? .primary : .secondary
    }

    private var backgroundFill: Color {
        if isSelected {
            return UsagePalette.accent.opacity(
                isHovered && isEnabled
                    ? (colorScheme == .dark ? 0.28 : 0.20)
                    : (colorScheme == .dark ? 0.22 : 0.14)
            )
        }
        return .primary.opacity(
            isHovered && isEnabled
                ? (colorScheme == .dark ? 0.14 : 0.09)
                : (colorScheme == .dark ? 0.08 : 0.05)
        )
    }

    private var borderColor: Color {
        if isSelected {
            return UsagePalette.accent.opacity(0.42)
        }
        return .primary.opacity(colorScheme == .dark ? 0.18 : 0.13)
    }
}

private struct ProviderSettingsHeader: View {
    @Environment(\.appLanguage) private var appLanguage

    var body: some View {
        let _ = appLanguage
        HStack(spacing: 10) {
            Text(L10n.tr("Provider"))
                .frame(width: 130, alignment: .leading)
            Text(L10n.tr("Track"))
                .frame(width: 44)
            Label(L10n.tr("Menu Bar"), systemImage: "menubar.rectangle")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 5)
    }
}

private struct ProviderSettingsRow: View {
    @Environment(\.appLanguage) private var appLanguage
    let descriptor: ProviderDescriptor
    let state: ProviderState?
    let isTracking: Bool
    let isVisible: Bool
    let selectedMetrics: Set<MenuBarMetricID>
    let availableItems: [MenuBarItemID]
    let setTracking: (Bool) -> Void
    let setVisible: (Bool) -> Void
    let setMetric: (MenuBarItemID, Bool) -> Void
    let refreshProvider: () -> Void
    let isDragging: Bool
    let reportFrame: (CGRect) -> Void
    let dragChanged: (CGPoint) -> Void
    let dragEnded: () -> Void
    let move: (Int) -> Void
    let rowsSpace: String

    @State private var isHandleHovered = false

    var body: some View {
        let _ = appLanguage
        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 8) {
                ProviderIcon(provider: descriptor.id, size: 20)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(descriptor.displayName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)

                    if isTracking {
                        ProviderStatusView(state: state)
                    } else {
                        Label(L10n.tr("Off"), systemImage: "pause.circle")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 130, alignment: .leading)

            Toggle(
                L10n.format("Track %@", descriptor.displayName),
                isOn: Binding(
                    get: { isTracking },
                    set: { enabled in setTracking(enabled) }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .frame(width: 44)
            .accessibilityLabel(L10n.format("Track %@", descriptor.displayName))

            HStack(spacing: 8) {
                Toggle(
                    L10n.format("Show %@ in Menu Bar", descriptor.displayName),
                    isOn: Binding(
                        get: { isVisible },
                        set: { enabled in setVisible(enabled) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .frame(width: 44)
                .disabled(!isTracking || (!isVisible && !canEnableMenuBar))
                .help(
                    isVisible
                        ? L10n.format(
                            "Hide %@ from the menu bar",
                            descriptor.displayName
                        )
                        : L10n.format(
                            "Show %@ in the menu bar",
                            descriptor.displayName
                        )
                )

                Divider()
                    .frame(height: 18)

                menuBarMetrics
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            dragHandle
        }
        .padding(.vertical, 5)
        .background(
            isDragging ? Color.accentColor.opacity(0.12) : .clear,
            in: .rect(cornerRadius: 8)
        )
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(rowsSpace))
        } action: {
            reportFrame($0)
        }
        .accessibilityElement(children: .contain)
    }

    private var dragHandle: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isHandleHovered || isDragging ? .primary : .tertiary)
            .frame(width: 22, height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.primary.opacity(isHandleHovered ? 0.06 : 0))
            )
            .contentShape(Rectangle())
            .onHover { isHandleHovered = $0 }
            .gesture(
                DragGesture(
                    minimumDistance: 2,
                    coordinateSpace: .named(rowsSpace)
                )
                .onChanged { dragChanged($0.location) }
                .onEnded { _ in dragEnded() }
            )
            .pointerStyle(isDragging ? .grabActive : .grabIdle)
            .help(L10n.format("Drag to reorder %@", descriptor.displayName))
            .accessibilityLabel(
                L10n.format("Reorder %@", descriptor.displayName)
            )
            .accessibilityAction(named: L10n.tr("Move Up")) { move(-1) }
            .accessibilityAction(named: L10n.tr("Move Down")) { move(1) }
    }

    @ViewBuilder
    private var menuBarMetrics: some View {
        if availableItems.isEmpty {
            if descriptor.id == .gemini,
               isTracking,
               state?.isRefreshing != true {
                GeminiSessionControls(
                    isCompactMenu: false,
                    onSessionUpdated: refreshProvider
                )
            } else {
                Text(emptyMetricsMessage)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        } else {
            WrappingHStack(spacing: 6, lineSpacing: 5) {
                ForEach(availableItems) { item in
                    let isSelected = selectedMetrics.contains(item.metric)
                    MetricChipButton(
                        title: item.metric.title,
                        isSelected: isSelected,
                        isEnabled: isTracking && isVisible,
                        helpText: enabledMetricHelp(
                            item.metric,
                            isSelected: isSelected
                        )
                    ) {
                        setMetric(item, !isSelected)
                    }
                }

                if descriptor.id == .gemini {
                    GeminiSessionControls(
                        isCompactMenu: true,
                        onSessionUpdated: refreshProvider
                    )
                }
            }
        }
    }

    private var canEnableMenuBar: Bool {
        state?.isToolInstalled != false &&
            (!selectedMetrics.isEmpty || !availableItems.isEmpty)
    }

    private var emptyMetricsMessage: String {
        if state?.isToolInstalled == false {
            return L10n.tr("Not installed")
        }
        if state?.isRefreshing == true {
            return L10n.tr("Loading available metrics…")
        }
        if state?.failure?.kind == .authentication {
            return L10n.tr("Log in to choose metrics")
        }
        return L10n.tr("No usage metrics returned")
    }

    private func enabledMetricHelp(
        _ metric: MenuBarMetricID,
        isSelected: Bool
    ) -> String {
        L10n.metricToggleHelp(
            metric: metric.title,
            provider: descriptor.displayName,
            isSelected: isSelected
        )
    }
}

private struct GeminiSessionControls: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appLanguage) private var appLanguage
    let isCompactMenu: Bool
    let onSessionUpdated: () -> Void

    @State private var isImporting = false
    @State private var feedbackText: String?
    @State private var feedbackIsError = false

    private static let usagePageURL = URL(
        string: "https://gemini.google.com/usage"
    )!

    var body: some View {
        let _ = appLanguage
        if isCompactMenu {
            compactMenu
        } else {
            inlineSetupRow
        }
    }

    private var inlineSetupRow: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                GeminiActionChip(
                    title: L10n.tr("Import Login"),
                    systemImage: "arrow.down.circle",
                    isLoading: isImporting,
                    helpText: L10n.tr("Import Gemini login from Gemini.app or browser")
                ) {
                    runInteractiveImport()
                }
                .disabled(isImporting)

                GeminiActionChip(
                    title: L10n.tr("Paste Cookie"),
                    systemImage: "doc.on.clipboard",
                    isLoading: false,
                    helpText: L10n.tr("Save Cookie header copied from gemini.google.com/usage")
                ) {
                    pasteCookieFromClipboard()
                }
                .disabled(isImporting)

                Button {
                    NSWorkspace.shared.open(Self.usagePageURL)
                } label: {
                    Image(systemName: "safari")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 21, height: 20)
                        .background(
                            Capsule()
                                .fill(.primary.opacity(colorScheme == .dark ? 0.09 : 0.05))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(.primary.opacity(0.13), lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
                .help(L10n.tr("Open gemini.google.com/usage"))
            }

            if let feedbackText {
                Text(feedbackText)
                    .font(.caption2)
                    .foregroundStyle(feedbackIsError ? .orange : .green)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var compactMenu: some View {
        Menu {
            Button {
                runInteractiveImport()
            } label: {
                Label(
                    L10n.tr("Re-import local login"),
                    systemImage: "arrow.down.circle"
                )
            }

            Button {
                pasteCookieFromClipboard()
            } label: {
                Label(
                    L10n.tr("Paste Cookie from clipboard"),
                    systemImage: "doc.on.clipboard"
                )
            }

            Button {
                NSWorkspace.shared.open(Self.usagePageURL)
            } label: {
                Label(
                    L10n.tr("Open gemini.google.com/usage"),
                    systemImage: "safari"
                )
            }

            if GeminiAuthStore().loadSavedSession() != nil {
                Divider()
                Button(role: .destructive) {
                    GeminiAuthStore().clearSavedSession()
                    onSessionUpdated()
                } label: {
                    Label(
                        L10n.tr("Clear saved login"),
                        systemImage: "trash"
                    )
                }
            }
        } label: {
            Image(systemName: "key")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(.primary.opacity(colorScheme == .dark ? 0.09 : 0.05))
        )
        .overlay(
            Capsule()
                .strokeBorder(.primary.opacity(0.13), lineWidth: 0.5)
        )
        .help(L10n.tr("Gemini login options"))
        .accessibilityLabel(L10n.tr("Gemini login options"))
    }

    private func runInteractiveImport() {
        guard !isImporting else { return }
        isImporting = true
        feedbackText = nil

        Task { @MainActor in
            defer { isImporting = false }
            do {
                let source = try await GeminiProvider.importInteractiveLogin()
                feedbackIsError = false
                feedbackText = L10n.format("Imported from %@", source)
                onSessionUpdated()
            } catch let failure as ProviderFailure {
                feedbackIsError = true
                feedbackText = failure.localizedMessage
            } catch {
                feedbackIsError = true
                feedbackText = L10n.tr("No signed-in Gemini session found in Gemini.app or browsers.")
            }
        }
    }

    private func pasteCookieFromClipboard() {
        let raw = NSPasteboard.general.string(forType: .string) ?? ""
        do {
            try GeminiAuthStore().saveManualCookie(raw)
            feedbackIsError = false
            feedbackText = L10n.tr("Cookie saved")
            onSessionUpdated()
        } catch {
            feedbackIsError = true
            feedbackText = L10n.tr("No valid Google Cookie in clipboard")
        }
    }
}

private struct GeminiActionChip: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let systemImage: String
    let isLoading: Bool
    let helpText: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 10, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(isHovered ? .primary : .secondary)
            .padding(.horizontal, 6.5)
            .frame(height: 20)
            .background(
                Capsule()
                    .fill(
                        .primary.opacity(
                            isHovered
                                ? (colorScheme == .dark ? 0.16 : 0.10)
                                : (colorScheme == .dark ? 0.09 : 0.05)
                        )
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(.primary.opacity(isHovered ? 0.22 : 0.14), lineWidth: 0.75)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(helpText)
    }
}

@MainActor
private final class ProviderRowFrameStore {
    var frames: [ProviderID: CGRect] = [:]
}

/// Where a dragged provider row belongs.
enum ProviderRowDrag {
    /// The provider whose place the dragged row takes, or `nil` to stay.
    ///
    /// A row is passed only once the pointer crosses its middle. Rows differ
    /// in height, so swapping as soon as the pointer entered one would leave
    /// the pointer over the row it had just swapped with, and the two would
    /// trade places on every move. Direction comes from the order rather than
    /// the frames, which still describe the old layout until it is redrawn.
    static func target(
        of provider: ProviderID,
        at y: CGFloat,
        order: [ProviderID],
        frames: [ProviderID: CGRect]
    ) -> ProviderID? {
        guard let index = order.firstIndex(of: provider) else { return nil }
        let passedBelow = order[(index + 1)...].last { below in
            frames[below].map { y > $0.midY } ?? false
        }
        let passedAbove = order[..<index].first { above in
            frames[above].map { y < $0.midY } ?? false
        }
        return passedBelow ?? passedAbove
    }
}

/// Lays out its views in a row and continues on the next line when the
/// row is full, so a provider with many metrics never truncates one.
struct WrappingHStack: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4

    private struct Line {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let lines = lines(for: subviews, maxWidth: proposal.width ?? .infinity)
        let height = lines.map(\.height).reduce(0, +) +
            lineSpacing * CGFloat(max(lines.count - 1, 0))
        return CGSize(width: lines.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var y = bounds.minY
        for line in lines(for: subviews, maxWidth: bounds.width) {
            var x = bounds.minX
            for index in line.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (line.height - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private func lines(for subviews: Subviews, maxWidth: CGFloat) -> [Line] {
        var lines: [Line] = []
        var current = Line()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !current.indices.isEmpty,
               current.width + spacing + size.width > maxWidth {
                lines.append(current)
                current = Line()
            }
            current.width += (current.indices.isEmpty ? 0 : spacing) + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty {
            lines.append(current)
        }
        return lines
    }
}

private struct ProviderStatusView: View {
    @Environment(\.appLanguage) private var appLanguage
    let state: ProviderState?

    var body: some View {
        let _ = appLanguage
        let presentation = ProviderStatusPresentation(state: state)

        Label(presentation.text, systemImage: presentation.systemImage)
            .font(.caption2)
            .foregroundStyle(presentation.color)
            .labelStyle(.titleAndIcon)
            .accessibilityLabel(presentation.text)
    }
}

private struct ProviderStatusPresentation {
    let text: String
    let systemImage: String
    let color: Color

    init(state: ProviderState?) {
        guard let state else {
            text = L10n.tr("Checking…")
            systemImage = "clock"
            color = .secondary
            return
        }

        if state.isToolInstalled == false {
            text = L10n.tr("Not installed")
            systemImage = "minus.circle"
            color = .secondary
            return
        }

        if let failure = state.failure {
            switch failure.kind {
            case .authentication:
                text = L10n.tr("Not logged in")
                systemImage = "person.crop.circle.badge.exclamationmark"
                color = .orange
            case .rateLimited:
                text = L10n.tr("Rate limited")
                systemImage = "hourglass"
                color = .orange
            case .transient, .invalidResponse, .storage:
                text = state.snapshot == nil
                    ? L10n.tr("Temporarily unavailable")
                    : L10n.tr("Showing last update")
                systemImage = "exclamationmark.triangle"
                color = .orange
            }
            return
        }

        if state.snapshot != nil {
            text = L10n.tr("Connected")
            systemImage = "checkmark.circle.fill"
            color = .green
        } else {
            text = state.isRefreshing
                ? L10n.tr("Checking…")
                : L10n.tr("Waiting for usage")
            systemImage = "clock"
            color = .secondary
        }
    }
}
