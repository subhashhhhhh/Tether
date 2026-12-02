//
//  AppPresentationMode.swift
//  Tether
//
//  Configurable presentation modes controlling Dock visibility, menu bar
//  insertion, and manual vs. Launch-at-Login window behavior.
//

import AppKit
import Foundation

nonisolated public enum AppPresentationMode: String, CaseIterable, Identifiable, Sendable {
    case menuBarOnly = "menu_bar_only"
    case dockAndMenuBar = "dock_and_menu_bar"
    case dockOnly = "dock_only"

    public static let userDefaultsKey = "tether_app_presentation_mode"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .menuBarOnly: "Menu bar only"
        case .dockAndMenuBar: "Dock and menu bar"
        case .dockOnly: "Dock only"
        }
    }

    public var detail: String {
        switch self {
        case .menuBarOnly:
            "Keep Tether out of the Dock and Command+Tab. Open it from the menu bar."
        case .dockAndMenuBar:
            "Show Tether in both the Dock and the menu bar. Closing the window leaves background services running."
        case .dockOnly:
            "Show Tether only in the Dock and Command+Tab, hiding its menu bar icon."
        }
    }

    public var showsDockIcon: Bool {
        self != .menuBarOnly
    }

    public var showsMenuBarItem: Bool {
        self != .dockOnly
    }

    public var activationPolicy: NSApplication.ActivationPolicy {
        showsDockIcon ? .regular : .accessory
    }

    /// Manual launches open the main window when Tether lives in the Dock;
    /// Launch at Login and Menu bar only start quietly in the background.
    public func shouldAutoOpenMainWindowOnLaunch(launchedAtLogin: Bool) -> Bool {
        !launchedAtLogin && showsDockIcon
    }

    public static func load(from defaults: UserDefaults = .standard) -> AppPresentationMode {
        guard let raw = defaults.string(forKey: userDefaultsKey),
              let mode = AppPresentationMode(rawValue: raw) else {
            return .menuBarOnly
        }
        return mode
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.userDefaultsKey)
    }
}
