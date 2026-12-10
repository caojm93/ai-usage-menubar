import AppKit
import SwiftUI
import UserNotifications

@main
struct AIUsageApp: App {
    @NSApplicationDelegateAdaptor(AIUsageAppDelegate.self)
    private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class AIUsageAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let services: AppServices
    private var menuBarController: MenuBarController?
    private var settingsMenuItem: NSMenuItem?
    private var quitMenuItem: NSMenuItem?

    override init() {
        services = AppServices(
            startingUpdater: !Self.isRunningTests,
            defaults: Self.isRunningTests ? Self.testHostDefaults() : .standard
        )
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !Self.isRunningTests else { return }
        UNUserNotificationCenter.current().delegate = self

        if Self.isInstalledInApplicationsFolder {
            services.launchAtLogin.enableByDefaultIfNeeded()
        }

        let services = self.services
        let menuBarController = MenuBarController(
            store: services.store,
            preferences: services.preferences,
            launchAtLogin: services.launchAtLogin,
            updateController: services.updateController,
            cloudSync: services.cloudSync
        )
        menuBarController.start()
        self.menuBarController = menuBarController
        installMainMenu()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(updateMainMenuTitles(_:)),
            name: L10n.languageDidChangeNotification,
            object: nil
        )

        Task {
            await services.store.refresh()
            services.preferences.configureDefaultMenuBarProviders(
                availableItemsByProvider:
                    services.store.availableMenuBarItemsByProvider
            )
            if !services.preferences.hasCompletedInitialSetup {
                menuBarController.showSettings()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NotificationCenter.default.removeObserver(
            self,
            name: L10n.languageDidChangeNotification,
            object: nil
        )
        menuBarController?.stop()
        menuBarController = nil
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    @objc
    private func openSettings(_ sender: Any?) {
        menuBarController?.showSettings()
    }

    @objc
    private func updateMainMenuTitles(_ notification: Notification) {
        settingsMenuItem?.title = L10n.tr("Settings…")
        quitMenuItem?.title = L10n.tr("Quit AI Usage")
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "AI Usage")

        let settingsItem = NSMenuItem(
            title: L10n.tr("Settings…"),
            action: #selector(openSettings(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        settingsMenuItem = settingsItem

        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(
            title: L10n.tr("Quit AI Usage"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = NSApplication.shared
        appMenu.addItem(quitItem)
        quitMenuItem = quitItem

        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(
            withTitle: "Cut",
            action: #selector(NSText.cut(_:)),
            keyEquivalent: "x"
        )
        editMenu.addItem(
            withTitle: "Copy",
            action: #selector(NSText.copy(_:)),
            keyEquivalent: "c"
        )
        editMenu.addItem(
            withTitle: "Paste",
            action: #selector(NSText.paste(_:)),
            keyEquivalent: "v"
        )
        editMenu.addItem(
            withTitle: "Select All",
            action: #selector(NSText.selectAll(_:)),
            keyEquivalent: "a"
        )
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApplication.shared.mainMenu = mainMenu
    }

    /// The test host shares the app's bundle identifier, so it must never
    /// migrate or rewrite the settings of the installed app.
    private static func testHostDefaults() -> UserDefaults {
        let suiteName = "com.burakgon.aiusage.test-host"
        // A suite name distinct from the bundle identifier always succeeds.
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private static var isInstalledInApplicationsFolder: Bool {
        let bundlePath = Bundle.main.bundleURL.standardizedFileURL.path
        let homeApplicationsPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
            .standardizedFileURL
            .path

        return bundlePath.hasPrefix("/Applications/") ||
            bundlePath.hasPrefix("\(homeApplicationsPath)/")
    }
}
