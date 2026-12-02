//
//  AppNavigationPreferences.swift
//  Tether
//
//  Persists default landing page, Messages-first mode, and last-opened
//  section preferences for main-window presentation and Dock clicks.
//

import Foundation
import Observation

nonisolated public enum DefaultLandingSection: String, CaseIterable, Identifiable, Sendable {
    case overview = "overview"
    case messages = "messages"
    case notifications = "notifications"
    case lastOpened = "last_opened"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .overview: "Overview"
        case .messages: "Messages"
        case .notifications: "Notifications"
        case .lastOpened: "Last opened section"
        }
    }
}

@MainActor
@Observable
public final class AppNavigationPreferences {
    public static let shared = AppNavigationPreferences()
    public static let landingSectionKey = "tether_default_landing_section"
    public static let messagesFirstKey = "tether_messages_first_mode"
    public static let lastOpenedSectionKey = "tether_last_opened_section"

    public var defaultLandingSection: DefaultLandingSection {
        didSet {
            guard oldValue != defaultLandingSection else { return }
            defaults.set(defaultLandingSection.rawValue, forKey: Self.landingSectionKey)
        }
    }

    public var messagesFirstMode: Bool {
        didSet {
            guard oldValue != messagesFirstMode else { return }
            defaults.set(messagesFirstMode, forKey: Self.messagesFirstKey)
        }
    }

    public var lastOpenedSection: DeviceSection {
        didSet {
            guard oldValue != lastOpenedSection else { return }
            defaults.set(lastOpenedSection.rawValue, forKey: Self.lastOpenedSectionKey)
        }
    }

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.defaultLandingSection = defaults.string(forKey: Self.landingSectionKey)
            .flatMap(DefaultLandingSection.init(rawValue:)) ?? .overview
        self.messagesFirstMode = defaults.bool(forKey: Self.messagesFirstKey)
        self.lastOpenedSection = defaults.string(forKey: Self.lastOpenedSectionKey)
            .flatMap(DeviceSection.init(rawValue:)) ?? .overview
    }

    /// Resolves which section a freshly opened or reopened closed window shows.
    /// An already-visible window keeps its active section when brought forward.
    public func resolveSection(forReopen: Bool) -> DeviceSection {
        if messagesFirstMode {
            return .messages
        }
        switch defaultLandingSection {
        case .overview:
            return .overview
        case .messages:
            return .messages
        case .notifications:
            return .notifications
        case .lastOpened:
            return lastOpenedSection
        }
    }

    public func recordOpenedSection(_ section: DeviceSection) {
        lastOpenedSection = section
    }
}
