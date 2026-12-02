//
//  MenuBarMessagingTests.swift
//  TetherTests
//
//  Tests for menu bar unread indicators, recent unread conversation ordering,
//  per-thread quick-reply drafts, and message preview privacy redaction.
//

import Foundation
import Testing
@testable import Tether

@MainActor
@Suite(.serialized)
struct MenuBarMessagingTests {
    private func makePreferences() throws -> (MenuBarMessagingPreferences, UserDefaults, String) {
        let suite = "TetherTests.MenuBarMessaging.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (MenuBarMessagingPreferences(defaults: defaults), defaults, suite)
    }

    @Test func persistsPreferencesWithPrivacySafeDefaults() throws {
        let (prefs, defaults, suite) = try makePreferences()
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(prefs.showMenuBarUnreadIndicator)
        #expect(!prefs.showMenuBarRecentUnread)
        #expect(!prefs.hideMenuBarMessagePreviews)

        prefs.showMenuBarUnreadIndicator = false
        prefs.showMenuBarRecentUnread = true
        prefs.hideMenuBarMessagePreviews = true

        let reloaded = MenuBarMessagingPreferences(defaults: defaults)
        #expect(!reloaded.showMenuBarUnreadIndicator)
        #expect(reloaded.showMenuBarRecentUnread)
        #expect(reloaded.hideMenuBarMessagePreviews)
    }

    @Test func masksSenderNamesAndSnippetsWhenPrivacyIsEnabled() {
        let hiddenSingle = MenuBarMessagePreviewFormatter.format(
            sender: "Alex Rivera",
            snippet: "Your verification code is 739104",
            unreadCount: 1,
            hidePreviews: true
        )
        #expect(hiddenSingle.title == "New Message")
        #expect(hiddenSingle.snippet == "1 unread message")
        #expect(!hiddenSingle.title.contains("Alex"))
        #expect(!hiddenSingle.snippet.contains("739104"))

        let hiddenPlural = MenuBarMessagePreviewFormatter.format(
            sender: "+1 555 234 5678",
            snippet: "Meet at 4?",
            unreadCount: 3,
            hidePreviews: true
        )
        #expect(hiddenPlural.title == "New Message")
        #expect(hiddenPlural.snippet == "3 unread messages")

        let visible = MenuBarMessagePreviewFormatter.format(
            sender: "Alex Rivera",
            snippet: "Are we still on for 4?",
            unreadCount: 1,
            hidePreviews: false
        )
        #expect(visible.title == "Alex Rivera")
        #expect(visible.snippet == "Are we still on for 4?")
    }

    @Test func formatsMenuBarBadgeCounts() {
        #expect(MenuBarMessagePreviewFormatter.menuBarBadgeText(unreadCount: 0) == nil)
        #expect(MenuBarMessagePreviewFormatter.menuBarBadgeText(unreadCount: 1) == "1")
        #expect(MenuBarMessagePreviewFormatter.menuBarBadgeText(unreadCount: 99) == "99")
        #expect(MenuBarMessagePreviewFormatter.menuBarBadgeText(unreadCount: 100) == "99+")
    }

    @Test func ordersRecentUnreadAcrossDevicesAndPreservesQuickReplyDrafts() {
        let now = Date()
        let phone1 = DeviceViewModel(
            id: "pixel-1",
            name: "Pixel 11",
            smsThreads: [
                SMSConversation(
                    deviceId: "pixel-1",
                    threadId: 11,
                    addresses: ["+15550001111"],
                    messages: [SMSMessage(messageId: 1, body: "Older", addresses: ["+15550001111"], date: now.addingTimeInterval(-300), type: 1, threadId: 11, read: false)]
                ),
                SMSConversation(
                    deviceId: "pixel-1",
                    threadId: 12,
                    addresses: ["+15550002222"],
                    messages: [SMSMessage(messageId: 2, body: "Read", addresses: ["+15550002222"], date: now.addingTimeInterval(-10), type: 1, threadId: 12, read: true)]
                ),
            ]
        )
        let phone2 = DeviceViewModel(
            id: "pixel-2",
            name: "Pixel Backup",
            smsThreads: [
                SMSConversation(
                    deviceId: "pixel-2",
                    threadId: 21,
                    addresses: ["+15550003333"],
                    messages: [SMSMessage(messageId: 3, body: "Newest", addresses: ["+15550003333"], date: now.addingTimeInterval(-60), type: 1, threadId: 21, read: false)]
                )
            ]
        )

        var sentPayloads: [(addresses: [String], message: String, threadId: Int64?)] = []
        phone2.onSendSMS = { addresses, message, threadId, _ in
            sentPayloads.append((addresses, message, threadId))
        }

        let appModel = TetherAppModel(isMock: true)
        appModel.connectedDevices = [phone1, phone2]

        let previews = appModel.recentUnreadConversations(limit: 4)
        #expect(previews.count == 2)
        #expect(previews[0].device.id == "pixel-2")
        #expect(previews[0].thread.threadId == 21)
        #expect(previews[1].device.id == "pixel-1")
        #expect(previews[1].thread.threadId == 11)

        // Drafts persist independently per device + thread and clear when sent.
        appModel.setQuickReplyDraft("On my way", deviceId: "pixel-2", threadId: 21)
        appModel.setQuickReplyDraft("Call later", deviceId: "pixel-1", threadId: 11)
        #expect(appModel.quickReplyDraft(deviceId: "pixel-2", threadId: 21) == "On my way")
        #expect(appModel.quickReplyDraft(deviceId: "pixel-1", threadId: 11) == "Call later")

        let sent = appModel.sendQuickReply(deviceId: "pixel-2", threadId: 21)
        #expect(sent)
        #expect(sentPayloads.count == 1)
        #expect(sentPayloads[0].message == "On my way")
        #expect(sentPayloads[0].threadId == 21)
        #expect(appModel.quickReplyDraft(deviceId: "pixel-2", threadId: 21).isEmpty)
        #expect(appModel.quickReplyDraft(deviceId: "pixel-1", threadId: 11) == "Call later")
        #expect(phone2.unreadCount(for: phone2.smsThreads[0]) == 0)
    }
}
