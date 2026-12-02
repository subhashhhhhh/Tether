//
//  UnreadMessagingSummary.swift
//  Tether
//
//  Authoritative unread SMS/MMS computation separated from UI and Dock badge
//  rendering so both Tether and future companion surfaces share exact logic.
//

import Foundation

nonisolated public enum ThreadHydrationState: Equatable, Sendable {
    case summaryOnly
    case hydratedExhaustive
    case hydratedBounded(requested: Int, received: Int)
}

nonisolated public enum UnreadCountAccuracy: Equatable, Sendable {
    case complete
    case partial
}

nonisolated public struct DeviceUnreadSummary: Equatable, Sendable {
    public let deviceId: String
    public let smsUnreadCount: Int
    public let notificationFallbackCount: Int
    public let accuracy: UnreadCountAccuracy

    public var totalCount: Int {
        smsUnreadCount + notificationFallbackCount
    }

    public init(
        deviceId: String,
        smsUnreadCount: Int,
        notificationFallbackCount: Int = 0,
        accuracy: UnreadCountAccuracy
    ) {
        self.deviceId = deviceId
        self.smsUnreadCount = smsUnreadCount
        self.notificationFallbackCount = notificationFallbackCount
        self.accuracy = accuracy
    }
}

nonisolated public struct UnreadMessagingSummary: Equatable, Sendable {
    public let perDevice: [String: DeviceUnreadSummary]
    public let totalCount: Int
    public let accuracy: UnreadCountAccuracy

    public init(perDevice: [String: DeviceUnreadSummary]) {
        self.perDevice = perDevice
        self.totalCount = perDevice.values.reduce(0) { $0 + $1.totalCount }
        self.accuracy = perDevice.values.contains { $0.accuracy == .partial } ? .partial : .complete
    }

    public static let empty = UnreadMessagingSummary(perDevice: [:])
}

nonisolated enum UnreadMessagingCalculator {
    static func summarizeDevice(
        deviceId: String,
        conversations: [SMSConversation],
        activeNotifications: [PhoneNotification],
        contacts: ContactBook,
        readStore: SMSReadStateStore,
        includeSMSNotificationFallback: Bool,
        autoHydrationCapped: Bool
    ) -> DeviceUnreadSummary {
        var smsUnreadTotal = 0
        var isPartial = autoHydrationCapped

        for thread in conversations {
            let incoming = thread.messages.filter(\.isIncoming)
            let unreadInThread = incoming.filter {
                !$0.read && !readStore.isLocallyRead(deviceId: deviceId, message: $0)
            }.count
            smsUnreadTotal += unreadInThread

            if unreadInThread > 0 {
                switch thread.hydrationState {
                case .summaryOnly:
                    isPartial = true
                case .hydratedExhaustive:
                    break
                case .hydratedBounded(let requested, let received):
                    if received >= requested {
                        // A saturated bounded fetch only proves an exact unread count if
                        // an older already-read incoming message bounds the unread tail.
                        let sortedIncoming = incoming.sorted { lhs, rhs in
                            if lhs.timestampMs != rhs.timestampMs {
                                return lhs.timestampMs < rhs.timestampMs
                            }
                            return (lhs.messageId ?? Int64.min) < (rhs.messageId ?? Int64.min)
                        }
                        if let oldestIncoming = sortedIncoming.first,
                           !oldestIncoming.read,
                           !readStore.isLocallyRead(deviceId: deviceId, message: oldestIncoming) {
                            isPartial = true
                        }
                    }
                }
            }
        }

        var fallbackCount = 0
        if includeSMSNotificationFallback {
            let smsNotifications = activeNotifications.filter {
                SMSNotificationMatcher.isSMSApp(appName: $0.appName, notificationId: $0.id)
            }
            for notification in smsNotifications {
                if !isNotificationRepresentedInSMS(
                    notification,
                    conversations: conversations,
                    contacts: contacts
                ) {
                    fallbackCount += 1
                }
            }
            if fallbackCount > 0 {
                // Android groups/aggregates SMS/RCS banners, so fallback counts are estimates.
                isPartial = true
            }
        }

        return DeviceUnreadSummary(
            deviceId: deviceId,
            smsUnreadCount: smsUnreadTotal,
            notificationFallbackCount: fallbackCount,
            accuracy: isPartial ? .partial : .complete
        )
    }

    static func isNotificationRepresentedInSMS(
        _ notification: PhoneNotification,
        conversations: [SMSConversation],
        contacts: ContactBook
    ) -> Bool {
        let notifTitle = notification.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let notifText = notification.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let notifNumberKey = ContactBook.key(for: notifTitle)

        for thread in conversations {
            let senderMatches = threadSenderMatches(
                title: notifTitle,
                numberKey: notifNumberKey,
                thread: thread,
                contacts: contacts
            )
            guard senderMatches else { continue }

            let hasMatchingMessage = thread.messages.contains { message in
                guard message.isIncoming else { return false }
                let trimmedBody = message.body.trimmingCharacters(in: .whitespacesAndNewlines)
                let bodyMatches = !notifText.isEmpty && !trimmedBody.isEmpty && (
                    trimmedBody == notifText ||
                    notifText.contains(trimmedBody)
                )
                let withinTimeWindow = abs(message.date.timeIntervalSince(notification.date)) <= 120
                return bodyMatches || withinTimeWindow
            }
            if hasMatchingMessage {
                return true
            }
        }
        return false
    }

    private static func threadSenderMatches(
        title: String,
        numberKey: String?,
        thread: SMSConversation,
        contacts: ContactBook
    ) -> Bool {
        guard !title.isEmpty else { return false }
        for address in thread.addresses {
            if let numberKey, ContactBook.key(for: address) == numberKey {
                return true
            }
            if address.caseInsensitiveCompare(title) == .orderedSame {
                return true
            }
            if let contactName = contacts.contact(for: address)?.name,
               contactName.caseInsensitiveCompare(title) == .orderedSame {
                return true
            }
        }
        return false
    }
}
