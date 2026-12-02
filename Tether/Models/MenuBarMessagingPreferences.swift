//
//  MenuBarMessagingPreferences.swift
//  Tether
//
//  Preferences and privacy redaction helpers for optional menu bar unread
//  indicators, recent unread previews, and inline quick replies.
//

import Foundation
import Observation

nonisolated public struct MenuBarMessagePreview: Equatable, Sendable {
    public let title: String
    public let snippet: String

    public init(title: String, snippet: String) {
        self.title = title
        self.snippet = snippet
    }
}

nonisolated public enum MenuBarMessagePreviewFormatter {
    public static func format(
        sender: String,
        snippet: String,
        unreadCount: Int,
        hidePreviews: Bool
    ) -> MenuBarMessagePreview {
        if hidePreviews {
            let count = max(1, unreadCount)
            return MenuBarMessagePreview(
                title: "New Message",
                snippet: count == 1 ? "1 unread message" : "\(count) unread messages"
            )
        }
        let cleanSender = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSnippet = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        return MenuBarMessagePreview(
            title: cleanSender.isEmpty ? "Message" : cleanSender,
            snippet: cleanSnippet.isEmpty ? "Attachment" : cleanSnippet
        )
    }

    public static func menuBarBadgeText(unreadCount: Int) -> String? {
        guard unreadCount > 0 else { return nil }
        return unreadCount > 99 ? "99+" : "\(unreadCount)"
    }
}

@MainActor
@Observable
public final class MenuBarMessagingPreferences {
    public static let shared = MenuBarMessagingPreferences()
    public static let showUnreadIndicatorKey = "tether_menubar_unread_indicator"
    public static let showRecentUnreadKey = "tether_menubar_recent_unread"
    public static let hidePreviewsKey = "tether_menubar_hide_previews"

    public var showMenuBarUnreadIndicator: Bool {
        didSet {
            guard oldValue != showMenuBarUnreadIndicator else { return }
            defaults.set(showMenuBarUnreadIndicator, forKey: Self.showUnreadIndicatorKey)
        }
    }

    public var showMenuBarRecentUnread: Bool {
        didSet {
            guard oldValue != showMenuBarRecentUnread else { return }
            defaults.set(showMenuBarRecentUnread, forKey: Self.showRecentUnreadKey)
        }
    }

    public var hideMenuBarMessagePreviews: Bool {
        didSet {
            guard oldValue != hideMenuBarMessagePreviews else { return }
            defaults.set(hideMenuBarMessagePreviews, forKey: Self.hidePreviewsKey)
        }
    }

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.showMenuBarUnreadIndicator = defaults.object(forKey: Self.showUnreadIndicatorKey) as? Bool ?? true
        self.showMenuBarRecentUnread = defaults.bool(forKey: Self.showRecentUnreadKey)
        self.hideMenuBarMessagePreviews = defaults.bool(forKey: Self.hidePreviewsKey)
    }
}
