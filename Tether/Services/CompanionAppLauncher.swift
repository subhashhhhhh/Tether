//
//  CompanionAppLauncher.swift
//  Tether
//
//  Coordinates launching, routing, and optional ~/Applications aliasing for
//  the embedded Tether Messages.app Dock companion.
//

import AppKit
import Darwin
import Foundation
import Observation

@MainActor
@Observable
public final class CompanionAppLauncher {
    public static let shared = CompanionAppLauncher()
    public static let useCompanionKey = "tether_use_companion_messages_app"

    public var useCompanionMessagesApp: Bool {
        didSet {
            guard oldValue != useCompanionMessagesApp else { return }
            defaults.set(useCompanionMessagesApp, forKey: Self.useCompanionKey)
            onPreferenceChange?()
        }
    }

    @ObservationIgnored public var onPreferenceChange: (() -> Void)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let backendBundleURL: URL
    @ObservationIgnored private let aliasURL: URL
    @ObservationIgnored private let launchHandler: (@MainActor (URL, CompanionNavigationCommand?) -> Bool)?

    public init(
        defaults: UserDefaults = .standard,
        backendBundleURL: URL = Bundle.main.bundleURL,
        aliasURL: URL = CompanionIPCPaths.userApplicationsAliasURL(),
        launchHandler: (@MainActor (URL, CompanionNavigationCommand?) -> Bool)? = nil
    ) {
        self.defaults = defaults
        self.backendBundleURL = backendBundleURL
        self.aliasURL = aliasURL
        self.launchHandler = launchHandler
        self.useCompanionMessagesApp = defaults.bool(forKey: Self.useCompanionKey)
    }

    public var embeddedCompanionURL: URL {
        CompanionIPCPaths.embeddedCompanionAppURL(in: backendBundleURL)
    }

    public var isCompanionAvailable: Bool {
        FileManager.default.fileExists(atPath: embeddedCompanionURL.path)
    }

    public var isAliasInstalled: Bool {
        var st = stat()
        return lstat(aliasURL.path, &st) == 0
    }

    public func openCompanionIfEnabled(command: CompanionNavigationCommand?) -> Bool {
        guard useCompanionMessagesApp else { return false }
        return openCompanion(command: command)
    }

    @discardableResult
    public func openCompanion(command: CompanionNavigationCommand? = nil) -> Bool {
        guard isCompanionAvailable || launchHandler != nil else { return false }

        if let launchHandler {
            return launchHandler(embeddedCompanionURL, command)
        }

        if let command {
            CompanionMessagingServer.shared.dispatchNavigationCommand(command)
        }

        if let running = NSRunningApplication.runningApplications(
            withBundleIdentifier: CompanionIPCProtocol.companionBundleIdentifier
        ).first {
            running.activate(options: [])
            return true
        }

        guard isCompanionAvailable else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at: embeddedCompanionURL, configuration: configuration) { _, error in
            if let error {
                TetherLog("[CompanionAppLauncher] Failed to launch Tether Messages.app: \(error.localizedDescription)")
            }
        }
        return true
    }

    @discardableResult
    public func installApplicationsAlias() -> Bool {
        guard isCompanionAvailable else { return false }
        let appsDir = aliasURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
            var st = stat()
            if lstat(aliasURL.path, &st) == 0 {
                // Only replace an existing symlink cleanly; never overwrite an independent app bundle.
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    try FileManager.default.removeItem(at: aliasURL)
                } else {
                    return false
                }
            }
            try FileManager.default.createSymbolicLink(at: aliasURL, withDestinationURL: embeddedCompanionURL)
            return true
        } catch {
            TetherLog("[CompanionAppLauncher] Failed to create ~/Applications symlink: \(error.localizedDescription)")
            return false
        }
    }

    public func removeApplicationsAlias() {
        var st = stat()
        if lstat(aliasURL.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
            try? FileManager.default.removeItem(at: aliasURL)
        }
    }

    public func revealCompanionInFinder() {
        guard isCompanionAvailable else { return }
        NSWorkspace.shared.activateFileViewerSelecting([embeddedCompanionURL])
    }
}
