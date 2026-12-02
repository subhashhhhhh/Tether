//
//  TetherMessagesDelegate.swift
//  TetherMessages
//
//  AppKit delegate for Tether Messages.app: stays in the macOS Dock with live
//  unread badges, starts quietly at Launch at Login, restores the window on
//  Dock click, never resurrects in the background after Cmd+Q, and exposes
//  native Dock menu actions.
//

import AppKit
import Carbon
import Foundation

@MainActor
public final class TetherMessagesDelegate: NSObject, NSApplicationDelegate {
    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    public weak var mainWindow: NSWindow?
    public var openWindowAction: (() -> Void)?
    public var onWindowVisibilityMaybeChanged: (() -> Void)?
    public private(set) var launchedAtLogin: Bool = false

    public func applicationWillFinishLaunching(_ notification: Notification) {
        guard !Self.isRunningTests else { return }
        launchedAtLogin = Self.detectLaunchedAtLogin()
        let app: NSApplication? = NSApp
        app?.setActivationPolicy(.regular)
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        guard !Self.isRunningTests else { return }
        CompanionMessagesModel.shared.start()
        if !launchedAtLogin {
            openMainWindow()
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !Self.isRunningTests else { return false }
        openMainWindow()
        return true
    }

    public func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        CompanionMessagesModel.shared.buildDockMenu()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        guard !Self.isRunningTests else { return }
        CompanionMessagesModel.shared.shutdown()
    }

    public func openMainWindow() {
        if let mainWindow, mainWindow.isVisible || mainWindow.isMiniaturized {
            if mainWindow.isMiniaturized {
                mainWindow.deminiaturize(nil)
            }
            mainWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            onWindowVisibilityMaybeChanged?()
            return
        }

        openWindowAction?()
        DispatchQueue.main.async {
            if let mainWindow = self.mainWindow {
                if mainWindow.isMiniaturized { mainWindow.deminiaturize(nil) }
                mainWindow.makeKeyAndOrderFront(nil)
            }
            NSApp.activate(ignoringOtherApps: true)
            self.onWindowVisibilityMaybeChanged?()
        }
    }

    public static func detectLaunchedAtLogin(event: NSAppleEventDescriptor? = nil) -> Bool {
        guard let descriptor = event ?? NSAppleEventManager.shared().currentAppleEvent else {
            return false
        }
        guard descriptor.eventID == kAEOpenApplication else { return false }
        let propData = descriptor.paramDescriptor(forKeyword: keyAEPropData)
        return propData?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}
