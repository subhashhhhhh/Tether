//
//  SMSUnreadAndBadgeTests.swift
//  TetherTests
//
//  Tests for per-device SMS scoping, Android `_id` deduplication, read-state
//  reconciliation, Mac-local read watermarks, bounded hydration accuracy,
//  Google Messages notification deduplication, and Dock badge controller.
//

import Foundation
import Testing
@testable import Tether

@MainActor
@Suite(.serialized)
struct SMSUnreadAndBadgeTests {
    private func makeStore() throws -> (SMSReadStateStore, UserDefaults, String) {
        let suite = "TetherTests.SMSRead.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (SMSReadStateStore(defaults: defaults), defaults, suite)
    }

    private func makeSMSPacket(messages: [[String: Any]]) -> NetworkPacket {
        NetworkPacket(type: SMSPlugin.messagesType, body: ["messages": AnyCodable(messages)])
    }

    @Test func scopesConversationsStrictlyByDeviceId() throws {
        let (store, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let plugin = SMSPlugin(readStateStore: store)
        let pktA = makeSMSPacket(messages: [[
            "_id": 100, "thread_id": 1, "body": "From Phone A",
            "addresses": [["address": "+15550001111"]], "date": 1_700_000_001_000,
            "type": 1, "read": false
        ]])
        let pktB = makeSMSPacket(messages: [[
            "_id": 200, "thread_id": 1, "body": "From Phone B",
            "addresses": [["address": "+15550002222"]], "date": 1_700_000_002_000,
            "type": 1, "read": false
        ]])

        plugin.handleIncomingMessagesPacket(pktA, deviceId: "phone-a")
        plugin.handleIncomingMessagesPacket(pktB, deviceId: "phone-b")

        let convA = plugin.conversations(for: "phone-a")
        let convB = plugin.conversations(for: "phone-b")
        #expect(convA.count == 1)
        #expect(convB.count == 1)
        #expect(convA.first?.messages.first?.body == "From Phone A")
        #expect(convB.first?.messages.first?.body == "From Phone B")
    }

    @Test func deduplicatesByMessageIdReconcilesReadStateAndKeepsRepeatTexts() throws {
        let (store, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let plugin = SMSPlugin(readStateStore: store)
        let first = makeSMSPacket(messages: [
            [
                "_id": 10, "thread_id": 42, "body": "ok",
                "addresses": [["address": "+15551234567"]], "date": 1_700_000_001_000,
                "type": 1, "read": false
            ],
            [
                "_id": 11, "thread_id": 42, "body": "ok",
                "addresses": [["address": "+15551234567"]], "date": 1_700_000_001_500,
                "type": 1, "read": false
            ]
        ])
        plugin.handleIncomingMessagesPacket(first, deviceId: "pixel")
        let afterFirst = try #require(plugin.conversation(deviceId: "pixel", threadId: 42))
        // Genuine repeat texts with distinct Android `_id`s are both retained.
        #expect(afterFirst.messages.count == 2)
        #expect(afterFirst.unreadCount == 2)

        // Re-receiving `_id == 10` with `read: true` reconciles read status without duplicating.
        let update = makeSMSPacket(messages: [[
            "_id": 10, "thread_id": 42, "body": "ok",
            "addresses": [["address": "+15551234567"]], "date": 1_700_000_001_000,
            "type": 1, "read": true
        ]])
        plugin.handleIncomingMessagesPacket(update, deviceId: "pixel")
        let afterUpdate = try #require(plugin.conversation(deviceId: "pixel", threadId: 42))
        #expect(afterUpdate.messages.count == 2)
        #expect(afterUpdate.unreadCount == 1)
    }

    @Test func excludesOutgoingDraftsOutboxFailedAndQueuedMessagesFromUnread() {
        let now = Date()
        let thread = SMSConversation(
            deviceId: "pixel",
            threadId: 9,
            addresses: ["+15551234567"],
            messages: [
                SMSMessage(messageId: 1, body: "Incoming unread", addresses: ["+15551234567"], date: now, type: 1, threadId: 9, read: false),
                SMSMessage(messageId: 2, body: "Outgoing", addresses: ["+15551234567"], date: now, type: 2, threadId: 9, read: false),
                SMSMessage(messageId: 3, body: "Draft", addresses: ["+15551234567"], date: now, type: 3, threadId: 9, read: false),
                SMSMessage(messageId: 4, body: "Outbox", addresses: ["+15551234567"], date: now, type: 4, threadId: 9, read: false),
                SMSMessage(messageId: 5, body: "Failed", addresses: ["+15551234567"], date: now, type: 5, threadId: 9, read: false),
                SMSMessage(messageId: 6, body: "Queued", addresses: ["+15551234567"], date: now, type: 6, threadId: 9, read: false),
            ],
            hydrationState: .hydratedExhaustive
        )
        #expect(thread.unreadCount == 1)
    }

    @Test func persistedLocalReadWatermarkSurvivesRestartAndRetriggersOnNewMessage() throws {
        let (store1, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let t1: Int64 = 1_700_000_010_000
        let t2: Int64 = 1_700_000_020_000
        let msg1 = SMSMessage(
            messageId: 50, body: "First", addresses: ["+1555"],
            date: Date(timeIntervalSince1970: Double(t1) / 1000), timestampMs: t1,
            type: 1, threadId: 7, read: false
        )
        store1.markThreadRead(deviceId: "pixel", threadId: 7, messages: [msg1])

        // Simulated restart with a fresh SMSReadStateStore instance reading the same defaults.
        let store2 = SMSReadStateStore(defaults: defaults)
        #expect(store2.isLocallyRead(deviceId: "pixel", message: msg1))

        let msg2 = SMSMessage(
            messageId: 51, body: "Newer", addresses: ["+1555"],
            date: Date(timeIntervalSince1970: Double(t2) / 1000), timestampMs: t2,
            type: 1, threadId: 7, read: false
        )
        #expect(!store2.isLocallyRead(deviceId: "pixel", message: msg2))

        // Same timestamp but strictly higher `_id` also re-triggers unread.
        let sameMsHigherId = SMSMessage(
            messageId: 51, body: "Same ms", addresses: ["+1555"],
            date: Date(timeIntervalSince1970: Double(t1) / 1000), timestampMs: t1,
            type: 1, threadId: 7, read: false
        )
        #expect(!store2.isLocallyRead(deviceId: "pixel", message: sameMsHigherId))
    }

    @Test func boundedHydrationLimitsToTenUnreadThreadsAndTracksPartialVsCompleteAccuracy() throws {
        let (store, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let plugin = SMSPlugin(readStateStore: store)
        var rawSummaries: [[String: Any]] = []
        for idx in 1...12 {
            rawSummaries.append([
                "_id": idx,
                "thread_id": idx,
                "body": "Unread \(idx)",
                "addresses": [["address": "+1555000\(idx)"]],
                "date": 1_700_000_000_000 + Int64(idx * 1000),
                "type": 1,
                "read": false
            ])
        }

        var hydrationRequests: [(Int64, Int)] = []
        plugin.handleIncomingMessagesPacket(makeSMSPacket(messages: rawSummaries), deviceId: "pixel") { tid, limit in
            hydrationRequests.append((tid, limit))
        }

        #expect(hydrationRequests.count == SMSPlugin.maxAutoHydratedThreadsPerDevice)
        #expect(hydrationRequests.allSatisfy { $0.1 == SMSPlugin.autoHydrationMessageLimit })
        #expect(plugin.isAutoHydrationCapped(for: "pixel"))

        // Verify strict completeness rule on a single 20-message bounded batch:
        // Case A: 20 unread incoming messages returned (saturated) -> MUST stay .partial!
        let saturatedMessages = (1...20).map { i in
            SMSMessage(
                messageId: Int64(i), body: "M\(i)", addresses: ["+1555"],
                date: Date(timeIntervalSince1970: 1_700_000_000 + Double(i)),
                timestampMs: 1_700_000_000_000 + Int64(i * 1000),
                type: 1, threadId: 99, read: false
            )
        }
        let saturatedThread = SMSConversation(
            deviceId: "pixel", threadId: 99, addresses: ["+1555"],
            messages: saturatedMessages, hydrationState: .hydratedBounded(requested: 20, received: 20)
        )
        let saturatedSummary = UnreadMessagingCalculator.summarizeDevice(
            deviceId: "pixel", conversations: [saturatedThread], activeNotifications: [],
            contacts: ContactBook(), readStore: store, includeSMSNotificationFallback: false, autoHydrationCapped: false
        )
        #expect(saturatedSummary.smsUnreadCount == 20)
        #expect(saturatedSummary.accuracy == .partial)

        // Case B: Oldest message in 20-message batch is read=true -> bounded tail is proven exact (.complete).
        var boundedWithReadAnchor = saturatedMessages
        boundedWithReadAnchor[0].read = true
        let anchoredThread = SMSConversation(
            deviceId: "pixel", threadId: 99, addresses: ["+1555"],
            messages: boundedWithReadAnchor, hydrationState: .hydratedBounded(requested: 20, received: 20)
        )
        let anchoredSummary = UnreadMessagingCalculator.summarizeDevice(
            deviceId: "pixel", conversations: [anchoredThread], activeNotifications: [],
            contacts: ContactBook(), readStore: store, includeSMSNotificationFallback: false, autoHydrationCapped: false
        )
        #expect(anchoredSummary.smsUnreadCount == 19)
        #expect(anchoredSummary.accuracy == .complete)
    }

    @Test func deduplicatesGoogleMessagesNotificationAgainstSMSPacketAndFlagsFallbackAsPartial() throws {
        let (store, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }

        let now = Date()
        var contacts = ContactBook()
        contacts.set(Contact(name: "Alex Rivera", numbers: ["+15551234567"], photo: nil), for: "1")

        let thread = SMSConversation(
            deviceId: "pixel", threadId: 5, addresses: ["+15551234567"],
            messages: [
                SMSMessage(
                    messageId: 77, body: "On my way", addresses: ["+15551234567"],
                    date: now, type: 1, threadId: 5, read: false
                )
            ],
            hydrationState: .hydratedExhaustive
        )

        let duplicateNotif = PhoneNotification(
            id: "0|com.google.android.apps.messaging|42|null|101",
            deviceId: "pixel",
            appName: "Messages",
            title: "Alex Rivera",
            text: "On my way",
            date: now,
            replyId: "r1",
            isDismissable: true
        )
        let rcsOnlyNotif = PhoneNotification(
            id: "0|com.google.android.apps.messaging|43|null|101",
            deviceId: "pixel",
            appName: "Messages",
            title: "Sam Chen",
            text: "RCS message not in SMS DB",
            date: now,
            replyId: "r2",
            isDismissable: true
        )

        let offSummary = UnreadMessagingCalculator.summarizeDevice(
            deviceId: "pixel", conversations: [thread], activeNotifications: [duplicateNotif, rcsOnlyNotif],
            contacts: contacts, readStore: store, includeSMSNotificationFallback: false, autoHydrationCapped: false
        )
        #expect(offSummary.totalCount == 1)
        #expect(offSummary.accuracy == .complete)

        let onSummary = UnreadMessagingCalculator.summarizeDevice(
            deviceId: "pixel", conversations: [thread], activeNotifications: [duplicateNotif, rcsOnlyNotif],
            contacts: contacts, readStore: store, includeSMSNotificationFallback: true, autoHydrationCapped: false
        )
        // Duplicate SMS+notification counts once (1) + RCS-only fallback adds 1 = 2, and fallback makes accuracy .partial.
        #expect(onSummary.smsUnreadCount == 1)
        #expect(onSummary.notificationFallbackCount == 1)
        #expect(onSummary.totalCount == 2)
        #expect(onSummary.accuracy == .partial)
    }

    @Test func dockBadgeSumsMultipleDevicesClearsAtZeroAndAppliesDisconnectGrace() throws {
        let suite = "TetherTests.DockBadge.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var writtenLabels: [String?] = []
        let controller = DockBadgeController(defaults: defaults, graceDuration: 30.0, badgeWriter: { label in
            writtenLabels.append(label)
        })

        let d1 = DeviceUnreadSummary(deviceId: "pixel-1", smsUnreadCount: 2, accuracy: .complete)
        let d2 = DeviceUnreadSummary(deviceId: "pixel-2", smsUnreadCount: 3, accuracy: .complete)
        controller.update(connectedSummaries: ["pixel-1": d1, "pixel-2": d2])
        #expect(controller.summary.totalCount == 5)
        #expect(writtenLabels.last == Optional("5"))

        // Disconnecting pixel-2 keeps its 3 during the 30s grace period.
        controller.update(connectedSummaries: ["pixel-1": d1])
        #expect(controller.summary.totalCount == 5)
        #expect(writtenLabels.last == Optional("5"))

        // Once grace expires, count drops to 2.
        controller.expireGraceNowForTesting()
        #expect(controller.summary.totalCount == 2)
        #expect(writtenLabels.last == Optional("2"))

        // Disabling badge permission clears badge to nil.
        controller.isBadgeAuthorized = false
        #expect(writtenLabels.last == Optional<String>.none)

        // Re-enabling shows 2; clearing unread sets badge to nil.
        controller.isBadgeAuthorized = true
        #expect(writtenLabels.last == Optional("2"))
        controller.update(connectedSummaries: ["pixel-1": DeviceUnreadSummary(deviceId: "pixel-1", smsUnreadCount: 0, accuracy: .complete)])
        #expect(controller.summary.totalCount == 0)
        #expect(writtenLabels.last == Optional<String>.none)
    }
}
