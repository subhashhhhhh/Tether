//
//  TetherApp.swift
//  Tether
//

import SwiftUI

@main
struct TetherApp: App {
    @NSApplicationDelegateAdaptor(TetherAppDelegate.self) private var appDelegate
    @State private var appModel: TetherAppModel
    @State private var lifecycle = AppLifecycleController.shared
    @State private var menuBarPrefs = MenuBarMessagingPreferences.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    init() {
        #if DEBUG
        // `-TetherDemoData` fills the UI with sample devices for screenshots and
        // design work, without touching the network.
        // `-TetherDemoRinging` also shows the Ring panel, without sound.
        // `-TetherDemoCall` also shows the incoming-call card.
        if ProcessInfo.processInfo.arguments.contains("-TetherDemoData") {
            _appModel = State(initialValue: .mock())
            PhoneFilesController.shared.showDemoDrive(for: "mock_phone")
            if ProcessInfo.processInfo.arguments.contains("-TetherDemoRinging") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    MacRinger.shared.showDemoPanel(deviceName: "Pixel 9 Pro")
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-TetherDemoCall") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    CallCard.shared.showDemo()
                }
            }
            return
        }
        #endif

        _appModel = State(initialValue: .shared)

        // Unit tests run inside a copy of the app. Starting the services there
        // would connect to the phone next to the real Tether and unmount its
        // phone drive as a "leftover".
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }

        // Eagerly initialize identity on main thread
        _ = DeviceIdentity.shared
        // Start background discovery and network services
        TetherService.shared.start()
        // Receive what's shared from the Share menu
        ShareInbox.shared.start()
        // Look for a newer release once a day
        UpdateController.shared.start()
        // Serve the phone's storage to Finder
        PhoneFilesController.shared.start()
        // Serve messaging state to the embedded Tether Messages companion
        CompanionMessagingServer.shared.start()
    }

    /// Demo data opens the main window at `-TetherDemoSection <section>`
    /// (overview when not given).
    private static var demoSection: DeviceSection? {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-TetherDemoData") else { return nil }
        return UserDefaults.standard.string(forKey: "TetherDemoSection").flatMap(DeviceSection.init) ?? .overview
        #else
        return nil
        #endif
    }

    var body: some Scene {
        let _ = configureLifecycleBridgesIfNeeded()

        MenuBarExtra(isInserted: $lifecycle.showsMenuBarItem) {
            MenuBarView(appModel: appModel)
                .tetherMotionPreference()
        } label: {
            MenuBarStatusLabel(
                imageName: appModel.statusMenuBarImageName,
                unreadCount: menuBarPrefs.showMenuBarUnreadIndicator ? appModel.totalUnreadMessageCount : 0
            )
        }
        .menuBarExtraStyle(.window)

        Window("Tether", id: "main") {
            MainWindowView(appModel: appModel, initialSection: Self.demoSection ?? .overview)
                .tetherMotionPreference()
        }
        .defaultSize(width: 1040, height: 700)
        .defaultLaunchBehavior(Self.demoSection == nil ? .suppressed : .presented)
        .windowToolbarStyle(.unified)
        .commands {
            TetherCommands(appModel: appModel)
        }

        Settings {
            SettingsView(viewModel: .shared)
                .tetherMotionPreference()
        }
    }

    private func configureLifecycleBridgesIfNeeded() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        guard lifecycle.openMainWindowAction == nil else { return }
        let openWin = openWindow
        let openSet = openSettings
        let model = appModel
        let controller = lifecycle
        DispatchQueue.main.async {
            if controller.openMainWindowAction == nil {
                controller.openMainWindowAction = { forReopen in
                    if model.pendingRoute == nil {
                        model.pendingRoute = model.routeForWindowOpen(forReopen: forReopen)
                    }
                    openWin(id: "main")
                }
            }
            if controller.openSettingsWindowAction == nil {
                controller.openSettingsWindowAction = {
                    openSet()
                }
            }
            if controller.handleDroppedFiles == nil {
                controller.handleDroppedFiles = { urls in
                    guard let device = model.primaryDevice else { return false }
                    let files = urls.filter(\.isFileURL)
                    guard !files.isEmpty else { return false }
                    device.sendFiles(files)
                    return true
                }
            }
        }
    }
}

private struct MenuBarStatusLabel: View {
    let imageName: String
    let unreadCount: Int

    private var badgeText: String? {
        MenuBarMessagePreviewFormatter.menuBarBadgeText(unreadCount: unreadCount)
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(imageName)
            if let badgeText {
                Text(badgeText)
                    .font(.caption.monospacedDigit().weight(.semibold))
            }
        }
        .accessibilityLabel(unreadCount > 0 ? "Tether, \(unreadCount) unread messages" : "Tether")
    }
}
