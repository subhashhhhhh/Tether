//
//  AppLifecycleController.swift
//  Tether
//
//  Coordinates NSApplication activation policy, MenuBarExtra visibility,
//  window open/reopen routing, and Launch-at-Login detection.
//

import AppKit
import Carbon
import Foundation
import Observation

@MainActor
@Observable
public final class AppLifecycleController {
    public static let shared = AppLifecycleController()

    public var presentationMode: AppPresentationMode {
        didSet {
            guard oldValue != presentationMode else { return }
            presentationMode.save(to: defaults)
            applyCurrentMode(activateIfShowingDock: true)
        }
    }

    /// Bound to SwiftUI's `MenuBarExtra(..., isInserted:)`.
    public var showsMenuBarItem: Bool

    public private(set) var launchedAtLogin: Bool = false
    public private(set) var hasCompletedLaunch: Bool = false

    /// Weak reference to the main Tether window once SwiftUI presents it.
    @ObservationIgnored public weak var mainWindow: NSWindow?

    /// Bridges injected by `TetherApp` / `TetherAppModel`.
    @ObservationIgnored public var openMainWindowAction: ((_ forReopen: Bool) -> Void)? {
        didSet { flushPendingMainWindowOpenIfNeeded() }
    }
    @ObservationIgnored public var openSettingsWindowAction: (() -> Void)?
    @ObservationIgnored public var dockMenuBuilder: (() -> NSMenu?)?
    @ObservationIgnored public var handleDroppedFiles: (([URL]) -> Bool)?

    @ObservationIgnored private var pendingInitialMainWindowOpen = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let policyApplier: @MainActor (NSApplication.ActivationPolicy, Bool) -> Void

    public init(
        defaults: UserDefaults = .standard,
        launchedAtLogin: Bool? = nil,
        policyApplier: (@MainActor (NSApplication.ActivationPolicy, Bool) -> Void)? = nil
    ) {
        self.defaults = defaults
        let initialMode = AppPresentationMode.load(from: defaults)
        self.presentationMode = initialMode
        self.showsMenuBarItem = initialMode.showsMenuBarItem
        self.launchedAtLogin = launchedAtLogin ?? Self.detectLaunchedAtLogin()
        self.policyApplier = policyApplier ?? { policy, shouldActivate in
            let app: NSApplication? = NSApp
            app?.setActivationPolicy(policy)
            if shouldActivate {
                app?.activate(ignoringOtherApps: true)
            }
        }
    }

    public func prepareBeforeLaunch(isTesting: Bool) {
        guard !isTesting else { return }
        launchedAtLogin = Self.detectLaunchedAtLogin()
        applyPolicySynchronously(presentationMode, activateIfShowingDock: false)
    }

    public func handleDidFinishLaunching(isTesting: Bool, isDemoMode: Bool) {
        guard !isTesting else { return }
        hasCompletedLaunch = true
        applyPolicySynchronously(presentationMode, activateIfShowingDock: false)

        guard !isDemoMode, presentationMode.shouldAutoOpenMainWindowOnLaunch(launchedAtLogin: launchedAtLogin) else {
            return
        }
        requestOpenMainWindow(forReopen: false)
    }

    public func requestOpenMainWindow(forReopen: Bool = true) {
        if let window = mainWindow, window.isVisible || window.isMiniaturized {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        if let openMainWindowAction {
            pendingInitialMainWindowOpen = false
            openMainWindowAction(forReopen)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            pendingInitialMainWindowOpen = true
        }
    }

    public func requestOpenSettings() {
        openSettingsWindowAction?()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Reapplies the current mode without stranding the user between menu bar and Dock.
    private func applyCurrentMode(activateIfShowingDock: Bool) {
        let mode = presentationMode
        if mode.showsMenuBarItem && !showsMenuBarItem {
            // Insert the menu bar item first when transitioning away from Dock-only
            // before dropping the Dock icon on the next runloop turn.
            showsMenuBarItem = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.presentationMode == mode else { return }
                self.policyApplier(mode.activationPolicy, activateIfShowingDock && mode.showsDockIcon)
            }
        } else {
            policyApplier(mode.activationPolicy, activateIfShowingDock && mode.showsDockIcon)
            showsMenuBarItem = mode.showsMenuBarItem
        }
    }

    private func applyPolicySynchronously(_ mode: AppPresentationMode, activateIfShowingDock: Bool) {
        showsMenuBarItem = mode.showsMenuBarItem
        policyApplier(mode.activationPolicy, activateIfShowingDock && mode.showsDockIcon)
    }

    private func flushPendingMainWindowOpenIfNeeded() {
        guard pendingInitialMainWindowOpen, let openMainWindowAction else { return }
        pendingInitialMainWindowOpen = false
        DispatchQueue.main.async {
            openMainWindowAction(false)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Standard AppKit check for Login Items launched by `launchd`/LoginWindow.
    public static func detectLaunchedAtLogin(event: NSAppleEventDescriptor? = nil) -> Bool {
        guard let descriptor = event ?? NSAppleEventManager.shared().currentAppleEvent else {
            return false
        }
        guard descriptor.eventID == kAEOpenApplication else { return false }
        let propData = descriptor.paramDescriptor(forKeyword: keyAEPropData)
        return propData?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}
