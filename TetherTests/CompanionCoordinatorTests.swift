//
//  CompanionCoordinatorTests.swift
//  TetherTests
//
//  Tests backend snapshot projection, idempotent SMS send ledger,
//  Dock badge delegation when Tether Messages.app connects/quits,
//  and safe fallback to built-in MessagesPane when companion is missing.
//

import Foundation
import Testing
@testable import Tether

@MainActor
@Suite(.serialized)
struct CompanionCoordinatorTests {
    @Test func idempotencyLedgerPreventsDuplicateSubmissionsAndBoundsMemory() {
        var ledger = CompanionIdempotencyLedger(maxEntries: 3)
        let k1 = UUID()
        let k2 = UUID()
        let k3 = UUID()
        let k4 = UUID()

        let firstInsert = ledger.recordIfNew(k1)
        let duplicateInsert = ledger.recordIfNew(k1)
        let secondInsert = ledger.recordIfNew(k2)
        let thirdInsert = ledger.recordIfNew(k3)
        let stillRejected = ledger.recordIfNew(k1)
        let fourthInsert = ledger.recordIfNew(k4)
        let afterEviction = ledger.recordIfNew(k1)

        #expect(firstInsert)
        #expect(!duplicateInsert)
        #expect(secondInsert)
        #expect(thirdInsert)
        #expect(!stillRejected)
        #expect(fourthInsert)
        #expect(afterEviction)
    }

    @Test func dockBadgeControllerDelegatesWhilePreservingSummaryAndRestoresOnQuit() {
        let suite = "TetherTests.CompanionBadge.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var writtenLabels: [String?] = []
        let controller = DockBadgeController(
            defaults: defaults,
            graceDuration: 30,
            badgeWriter: { writtenLabels.append($0) }
        )

        let devSummary = DeviceUnreadSummary(deviceId: "pixel_11", smsUnreadCount: 4, accuracy: .complete)
        controller.update(connectedSummaries: ["pixel_11": devSummary])
        #expect(controller.summary.totalCount == 4)
        #expect(controller.renderedBadgeLabel == "4")

        // When companion connects, Tether.app clears its own Dock badge while preserving summary
        controller.isDelegatedToCompanion = true
        #expect(controller.summary.totalCount == 4)
        #expect(controller.renderedBadgeLabel == nil)
        #expect(writtenLabels.last == .some(nil))

        // When companion quits with Cmd+Q, Tether.app restores its badge if applicable
        controller.isDelegatedToCompanion = false
        #expect(controller.renderedBadgeLabel == "4")
        #expect(writtenLabels.last == Optional("4"))
    }

    @Test func companionLauncherDefaultsOffAndFallsBackWhenUnavailable() {
        let suite = "TetherTests.Launcher.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempBundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("TetherMissingCompanion-\(UUID().uuidString).app", isDirectory: true)
        let aliasURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("TetherAlias-\(UUID().uuidString).app")

        let launcher = CompanionAppLauncher(
            defaults: defaults,
            backendBundleURL: tempBundle,
            aliasURL: aliasURL
        )
        #expect(!launcher.useCompanionMessagesApp)
        #expect(!launcher.isCompanionAvailable)
        #expect(!launcher.openCompanionIfEnabled(command: .openMessages(deviceId: "dev1", threadId: nil)))

        launcher.useCompanionMessagesApp = true
        #expect(defaults.bool(forKey: CompanionAppLauncher.useCompanionKey))
        // Even when opted in, missing companion bundle falls back safely to built-in MessagesPane
        #expect(!launcher.openCompanionIfEnabled(command: .openMessages(deviceId: "dev1", threadId: 9)))

        let appModel = TetherAppModel(isMock: true)
        appModel.connectedDevices = [.mockConnectedPhone()]
        // Falls back to built-in route when companion app bundle isn't embedded yet
        let handled = appModel.routeOpenMessages(deviceId: "mock_phone", threadId: 9, launcher: launcher)
        #expect(!handled)
        #expect(appModel.pendingRoute?.section == .messages)
        #expect(appModel.pendingRoute?.threadId == 9)
    }

    @Test func companionRoutingUsesLaunchHandlerWhenEnabled() {
        let suite = "TetherTests.LauncherRoute.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var capturedCommand: CompanionNavigationCommand?
        let launcher = CompanionAppLauncher(
            defaults: defaults,
            launchHandler: { _, cmd in
                capturedCommand = cmd
                return true
            }
        )
        launcher.useCompanionMessagesApp = true

        let handled = launcher.openCompanionIfEnabled(command: .openNewMessage(deviceId: "pixel_11"))
        #expect(handled)
        #expect(capturedCommand == .openNewMessage(deviceId: "pixel_11"))
    }

    @Test func snapshotBuilderProjectsScopedConversationsAndReadWatermarks() {
        let now = Date()
        let phone = DeviceViewModel.mockConnectedPhone()
        phone.localReadWatermarks[101] = ThreadReadWatermark(
            lastReadTimestampMs: Int64((now.timeIntervalSince1970 * 1000.0).rounded()),
            lastReadMessageId: nil
        )
        let summary = UnreadMessagingSummary(perDevice: [
            phone.id: DeviceUnreadSummary(deviceId: phone.id, smsUnreadCount: 0, accuracy: .partial)
        ])

        let snapshot = CompanionSnapshotBuilder.build(
            devices: [phone, .mockOfflinePhone()],
            backendRunning: true,
            unreadSummary: summary,
            isBadgeAuthorized: true,
            includeSMSNotificationsFallback: false,
            simNamesJSON: "{}"
        )

        #expect(snapshot.backendRunning)
        #expect(snapshot.readStateIsLocal)
        // Offline devices omitted from connected device list
        #expect(snapshot.devices.count == 1)
        #expect(snapshot.devices.first?.id == phone.id)
        #expect(snapshot.unreadSummary.accuracyRaw == "partial")

        let projectedThread = snapshot.conversationsByDevice[phone.id]?.first { $0.threadId == 101 }
        #expect(projectedThread != nil)
        #expect(projectedThread?.unreadCount == 0)
        #expect(projectedThread?.messages.allSatisfy(\.read) == true)
    }
}
