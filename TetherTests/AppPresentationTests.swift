//
//  AppPresentationTests.swift
//  TetherTests
//
//  Tests for Dock presentation modes, preference persistence, launch-at-login
//  detection, and AppKit lifecycle rules.
//

import AppKit
import Carbon
import Foundation
import Testing
@testable import Tether

@MainActor
@Suite(.serialized)
struct AppPresentationTests {
    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "TetherTests.Presentation.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    @Test func defaultsToMenuBarOnly() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(AppPresentationMode.load(from: defaults) == .menuBarOnly)
        defaults.set("invalid_value", forKey: AppPresentationMode.userDefaultsKey)
        #expect(AppPresentationMode.load(from: defaults) == .menuBarOnly)
    }

    @Test func persistsPresentationModesAcrossInstances() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        for mode in AppPresentationMode.allCases {
            mode.save(to: defaults)
            #expect(AppPresentationMode.load(from: defaults) == mode)
        }
    }

    @Test func mapsPoliciesAndSurfacesCorrectly() {
        #expect(AppPresentationMode.menuBarOnly.activationPolicy == .accessory)
        #expect(!AppPresentationMode.menuBarOnly.showsDockIcon)
        #expect(AppPresentationMode.menuBarOnly.showsMenuBarItem)

        #expect(AppPresentationMode.dockAndMenuBar.activationPolicy == .regular)
        #expect(AppPresentationMode.dockAndMenuBar.showsDockIcon)
        #expect(AppPresentationMode.dockAndMenuBar.showsMenuBarItem)

        #expect(AppPresentationMode.dockOnly.activationPolicy == .regular)
        #expect(AppPresentationMode.dockOnly.showsDockIcon)
        #expect(!AppPresentationMode.dockOnly.showsMenuBarItem)
    }

    @Test func launchWindowMatrixRespectsLaunchAtLogin() {
        #expect(!AppPresentationMode.menuBarOnly.shouldAutoOpenMainWindowOnLaunch(launchedAtLogin: false))
        #expect(!AppPresentationMode.menuBarOnly.shouldAutoOpenMainWindowOnLaunch(launchedAtLogin: true))

        #expect(AppPresentationMode.dockAndMenuBar.shouldAutoOpenMainWindowOnLaunch(launchedAtLogin: false))
        #expect(!AppPresentationMode.dockAndMenuBar.shouldAutoOpenMainWindowOnLaunch(launchedAtLogin: true))

        #expect(AppPresentationMode.dockOnly.shouldAutoOpenMainWindowOnLaunch(launchedAtLogin: false))
        #expect(!AppPresentationMode.dockOnly.shouldAutoOpenMainWindowOnLaunch(launchedAtLogin: true))
    }

    @Test func detectsLaunchedAtLoginAppleEvent() {
        let loginEvent = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEOpenApplication),
            targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        loginEvent.setParam(
            NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsLogInItem)),
            forKeyword: AEKeyword(keyAEPropData)
        )
        #expect(AppLifecycleController.detectLaunchedAtLogin(event: loginEvent))

        let manualEvent = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEOpenApplication),
            targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        #expect(!AppLifecycleController.detectLaunchedAtLogin(event: manualEvent))
    }

    @Test func lifecycleControllerPersistsAndSwitchesModesLive() async throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var appliedPolicies: [(NSApplication.ActivationPolicy, Bool)] = []
        let controller = AppLifecycleController(defaults: defaults, launchedAtLogin: false) { policy, activate in
            appliedPolicies.append((policy, activate))
        }

        #expect(controller.presentationMode == .menuBarOnly)
        #expect(controller.showsMenuBarItem)

        controller.presentationMode = .dockAndMenuBar
        #expect(AppPresentationMode.load(from: defaults) == .dockAndMenuBar)
        #expect(controller.showsMenuBarItem)
        #expect(appliedPolicies.last?.0 == .regular)
        #expect(appliedPolicies.last?.1 == true)

        controller.presentationMode = .dockOnly
        #expect(!controller.showsMenuBarItem)
        #expect(appliedPolicies.last?.0 == .regular)

        controller.presentationMode = .menuBarOnly
        // Menu bar item is inserted immediately before dropping the Dock icon asynchronously.
        #expect(controller.showsMenuBarItem)
        try await Task.sleep(for: .milliseconds(50))
        #expect(appliedPolicies.last?.0 == .accessory)
    }

    @Test func manualLaunchOpensWindowOnlyInDockModes() {
        for mode in AppPresentationMode.allCases {
            let suite = "TetherTests.Launch.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            mode.save(to: defaults)

            var openedOnManual = 0
            let manualController = AppLifecycleController(defaults: defaults, launchedAtLogin: false) { _, _ in }
            manualController.openMainWindowAction = { _ in openedOnManual += 1 }
            manualController.handleDidFinishLaunching(isTesting: false, isDemoMode: false)
            #expect(openedOnManual == (mode.showsDockIcon ? 1 : 0))

            var openedOnLogin = 0
            let loginController = AppLifecycleController(defaults: defaults, launchedAtLogin: true) { _, _ in }
            loginController.openMainWindowAction = { _ in openedOnLogin += 1 }
            loginController.handleDidFinishLaunching(isTesting: false, isDemoMode: false)
            #expect(openedOnLogin == 0)
        }
    }

    @Test func closingMainWindowDoesNotTerminateDelegate() {
        let delegate = TetherAppDelegate()
        #expect(!delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp))
    }
}
