import AppKit
import Observation
import QuartzCore
import SwiftUI

@MainActor
protocol ApplicationActivating: AnyObject {
    func activate()
}

extension NSApplication: ApplicationActivating {}

struct PanelToggleGate {
    private(set) var suppressesNextToggle = false

    mutating func panelDidClose() {
        suppressesNextToggle = true
    }

    mutating func consumeSuppression() -> Bool {
        guard suppressesNextToggle else { return false }
        suppressesNextToggle = false
        return true
    }

    mutating func clearSuppression() {
        suppressesNextToggle = false
    }
}

@MainActor
enum MenuBarStatusImageRenderer {
    private static let iconSize: CGFloat = 15
    private static let iconTextSpacing: CGFloat = 3
    private static let labelValueSpacing: CGFloat = 1
    private static let separatorSpacing: CGFloat = 3
    private static let staleSpacing: CGFloat = 1
    private static let suffixSpacing: CGFloat = 1
    private static let microLabelRaise: CGFloat = 2
    private static let providerSpacing: CGFloat = 9

    private struct TextRun {
        let text: String
        let size: NSSize

        var width: CGFloat { ceil(size.width) }
    }

    private struct MetricRun {
        let label: TextRun?
        let value: TextRun
        let staleIndicator: TextRun?
        let riskIndicator: NSImage?
        let width: CGFloat
    }

    static func image(
        for groups: [MenuBarProviderReadings],
        font: NSFont
    ) -> NSImage {
        let microFont = NSFont.systemFont(
            ofSize: max(8, floor(font.pointSize * 0.62)),
            weight: .semibold
        )
        let separator = textRun("·", font: microFont)
        let entries = groups.map { group in
            let presentation = MenuBarProviderPresentation(group: group)
            let metrics = presentation.metrics.map { metric in
                let label = metric.label.map {
                    textRun($0, font: microFont)
                }
                let value = textRun(metric.valueText, font: font)
                let staleIndicator = metric.showsStaleIndicator
                    ? textRun("⚠︎", font: microFont)
                    : nil
                // Stale data makes the pace doubtful, so stale wins.
                let riskIndicator = metric.showsRiskIndicator && staleIndicator == nil
                    ? riskImage(font: microFont)
                    : nil
                return MetricRun(
                    label: label,
                    value: value,
                    staleIndicator: staleIndicator,
                    riskIndicator: riskIndicator,
                    width:
                        (label?.width ?? 0) +
                        (label == nil ? 0 : labelValueSpacing) +
                        value.width +
                        (staleIndicator == nil ? 0 : staleSpacing) +
                        (staleIndicator?.width ?? 0) +
                        (riskIndicator == nil ? 0 : staleSpacing) +
                        ceil(riskIndicator?.size.width ?? 0)
                )
            }
            let separatorsWidth =
                (separator.width + separatorSpacing * 2) *
                CGFloat(max(metrics.count - 1, 0))
            let suffix = presentation.sharedSuffix.map {
                textRun($0, font: microFont)
            }
            let valuesWidth =
                metrics.map(\.width).reduce(0, +) +
                separatorsWidth +
                (suffix == nil ? 0 : suffixSpacing) +
                (suffix?.width ?? 0)
            let width = iconSize + (
                metrics.isEmpty ? 0 : iconTextSpacing + ceil(valuesWidth)
            )
            return (
                provider: group.provider,
                metrics: metrics,
                suffix: suffix,
                width: width
            )
        }
        let valueAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black
        ]
        let microAttributes: [NSAttributedString.Key: Any] = [
            .font: microFont,
            .foregroundColor: NSColor.black
        ]
        let width = entries.map(\.width).reduce(0, +) +
            providerSpacing * CGFloat(max(entries.count - 1, 0))
        let height = max(
            iconSize,
            ceil(font.ascender - font.descender + font.leading),
            ceil(
                microFont.ascender -
                    microFont.descender +
                    microFont.leading +
                    microLabelRaise
            )
        )

        let image = NSImage(
            size: NSSize(width: ceil(width), height: ceil(height)),
            flipped: false
        ) { destination in
            var x = destination.minX

            for (index, entry) in entries.enumerated() {
                let icon = icon(for: entry.provider)
                icon.draw(
                    in: NSRect(
                        x: x,
                        y: destination.midY - iconSize / 2,
                        width: iconSize,
                        height: iconSize
                    ),
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 1
                )
                x += iconSize

                if !entry.metrics.isEmpty {
                    x += iconTextSpacing
                }
                for (metricIndex, metric) in entry.metrics.enumerated() {
                    if metricIndex > 0 {
                        x += separatorSpacing
                        (separator.text as NSString).draw(
                            at: NSPoint(
                                x: x,
                                y: destination.midY -
                                    separator.size.height / 2
                            ),
                            withAttributes: microAttributes
                        )
                        x += separator.width + separatorSpacing
                    }

                    if let label = metric.label {
                        (label.text as NSString).draw(
                            at: NSPoint(
                                x: x,
                                y: destination.midY -
                                    label.size.height / 2 +
                                    microLabelRaise
                            ),
                            withAttributes: microAttributes
                        )
                        x += label.width + labelValueSpacing
                    }

                    (metric.value.text as NSString).draw(
                        at: NSPoint(
                            x: x,
                            y: destination.midY -
                                metric.value.size.height / 2
                        ),
                        withAttributes: valueAttributes
                    )
                    x += metric.value.width

                    if metricIndex == entry.metrics.count - 1,
                       let suffix = entry.suffix {
                        x += suffixSpacing
                        (suffix.text as NSString).draw(
                            at: NSPoint(
                                x: x,
                                y: destination.midY -
                                    suffix.size.height / 2
                            ),
                            withAttributes: microAttributes
                        )
                        x += suffix.width
                    }

                    if let staleIndicator = metric.staleIndicator {
                        x += staleSpacing
                        (staleIndicator.text as NSString).draw(
                            at: NSPoint(
                                x: x,
                                y: destination.midY -
                                    staleIndicator.size.height / 2
                            ),
                            withAttributes: microAttributes
                        )
                        x += staleIndicator.width
                    }

                    if let riskIndicator = metric.riskIndicator {
                        x += staleSpacing
                        riskIndicator.draw(
                            in: NSRect(
                                x: x,
                                y: destination.midY -
                                    riskIndicator.size.height / 2,
                                width: riskIndicator.size.width,
                                height: riskIndicator.size.height
                            ),
                            from: .zero,
                            operation: .sourceOver,
                            fraction: 1
                        )
                        x += ceil(riskIndicator.size.width)
                    }
                }

                if index < entries.count - 1 {
                    x += providerSpacing
                }
            }

            return true
        }
        image.isTemplate = true
        return image
    }

    private static func textRun(_ text: String, font: NSFont) -> TextRun {
        TextRun(
            text: text,
            size: (text as NSString).size(withAttributes: [
                .font: font
            ])
        )
    }

    /// The same hourglass the panel shows on a session that runs out before
    /// its reset.
    private static func riskImage(font: NSFont) -> NSImage? {
        NSImage(
            systemSymbolName: "hourglass",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: font.pointSize, weight: .semibold)
        )
    }

    private static func icon(for provider: ProviderID) -> NSImage {
        ProviderIcon.templateImage(for: provider, size: iconSize)
    }
}

enum MenuBarPanelRoute: Equatable, Sendable {
    case dashboard
    case settings

    var width: CGFloat {
        switch self {
        case .dashboard:
            392
        case .settings:
            560
        }
    }
}

@MainActor
@Observable
private final class MenuBarPanelState {
    var route: MenuBarPanelRoute = .dashboard
    var isPresented = false
}

@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private let store: UsageStore
    private let preferences: AppPreferences
    private let launchAtLogin: LaunchAtLoginController
    private let updateController: UpdateController
    private let statusBar: NSStatusBar
    private let application: any ApplicationActivating

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var hostingController: NSHostingController<MenuBarPanelRootView>?
    private let panelState = MenuBarPanelState()
    private var isStarted = false
    private var toggleGate = PanelToggleGate()

    init(
        store: UsageStore,
        preferences: AppPreferences,
        launchAtLogin: LaunchAtLoginController,
        updateController: UpdateController,
        statusBar: NSStatusBar = .system,
        application: any ApplicationActivating = NSApplication.shared
    ) {
        self.store = store
        self.preferences = preferences
        self.launchAtLogin = launchAtLogin
        self.updateController = updateController
        self.statusBar = statusBar
        self.application = application
        super.init()
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true

        let item = statusBar.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.imagePosition = .imageLeading
            button.imageScaling = .scaleProportionallyDown
            button.font = .monospacedDigitSystemFont(
                ofSize: NSFont.systemFontSize,
                weight: .regular
            )
        }

        trackMenuBarState()
        store.start()
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        store.stop()
        popover?.performClose(nil)
        releasePanel()

        if let statusItem {
            statusBar.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    @objc
    private func togglePanel(_ sender: Any?) {
        guard !toggleGate.consumeSuppression() else { return }

        if popover?.isShown == true {
            popover?.performClose(sender)
        } else {
            showPanel(route: .dashboard)
        }
    }

    func showSettings() {
        guard isStarted else { return }
        preferences.markInitialSetupCompleted()
        showPanel(route: .settings)
    }

    private func showDashboard() {
        showPanel(route: .dashboard)
    }

    private func ensurePopover(
        initialRoute: MenuBarPanelRoute
    ) -> (NSPopover, NSHostingController<MenuBarPanelRootView>) {
        if let popover, let hostingController {
            return (popover, hostingController)
        }

        panelState.route = initialRoute
        let rootView = MenuBarPanelRootView(
            panelState: panelState,
            store: store,
            preferences: preferences,
            launchAtLogin: launchAtLogin,
            updateController: updateController,
            openSettings: { [weak self] in
                self?.showSettings()
            },
            showDashboard: { [weak self] in
                self?.showDashboard()
            }
        )
        let hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = [.preferredContentSize]

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = hostingController

        self.hostingController = hostingController
        self.popover = popover
        return (popover, hostingController)
    }

    private func showPanel(route: MenuBarPanelRoute) {
        guard let button = statusItem?.button else { return }

        let (popover, hostingController) = ensurePopover(initialRoute: route)
        if popover.isShown {
            guard panelState.route != route else { return }
            transition(to: route)
            return
        }

        if panelState.route != route {
            panelState.route = route
        }
        panelState.isPresented = true

        let targetSize: NSSize
        let preferred = hostingController.preferredContentSize
        if abs(preferred.width - route.width) < 1, preferred.height > 0 {
            targetSize = preferred
        } else {
            let measured = hostingController.sizeThatFits(
                in: NSSize(
                    width: route.width,
                    height: .greatestFiniteMagnitude
                )
            )
            targetSize = NSSize(
                width: route.width,
                height: ceil(measured.height)
            )
            hostingController.preferredContentSize = targetSize
        }
        popover.contentSize = targetSize

        // Status-item clicks do not activate an LSUIElement app automatically.
        // Activate first so Liquid Glass resolves its active appearance.
        application.activate()
        popover.show(
            relativeTo: button.bounds,
            of: button,
            preferredEdge: .minY
        )
        popover.contentViewController?.view.window?.makeKey()
    }

    private func transition(to route: MenuBarPanelRoute) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = true
            withAnimation(.easeInOut(duration: 0.22)) {
                panelState.route = route
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closedPopover = notification.object as? NSPopover,
              closedPopover === popover else {
            return
        }
        toggleGate.panelDidClose()
        panelState.isPresented = false
        if panelState.route != .dashboard {
            panelState.route = .dashboard
        }
        DispatchQueue.main.async { [weak self] in
            self?.toggleGate.clearSuppression()
        }
    }

    private func releasePanel() {
        panelState.isPresented = false
        panelState.route = .dashboard
        popover?.delegate = nil
        popover?.contentViewController = nil
        popover = nil
        hostingController = nil
    }

    private func trackMenuBarState() {
        guard isStarted else { return }

        store.setTrackedProviders(preferences.trackedProviderIDs)
        let state = withObservationTracking {
            _ = preferences.language
            return (
                groups: store.menuBarProviderReadings(
                    for: preferences.menuBarProviderConfigurations,
                    displayMode: preferences.usageDisplayMode
                ),
                trackedProviders: preferences.trackedProviderIDs,
                refreshInterval: preferences.refreshInterval
            )
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.trackMenuBarState()
            }
        }

        store.setTrackedProviders(state.trackedProviders)
        store.setRefreshInterval(state.refreshInterval)
        updateStatusItem(with: state.groups)
    }

    private func updateStatusItem(with groups: [MenuBarProviderReadings]) {
        guard let button = statusItem?.button else { return }

        let collectionPresentation = MenuBarReadingsPresentation(
            groups: groups
        )
        button.toolTip = collectionPresentation.accessibilityLabel
        button.setAccessibilityLabel(collectionPresentation.accessibilityLabel)

        guard !groups.isEmpty else {
            button.attributedTitle = NSAttributedString()
            button.image = statusImage(for: nil)
            button.title = ""
            return
        }

        button.attributedTitle = NSAttributedString()
        button.image = nil
        button.title = ""
        button.image = MenuBarStatusImageRenderer.image(
            for: groups,
            font: button.font ?? NSFont.menuBarFont(ofSize: 0)
        )
    }

    private func statusImage(for provider: ProviderID?) -> NSImage {
        if let provider {
            return ProviderIcon.templateImage(for: provider, size: 15)
        }

        guard let source = NSImage(
            systemSymbolName: "gauge.with.dots.needle.50percent",
            accessibilityDescription: nil
        ), let image = source.copy() as? NSImage else {
            return NSImage(size: NSSize(width: 15, height: 15))
        }
        image.size = NSSize(width: 15, height: 15)
        image.isTemplate = true
        return image
    }
}

private struct RouteIDKey: LayoutValueKey {
    static let defaultValue: MenuBarPanelRoute? = nil
}

/// Sizes the popover strictly to the active route so incoming and outgoing
/// views cross-fade in place while NSPopover smoothly animates its frame.
private struct PanelRouteLayout: Layout {
    let activeRoute: MenuBarPanelRoute

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard let active = subviews.first(where: {
            $0[RouteIDKey.self] == activeRoute
        }) ?? subviews.last else {
            return .zero
        }
        let width = active[RouteIDKey.self]?.width ?? proposal.width
        let measured = active.sizeThatFits(
            ProposedViewSize(width: width, height: nil)
        )
        return CGSize(
            width: width ?? ceil(measured.width),
            height: ceil(measured.height)
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        for subview in subviews {
            let width = subview[RouteIDKey.self]?.width ?? bounds.width
            let measured = subview.sizeThatFits(
                ProposedViewSize(width: width, height: nil)
            )
            subview.place(
                at: CGPoint(x: bounds.midX, y: bounds.minY),
                anchor: .top,
                proposal: ProposedViewSize(
                    width: width,
                    height: ceil(measured.height)
                )
            )
        }
    }
}

private struct MenuBarPanelRootView: View {
    @Bindable var panelState: MenuBarPanelState
    let store: UsageStore
    @Bindable var preferences: AppPreferences
    @Bindable var launchAtLogin: LaunchAtLoginController
    @Bindable var updateController: UpdateController
    let openSettings: @MainActor () -> Void
    let showDashboard: @MainActor () -> Void

    @State private var now = Date()

    var body: some View {
        let language = preferences.language
        PanelRouteLayout(activeRoute: panelState.route) {
            if panelState.route == .dashboard {
                DashboardView(
                    store: store,
                    launchAtLogin: launchAtLogin,
                    usageDisplayMode: $preferences.usageDisplayMode,
                    refreshInterval: $preferences.refreshInterval,
                    availableUpdateVersion: updateController.availableVersion,
                    isCheckingForUpdates: updateController.isChecking,
                    checkForUpdates: updateController.checkForUpdates,
                    openSettings: openSettings,
                    providerOrder: preferences.providerOrder,
                    now: now
                )
                .layoutValue(key: RouteIDKey.self, value: .dashboard)
                .transition(.opacity)
            }

            if panelState.route == .settings {
                SettingsView(
                    store: store,
                    preferences: preferences,
                    launchAtLogin: launchAtLogin,
                    updateController: updateController,
                    showDashboard: showDashboard
                )
                .layoutValue(key: RouteIDKey.self, value: .settings)
                .transition(.opacity)
            }
        }
        .clipped()
        .environment(\.locale, language.resolvedLocale)
        .id(language)
        .task(id: panelState.isPresented) {
            guard panelState.isPresented else { return }
            now = Date()
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                now = Date()
            }
        }
    }
}
