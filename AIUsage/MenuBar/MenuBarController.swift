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
private final class MenuBarClockState {
    var now = Date()
    var maxPanelHeight: CGFloat?
}

private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Flipped container that keeps hosted views horizontally centered and pinned
/// to the top edge without resizing them on intermediate animation frames.
private final class PanelClipView: NSView {
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 20
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        for subview in subviews {
            var frame = subview.frame
            frame.origin.x = round((bounds.width - frame.width) / 2)
            frame.origin.y = 0
            if subview.frame != frame {
                subview.frame = frame
            }
        }
    }
}

private final class PanelBorderView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 20
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        updateBorderColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorderColor()
    }

    private func updateBorderColor() {
        let match = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        let color = match == .darkAqua
            ? NSColor.white.withAlphaComponent(0.18)
            : NSColor.black.withAlphaComponent(0.10)
        layer?.borderColor = color.cgColor
    }
}

@MainActor
final class MenuBarController: NSObject {
    private static let panelCornerRadius: CGFloat = 20
    private static let screenMargin: CGFloat = 8
    private static let menuBarGap: CGFloat = 6

    private let store: UsageStore
    private let preferences: AppPreferences
    private let launchAtLogin: LaunchAtLoginController
    private let updateController: UpdateController
    private let cloudSync: CloudSyncController?
    private let statusBar: NSStatusBar
    private let application: any ApplicationActivating

    private var statusItem: NSStatusItem?
    private var panel: KeyablePanel?
    private var clipView: PanelClipView?
    private var dashboardController: NSHostingController<DashboardHostView>?
    private var settingsController: NSHostingController<SettingsHostView>?
    private var cachedDashboardHeight: CGFloat = 0
    private var cachedSettingsHeight: CGFloat = 0
    private var dashboardHeightDirty = true
    private var settingsHeightDirty = true
    private let clockState = MenuBarClockState()

    private var panelRoute: MenuBarPanelRoute = .dashboard
    private var anchorMidX: CGFloat?
    private var anchorTopY: CGFloat?
    private var anchorVisibleFrame: NSRect?
    private var isTransitioning = false
    private var transitionGeneration = 0
    private var clockTask: Task<Void, Never>?
    private var prewarmTask: Task<Void, Never>?
    private var idleMeasureTask: Task<Void, Never>?
    private var globalMouseMonitor: Any?
    private var localEventMonitor: Any?
    private var isStarted = false
    private var toggleGate = PanelToggleGate()

    init(
        store: UsageStore,
        preferences: AppPreferences,
        launchAtLogin: LaunchAtLoginController,
        updateController: UpdateController,
        cloudSync: CloudSyncController? = nil,
        statusBar: NSStatusBar = .system,
        application: any ApplicationActivating = NSApplication.shared
    ) {
        self.store = store
        self.preferences = preferences
        self.launchAtLogin = launchAtLogin
        self.updateController = updateController
        self.cloudSync = cloudSync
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
            button.sendAction(on: [.leftMouseDown])
            button.imagePosition = .imageLeading
            button.imageScaling = .scaleProportionallyDown
            button.font = .monospacedDigitSystemFont(
                ofSize: NSFont.systemFontSize,
                weight: .regular
            )
        }

        trackMenuBarState()
        store.start()
        cloudSync?.start()

        prewarmTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.isStarted, !Task.isCancelled else { return }
            self.prewarmPanel()
        }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        prewarmTask?.cancel()
        prewarmTask = nil
        idleMeasureTask?.cancel()
        idleMeasureTask = nil
        cloudSync?.stop()
        store.stop()
        closePanel(suppressNextToggle: false)
        releasePanel()

        if let statusItem {
            statusBar.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    @objc
    private func togglePanel(_ sender: Any?) {
        guard !toggleGate.consumeSuppression() else { return }

        if panel?.isVisible == true {
            closePanel(suppressNextToggle: false)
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
        guard isStarted else { return }
        showPanel(route: .dashboard)
    }

    private func prewarmPanel() {
        _ = ensurePanel()
        _ = resolvedSize(for: .dashboard)
        _ = resolvedSize(for: .settings)
    }

    private func scheduleIdleMeasurement() {
        idleMeasureTask?.cancel()
        idleMeasureTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self,
                  self.isStarted,
                  !Task.isCancelled,
                  self.panel?.isVisible != true else {
                return
            }
            if self.dashboardController != nil {
                _ = self.resolvedSize(for: .dashboard)
            }
            if self.settingsController != nil {
                _ = self.resolvedSize(for: .settings)
            }
        }
    }

    private func ensurePanel() -> (KeyablePanel, PanelClipView) {
        if let panel, let clipView {
            return (panel, clipView)
        }

        let initialRect = NSRect(
            x: 0,
            y: 0,
            width: MenuBarPanelRoute.dashboard.width,
            height: 280
        )
        let panel = KeyablePanel(
            contentRect: initialRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [
            .transient,
            .moveToActiveSpace,
            .fullScreenAuxiliary,
            .ignoresCycle
        ]

        let backdrop = NSVisualEffectView(frame: initialRect)
        backdrop.autoresizingMask = [.width, .height]
        backdrop.material = .popover
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.maskImage = Self.roundedMaskImage(
            cornerRadius: Self.panelCornerRadius
        )

        let clip = PanelClipView(frame: backdrop.bounds)
        clip.autoresizingMask = [.width, .height]

        let border = PanelBorderView(frame: backdrop.bounds)
        border.autoresizingMask = [.width, .height]

        backdrop.addSubview(clip)
        backdrop.addSubview(border)
        panel.contentView = backdrop

        self.panel = panel
        self.clipView = clip
        return (panel, clip)
    }

    private func ensureDashboardController() -> NSHostingController<DashboardHostView> {
        if let dashboardController {
            return dashboardController
        }
        let (_, clip) = ensurePanel()
        let rootView = DashboardHostView(
            clockState: clockState,
            store: store,
            preferences: preferences,
            launchAtLogin: launchAtLogin,
            updateController: updateController,
            cloudSync: cloudSync,
            openSettings: { [weak self] in
                DispatchQueue.main.async {
                    self?.showSettings()
                }
            },
            onHeightChange: { [weak self] height in
                self?.handleContentHeightChange(height, for: .dashboard)
            }
        )
        let controller = NSHostingController(rootView: rootView)
        controller.sizingOptions = []
        clip.addSubview(controller.view)
        self.dashboardController = controller
        self.dashboardHeightDirty = true
        return controller
    }

    private func ensureSettingsController() -> NSHostingController<SettingsHostView> {
        if let settingsController {
            return settingsController
        }
        let (_, clip) = ensurePanel()
        let rootView = SettingsHostView(
            clockState: clockState,
            store: store,
            preferences: preferences,
            launchAtLogin: launchAtLogin,
            updateController: updateController,
            cloudSync: cloudSync,
            showDashboard: { [weak self] in
                DispatchQueue.main.async {
                    self?.showDashboard()
                }
            },
            onHeightChange: { [weak self] height in
                self?.handleContentHeightChange(height, for: .settings)
            }
        )
        let controller = NSHostingController(rootView: rootView)
        controller.sizingOptions = []
        controller.view.isHidden = true
        controller.view.alphaValue = 0
        clip.addSubview(controller.view)
        self.settingsController = controller
        self.settingsHeightDirty = true
        return controller
    }

    private func measureHeight<Content: View>(
        of controller: NSHostingController<Content>,
        width: CGFloat
    ) -> CGFloat {
        let measured = controller.sizeThatFits(
            in: NSSize(width: width, height: .greatestFiniteMagnitude)
        )
        return max(ceil(measured.height), 60)
    }

    private func resolvedSize(for route: MenuBarPanelRoute) -> NSSize {
        switch route {
        case .dashboard:
            let controller = ensureDashboardController()
            let height: CGFloat
            if !dashboardHeightDirty, cachedDashboardHeight > 0 {
                height = cachedDashboardHeight
            } else {
                height = measureHeight(of: controller, width: route.width)
                cachedDashboardHeight = height
                dashboardHeightDirty = false
            }
            let view = controller.view
            if abs(view.frame.width - route.width) > 0.5 ||
                abs(view.frame.height - height) > 0.5 {
                view.frame.size = NSSize(width: route.width, height: height)
            }
            return NSSize(width: route.width, height: height)

        case .settings:
            let controller = ensureSettingsController()
            let height: CGFloat
            if !settingsHeightDirty, cachedSettingsHeight > 0 {
                height = cachedSettingsHeight
            } else {
                height = measureHeight(of: controller, width: route.width)
                cachedSettingsHeight = height
                settingsHeightDirty = false
            }
            let view = controller.view
            if abs(view.frame.width - route.width) > 0.5 ||
                abs(view.frame.height - height) > 0.5 {
                view.frame.size = NSSize(width: route.width, height: height)
            }
            return NSSize(width: route.width, height: height)
        }
    }

    private func captureAnchor(from button: NSStatusBarButton) {
        let rectInWindow = button.convert(button.bounds, to: nil)
        let screenRect = button.window?.convertToScreen(rectInWindow)
            ?? NSRect(x: 0, y: 0, width: 32, height: 24)
        let screen = button.window?.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let topY = min(
            screenRect.minY - Self.menuBarGap,
            visibleFrame.maxY - Self.menuBarGap
        )
        anchorMidX = screenRect.midX
        anchorTopY = topY
        anchorVisibleFrame = visibleFrame
        clockState.maxPanelHeight = max(
            420,
            floor(topY - (visibleFrame.minY + Self.screenMargin))
        )
    }

    private func targetFrame(for size: NSSize) -> NSRect {
        if anchorMidX == nil, let button = statusItem?.button {
            captureAnchor(from: button)
        }
        let visibleFrame = anchorVisibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let midX = anchorMidX ?? visibleFrame.midX
        let topY = anchorTopY ?? (visibleFrame.maxY - Self.menuBarGap)

        var x = round(midX - size.width / 2)
        let minX = visibleFrame.minX + Self.screenMargin
        let maxX = visibleFrame.maxX - size.width - Self.screenMargin
        if maxX >= minX {
            x = min(max(x, minX), maxX)
        }

        let y = max(
            round(topY - size.height),
            visibleFrame.minY + Self.screenMargin
        )
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func showPanel(route: MenuBarPanelRoute) {
        guard let button = statusItem?.button else { return }

        let (panel, clip) = ensurePanel()
        if panel.isVisible {
            guard panelRoute != route else { return }
            transition(to: route, in: panel, clip: clip)
            return
        }

        transitionGeneration += 1
        isTransitioning = false
        panelRoute = route
        clockState.now = Date()
        captureAnchor(from: button)

        let dashView = ensureDashboardController().view
        let setView = (route == .settings ? ensureSettingsController() : settingsController)?.view
        let size = resolvedSize(for: route)

        switch route {
        case .dashboard:
            dashView.isHidden = false
            dashView.alphaValue = 1
            setView?.isHidden = true
            setView?.alphaValue = 0
        case .settings:
            let ensuredSetView = setView ?? ensureSettingsController().view
            ensuredSetView.isHidden = false
            ensuredSetView.alphaValue = 1
            dashView.isHidden = true
            dashView.alphaValue = 0
        }

        let frame = targetFrame(for: size)
        panel.setFrame(frame, display: true)
        clip.needsLayout = true
        clip.layoutSubtreeIfNeeded()
        panel.invalidateShadow()

        // Present immediately without open transition animation, and activate
        // so Liquid Glass renders its active appearance.
        panel.orderFrontRegardless()
        application.activate()
        panel.makeKey()

        startClock()
        startDismissMonitors()
    }

    private func transition(
        to route: MenuBarPanelRoute,
        in panel: KeyablePanel,
        clip: PanelClipView
    ) {
        transitionGeneration += 1
        let generation = transitionGeneration
        isTransitioning = true
        panelRoute = route

        let dashController = ensureDashboardController()
        let setController = ensureSettingsController()
        let incoming: NSView
        let outgoing: NSView
        let size: NSSize

        switch route {
        case .dashboard:
            incoming = dashController.view
            outgoing = setController.view
            let h = measureHeight(of: dashController, width: route.width)
            cachedDashboardHeight = h
            dashboardHeightDirty = false
            size = NSSize(width: route.width, height: h)
        case .settings:
            incoming = setController.view
            outgoing = dashController.view
            let h = measureHeight(of: setController, width: route.width)
            cachedSettingsHeight = h
            settingsHeightDirty = false
            size = NSSize(width: route.width, height: h)
        }

        incoming.frame = NSRect(
            x: round((clip.bounds.width - size.width) / 2),
            y: 0,
            width: size.width,
            height: size.height
        )
        outgoing.alphaValue = 0
        outgoing.isHidden = true
        incoming.alphaValue = 0
        incoming.isHidden = false
        clip.needsLayout = true
        clip.layoutSubtreeIfNeeded()

        let destinationFrame = targetFrame(for: size)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(
                controlPoints: 0.2,
                0.88,
                0.25,
                1.0
            )
            panel.animator().setFrame(destinationFrame, display: true)
            incoming.animator().alphaValue = 1
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.transitionGeneration == generation else {
                    return
                }
                self.isTransitioning = false
                incoming.alphaValue = 1
                let latestHeight = route == .dashboard
                    ? self.cachedDashboardHeight
                    : self.cachedSettingsHeight
                if latestHeight >= 60 {
                    let reconciled = self.targetFrame(
                        for: NSSize(width: route.width, height: latestHeight)
                    )
                    if abs(panel.frame.height - reconciled.height) > 0.5 ||
                        abs(panel.frame.origin.y - reconciled.origin.y) > 0.5 {
                        panel.setFrame(reconciled, display: true)
                        clip.needsLayout = true
                    }
                }
                panel.invalidateShadow()
            }
        }
    }

    private func handleContentHeightChange(
        _ rawHeight: CGFloat,
        for route: MenuBarPanelRoute
    ) {
        let height = ceil(rawHeight)
        guard height >= 60 else { return }

        switch route {
        case .dashboard:
            cachedDashboardHeight = height
            dashboardHeightDirty = false
            dashboardController?.view.frame.size = NSSize(
                width: route.width,
                height: height
            )
        case .settings:
            cachedSettingsHeight = height
            settingsHeightDirty = false
            settingsController?.view.frame.size = NSSize(
                width: route.width,
                height: height
            )
        }

        guard let panel,
              panel.isVisible,
              !isTransitioning,
              panelRoute == route else {
            return
        }
        let nextFrame = targetFrame(
            for: NSSize(width: route.width, height: height)
        )
        if abs(panel.frame.height - nextFrame.height) > 0.5 ||
            abs(panel.frame.origin.y - nextFrame.origin.y) > 0.5 {
            panel.setFrame(nextFrame, display: true)
            clipView?.needsLayout = true
            panel.invalidateShadow()
        }
    }

    private func closePanel(suppressNextToggle: Bool) {
        stopDismissMonitors()
        stopClock()
        transitionGeneration += 1
        isTransitioning = false

        guard let panel, panel.isVisible else { return }

        if suppressNextToggle {
            toggleGate.panelDidClose()
            DispatchQueue.main.async { [weak self] in
                self?.toggleGate.clearSuppression()
            }
        }

        panel.orderOut(nil)
        anchorMidX = nil
        anchorTopY = nil
        anchorVisibleFrame = nil

        if panelRoute != .dashboard {
            panelRoute = .dashboard
            dashboardController?.view.isHidden = false
            dashboardController?.view.alphaValue = 1
            settingsController?.view.isHidden = true
            settingsController?.view.alphaValue = 0
        }
    }

    private func releasePanel() {
        stopDismissMonitors()
        stopClock()
        panel?.orderOut(nil)
        dashboardController?.view.removeFromSuperview()
        settingsController?.view.removeFromSuperview()
        dashboardController = nil
        settingsController = nil
        clipView = nil
        panel = nil
        cachedDashboardHeight = 0
        cachedSettingsHeight = 0
        dashboardHeightDirty = true
        settingsHeightDirty = true
        panelRoute = .dashboard
        anchorMidX = nil
        anchorTopY = nil
        anchorVisibleFrame = nil
    }

    private func startClock() {
        guard clockTask == nil else { return }
        clockTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                self.clockState.now = Date()
            }
        }
    }

    private func stopClock() {
        clockTask?.cancel()
        clockTask = nil
    }

    private func startDismissMonitors() {
        stopDismissMonitors()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidResignActive(_:)),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(activeSpaceDidChange(_:)),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                self?.closePanel(suppressNextToggle: false)
            }
        }

        localEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown]
        ) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 {
                self.closePanel(suppressNextToggle: false)
                return nil
            }
            return event
        }
    }

    private func stopDismissMonitors() {
        NotificationCenter.default.removeObserver(
            self,
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.removeObserver(
            self,
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    @objc
    private func applicationDidResignActive(_ notification: Notification) {
        closePanel(suppressNextToggle: false)
    }

    @objc
    private func activeSpaceDidChange(_ notification: Notification) {
        closePanel(suppressNextToggle: false)
    }

    private func trackMenuBarState() {
        guard isStarted else { return }

        store.setTrackedProviders(preferences.trackedProviderIDs)
        let state = withObservationTracking {
            _ = preferences.language
            _ = preferences.providerOrder
            _ = store.states
            return (
                groups: cloudSync?.usesRemoteSource == true
                    ? cloudSync?.menuBarGroups(preferences: preferences, now: Date()) ?? []
                    : store.menuBarProviderReadings(
                    for: preferences.menuBarProviderConfigurations,
                    displayMode: preferences.usageDisplayMode
                ),
                source: cloudSync?.selectedDevice?.name,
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
        updateStatusItem(with: state.groups, source: state.source)

        dashboardHeightDirty = true
        settingsHeightDirty = true
        if panel?.isVisible != true {
            scheduleIdleMeasurement()
        }
    }

    private func updateStatusItem(with groups: [MenuBarProviderReadings], source: String?) {
        guard let button = statusItem?.button else { return }

        let collectionPresentation = MenuBarReadingsPresentation(
            groups: groups
        )
        let label = [source, collectionPresentation.accessibilityLabel].compactMap { $0 }.joined(separator: " · ")
        button.toolTip = label
        button.setAccessibilityLabel(label)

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

    private static func roundedMaskImage(cornerRadius: CGFloat) -> NSImage {
        let edgeLength = cornerRadius * 2 + 2
        let image = NSImage(
            size: NSSize(width: edgeLength, height: edgeLength),
            flipped: false
        ) { rect in
            let path = NSBezierPath(
                roundedRect: rect,
                xRadius: cornerRadius,
                yRadius: cornerRadius
            )
            NSColor.black.set()
            path.fill()
            return true
        }
        image.capInsets = NSEdgeInsets(
            top: cornerRadius,
            left: cornerRadius,
            bottom: cornerRadius,
            right: cornerRadius
        )
        image.resizingMode = .stretch
        return image
    }
}

private struct DashboardHostView: View {
    @Bindable var clockState: MenuBarClockState
    let store: UsageStore
    @Bindable var preferences: AppPreferences
    let launchAtLogin: LaunchAtLoginController
    @Bindable var updateController: UpdateController
    let cloudSync: CloudSyncController?
    let openSettings: @MainActor () -> Void
    let onHeightChange: @MainActor (CGFloat) -> Void

    var body: some View {
        let language = preferences.language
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
            now: clockState.now,
            maxPanelHeight: clockState.maxPanelHeight,
            cloudSync: cloudSync
        )
        .environment(\.appLanguage, language)
        .environment(\.locale, language.resolvedLocale)
        .onGeometryChange(for: CGFloat.self) { proxy in
            ceil(proxy.size.height)
        } action: { height in
            onHeightChange(height)
        }
    }
}

private struct SettingsHostView: View {
    @Bindable var clockState: MenuBarClockState
    let store: UsageStore
    @Bindable var preferences: AppPreferences
    @Bindable var launchAtLogin: LaunchAtLoginController
    @Bindable var updateController: UpdateController
    let cloudSync: CloudSyncController?
    let showDashboard: @MainActor () -> Void
    let onHeightChange: @MainActor (CGFloat) -> Void

    var body: some View {
        let language = preferences.language
        SettingsView(
            store: store,
            preferences: preferences,
            launchAtLogin: launchAtLogin,
            updateController: updateController,
            showDashboard: showDashboard,
            maxPanelHeight: clockState.maxPanelHeight,
            cloudSync: cloudSync
        )
        .environment(\.appLanguage, language)
        .environment(\.locale, language.resolvedLocale)
        .onGeometryChange(for: CGFloat.self) { proxy in
            ceil(proxy.size.height)
        } action: { height in
            onHeightChange(height)
        }
    }
}
