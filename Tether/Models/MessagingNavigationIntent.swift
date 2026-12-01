//
//  MessagingNavigationIntent.swift
//  Tether
//
//  Platform-neutral navigation intents and route payloads shared across
//  notifications, Dock menus, keyboard shortcuts, and companion surfaces.
//

import Foundation

nonisolated public enum DeviceSection: String, CaseIterable, Identifiable, Sendable {
    case overview, messages, notifications, files, commands

    public var id: Self { self }

    public var title: String {
        switch self {
        case .overview: "Overview"
        case .messages: "Messages"
        case .notifications: "Notifications"
        case .files: "Files"
        case .commands: "Commands"
        }
    }

    public var systemImage: String {
        switch self {
        case .overview: "iphone.gen3"
        case .messages: "message"
        case .notifications: "bell"
        case .files: "folder"
        case .commands: "terminal"
        }
    }
}

nonisolated public enum MessagingNavigationIntent: Equatable, Sendable {
    case openMessages(deviceId: String?, threadId: Int64?)
    case composeNewMessage(deviceId: String?)
    case openDashboard(deviceId: String?, section: DeviceSection)
}

nonisolated public struct MainWindowRoute: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let deviceId: String?
    public let section: DeviceSection
    public let threadId: Int64?
    public let startComposing: Bool

    public init(
        id: UUID = UUID(),
        deviceId: String?,
        section: DeviceSection,
        threadId: Int64? = nil,
        startComposing: Bool = false
    ) {
        self.id = id
        self.deviceId = deviceId
        self.section = section
        self.threadId = threadId
        self.startComposing = startComposing
    }
}
