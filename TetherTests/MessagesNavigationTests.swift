//
//  MessagesNavigationTests.swift
//  TetherTests
//
//  Tests for default landing sections, Messages-first mode, reusable
//  navigation intents/routes, Dock menu actions, and SMS notification matching.
//

import AppKit
import Foundation
import Testing
@testable import Tether

@MainActor
@Suite(.serialized)
struct MessagesNavigationTests {
    private func makePreferences() throws -> (AppNavigationPreferences, UserDefaults, String) {
        let suite = "TetherTests.Navigation.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (AppNavigationPreferences(defaults: defaults), defaults, suite)
    }

    @Test func resolvesAllLandingSectionsAndPersistsLastOpened() throws {
        let (prefs, defaults, suite) = try makePreferences()
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(prefs.resolveSection(forReopen: false) == .overview)

        prefs.defaultLandingSection = .messages
        #expect(prefs.resolveSection(forReopen: false) == .messages)

        prefs.defaultLandingSection = .notifications
        #expect(prefs.resolveSection(forReopen: true) == .notifications)

        prefs.recordOpenedSection(.files)
        prefs.defaultLandingSection = .lastOpened
        let reloaded = AppNavigationPreferences(defaults: defaults)
        #expect(reloaded.resolveSection(forReopen: false) == .files)

        // Messages-first mode overrides fresh/reopened landing pages to Messages
        // without clobbering the saved defaultLandingSection underneath.
        reloaded.messagesFirstMode = true
        #expect(reloaded.resolveSection(forReopen: false) == .messages)
        #expect(reloaded.resolveSection(forReopen: true) == .messages)
        reloaded.messagesFirstMode = false
        #expect(reloaded.resolveSection(forReopen: false) == .files)
    }

    @Test func recognizesSMSAppsAndRejectsNonSMSApps() {
        #expect(SMSNotificationMatcher.isSMSApp(appName: "Messages", notificationId: "0|com.google.android.apps.messaging|1|null|101"))
        #expect(SMSNotificationMatcher.isSMSApp(appName: "Localized", notificationId: "0|com.samsung.android.messaging|2|null|102"))
        #expect(SMSNotificationMatcher.isSMSApp(appName: "Messaging", notificationId: "0|com.android.messaging|3|null|103"))
        #expect(SMSNotificationMatcher.isSMSApp(appName: "Textra", notificationId: "0|com.textra|4|null|104"))
        #expect(SMSNotificationMatcher.isSMSApp(appName: "Messages", notificationId: "legacy-opaque-id"))

        #expect(!SMSNotificationMatcher.isSMSApp(appName: "WhatsApp", notificationId: "0|com.whatsapp|5|null|105"))
        #expect(!SMSNotificationMatcher.isSMSApp(appName: "Signal", notificationId: "0|org.thoughtcrime.securesms|6|null|106"))
        #expect(!SMSNotificationMatcher.isSMSApp(appName: "Gmail", notificationId: "0|com.google.android.gm|7|null|107"))
        #expect(!SMSNotificationMatcher.isSMSApp(appName: "Slack", notificationId: "legacy-slack"))
    }

    @Test func matchesSMSNotificationToThreadWithSafeFallback() {
        var contacts = ContactBook()
        contacts.set(Contact(name: "Alex Rivera", numbers: ["+1 555 234 5678"], photo: nil), for: "c1")
        contacts.set(Contact(name: "Chris Taylor", numbers: ["+1 555 111 0001"], photo: nil), for: "c2")
        contacts.set(Contact(name: "Chris Taylor", numbers: ["+1 555 222 0002"], photo: nil), for: "c3")

        let now = Date()
        let threads = [
            SMSConversation(
                deviceId: "pixel",
                threadId: 10,
                addresses: ["+15552345678"],
                messages: [SMSMessage(body: "See you at 5", addresses: ["+15552345678"], date: now, type: 1, threadId: 10, read: false)]
            ),
            SMSConversation(
                deviceId: "pixel",
                threadId: 20,
                addresses: ["+15551110001"],
                messages: [SMSMessage(body: "Dinner tonight?", addresses: ["+15551110001"], date: now, type: 1, threadId: 20, read: false)]
            ),
            SMSConversation(
                deviceId: "pixel",
                threadId: 30,
                addresses: ["+15552220002"],
                messages: [SMSMessage(body: "Sending the slides", addresses: ["+15552220002"], date: now, type: 1, threadId: 30, read: false)]
            ),
        ]

        // Normalized phone number match
        #expect(SMSNotificationMatcher.matchThreadId(title: "(555) 234-5678", text: "See you at 5", threads: threads, contacts: contacts) == 10)
        // Unique contact display name match
        #expect(SMSNotificationMatcher.matchThreadId(title: "Alex Rivera", text: "Anything", threads: threads, contacts: contacts) == 10)
        // Ambiguous contact name disambiguated by snippet
        #expect(SMSNotificationMatcher.matchThreadId(title: "Chris Taylor", text: "Sending the slides", threads: threads, contacts: contacts) == 30)
        // Ambiguous contact name without matching snippet safely falls back to nil
        #expect(SMSNotificationMatcher.matchThreadId(title: "Chris Taylor", text: "New unread message", threads: threads, contacts: contacts) == nil)
        // Unknown sender safely falls back to nil
        #expect(SMSNotificationMatcher.matchThreadId(title: "Unknown Sender", text: "Hello", threads: threads, contacts: contacts) == nil)
    }

    @Test func appModelEmitsRoutesAndBuildsDockMenu() {
        let model = TetherAppModel.mock()

        model.openMessages(deviceId: "mock_phone", threadId: 101)
        #expect(model.selectedDeviceId == "mock_phone")
        #expect(model.pendingRoute?.section == .messages)
        #expect(model.pendingRoute?.threadId == 101)
        #expect(model.pendingRoute?.startComposing == false)

        model.openNewMessage(deviceId: "mock_phone")
        #expect(model.pendingRoute?.section == .messages)
        #expect(model.pendingRoute?.startComposing == true)

        model.applyNavigationIntent(.openDashboard(deviceId: "mock_tablet", section: .files))
        #expect(model.selectedDeviceId == "mock_tablet")
        #expect(model.pendingRoute?.section == .files)

        let menu = model.buildDockMenu()
        let titles = menu.items.map(\.title)
        #expect(titles.contains("Open Messages"))
        #expect(titles.contains("New Message"))
        #expect(titles.contains("Open Dashboard"))
        #expect(titles.contains("Settings…"))
    }
}
