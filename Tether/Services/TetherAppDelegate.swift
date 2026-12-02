//
//  TetherAppDelegate.swift
//  Tether
//
//  AppKit lifecycle delegate handling activation policy, Dock reopens,
//  background-service preservation when closing windows, and Dock file drops.
//

import AppKit
import Foundation

@MainActor
public final class TetherAppDelegate: NSObject, NSApplicationDelegate {
    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private static var isDemoMode: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-TetherDemoData")
        #else
        false
        #endif
    }

    public func applicationWillFinishLaunching(_ notification: Notification) {
        AppLifecycleController.shared.prepareBeforeLaunch(isTesting: Self.isRunningTests)
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        AppLifecycleController.shared.handleDidFinishLaunching(
            isTesting: Self.isRunningTests,
            isDemoMode: Self.isDemoMode
        )
        if !Self.isRunningTests {
            DockBadgeController.shared.reapplyRenderedBadge()
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !Self.isRunningTests else { return false }
        AppLifecycleController.shared.requestOpenMainWindow(forReopen: true)
        return true
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        guard !Self.isRunningTests else { return }
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        _ = AppLifecycleController.shared.handleDroppedFiles?(files)
    }

    public func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        AppLifecycleController.shared.dockMenuBuilder?()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        guard !Self.isRunningTests else { return }
        CompanionMessagingServer.shared.stop()
        TetherService.shared.stop()
    }
}
