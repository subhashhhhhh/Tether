//
//  SMSConversation.swift
//  Tether
//
//  Data model representing an SMS conversation thread.
//

import Foundation

nonisolated public struct SMSConversation: Identifiable, Sendable, Equatable {
    public var id: Int64 { threadId }
    public var deviceId: String
    public let threadId: Int64
    public var addresses: [String]
    public var messages: [SMSMessage]
    public var hydrationState: ThreadHydrationState

    public init(
        deviceId: String = "",
        threadId: Int64,
        addresses: [String] = [],
        messages: [SMSMessage] = [],
        hydrationState: ThreadHydrationState = .summaryOnly
    ) {
        self.deviceId = deviceId
        self.threadId = threadId
        self.addresses = addresses
        self.messages = messages
        self.hydrationState = hydrationState
    }

    public var lastMessage: SMSMessage? {
        messages.last
    }

    public var title: String {
        if !addresses.isEmpty {
            return addresses.joined(separator: ", ")
        }
        return "Conversation \(threadId)"
    }

    public var snippet: String {
        lastMessage?.body ?? ""
    }

    public var unreadCount: Int {
        messages.filter { $0.isIncoming && !$0.read }.count
    }

    public func unreadCount(excludingLocallyRead isLocallyRead: (SMSMessage) -> Bool) -> Int {
        messages.filter { $0.isIncoming && !$0.read && !isLocallyRead($0) }.count
    }

    public var lastDate: Date {
        lastMessage?.date ?? Date.distantPast
    }
}
