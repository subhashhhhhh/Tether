//
//  MessagingSnapshots.swift
//  TetherTests
//
//  Renders Light and Dark snapshots of the new Dock/Messaging settings and
//  menu bar unread states when TETHER_MARKETING_DIR is set.
//

import AppKit
import SwiftUI
import Testing
@testable import Tether

@MainActor
@Suite(.serialized)
struct MessagingSnapshots {
    static let outputDirectory = ProcessInfo.processInfo.environment["TETHER_MARKETING_DIR"]

    @Test(.enabled(if: outputDirectory != nil))
    func captureMessagingScreens() async throws {
        let dir = URL(fileURLWithPath: Self.outputDirectory!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let suite = "TetherTests.Snapshots.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let visiblePrefs = MenuBarMessagingPreferences(defaults: defaults)
        visiblePrefs.showMenuBarUnreadIndicator = true
        visiblePrefs.showMenuBarRecentUnread = true
        visiblePrefs.hideMenuBarMessagePreviews = false

        let privateSuite = "TetherTests.Snapshots.Private.\(UUID().uuidString)"
        let privateDefaults = try #require(UserDefaults(suiteName: privateSuite))
        defer { privateDefaults.removePersistentDomain(forName: privateSuite) }

        let privatePrefs = MenuBarMessagingPreferences(defaults: privateDefaults)
        privatePrefs.showMenuBarUnreadIndicator = true
        privatePrefs.showMenuBarRecentUnread = true
        privatePrefs.hideMenuBarMessagePreviews = true

        let settingsVM = SettingsViewModel.mock()
        settingsVM.presentationMode = .dockAndMenuBar
        settingsVM.messagesFirstMode = true
        settingsVM.showMenuBarUnreadIndicator = true
        settingsVM.showMenuBarRecentUnread = true

        for dark in [false, true] {
            let theme = dark ? "dark" : "light"
            try await capture(
                SettingsView(viewModel: settingsVM),
                size: CGSize(width: 560, height: 560),
                dark: dark,
                to: dir.appendingPathComponent("settings-general-updated-\(theme).png")
            )
            try await capture(
                MenuBarView(appModel: .mock(), menuBarPrefs: visiblePrefs).fixedSize(),
                size: nil,
                dark: dark,
                titled: false,
                to: dir.appendingPathComponent("menubar-unread-\(theme).png")
            )
            try await capture(
                MenuBarView(appModel: .mock(), menuBarPrefs: privatePrefs).fixedSize(),
                size: nil,
                dark: dark,
                titled: false,
                to: dir.appendingPathComponent("menubar-unread-private-\(theme).png")
            )
        }
    }

    private func capture<V: View>(
        _ view: V,
        size: CGSize?,
        dark: Bool,
        titled: Bool = true,
        scale: CGFloat = 2,
        to url: URL
    ) async throws {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        let hosting = NSHostingController(rootView: AnyView(
            size.map { AnyView(view.frame(width: $0.width, height: $0.height)) } ?? AnyView(view)
        ))
        let style: NSWindow.StyleMask = titled
            ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            : [.borderless]
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = style
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.backgroundColor = .windowBackgroundColor
        window.title = "Tether"
        if let size { window.setContentSize(size) }
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        defer { window.close() }

        try await Task.sleep(for: .milliseconds(1200))

        if let root = window.contentView?.superview { Self.flattenMaterials(in: root) }
        try await Task.sleep(for: .milliseconds(300))

        guard let frameView = window.contentView?.superview ?? window.contentView else { return }
        frameView.layoutSubtreeIfNeeded()
        let bounds = frameView.bounds
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(bounds.width * scale),
            pixelsHigh: Int(bounds.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return }
        rep.size = bounds.size
        frameView.cacheDisplay(in: bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func flattenMaterials(in view: NSView) {
        if let effect = view as? NSVisualEffectView {
            effect.state = .inactive
        }
        for subview in view.subviews { flattenMaterials(in: subview) }
    }
}
