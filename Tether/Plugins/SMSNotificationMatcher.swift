//
//  SMSNotificationMatcher.swift
//  Tether
//
//  Identifies Android SMS/Messages notifications via KDE Connect's
//  StatusBarNotification key (`userId|packageName|notificationId|tag|uid`)
//  and safely resolves matching local SMS threads when clicked.
//

import Foundation

nonisolated enum SMSNotificationMatcher {
    static let knownSMSPackages: Set<String> = [
        "com.google.android.apps.messaging",
        "com.samsung.android.messaging",
        "com.android.messaging",
        "com.android.mms",
        "com.textra",
        "com.moez.QKSMS",
        "dev.octoshrimpy.quik",
        "com.verizon.messaging.vzmsgs",
    ]

    private static let fallbackAppNames: Set<String> = [
        "messages",
        "google messages",
        "samsung messages",
        "messaging",
    ]

    static func packageName(fromNotificationId id: String) -> String? {
        let fields = id.split(separator: "|", omittingEmptySubsequences: false)
        if fields.count >= 5, Int(fields[0]) != nil, Int(fields[2]) != nil {
            let pkg = String(fields[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            return pkg.isEmpty ? nil : pkg
        }
        return nil
    }

    static func isSMSApp(appName: String, notificationId: String) -> Bool {
        if let pkg = packageName(fromNotificationId: notificationId) {
            return knownSMSPackages.contains(pkg)
        }
        let normalizedName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return fallbackAppNames.contains(normalizedName)
    }

    /// Resolves a clicked SMS notification to a specific thread ID on that device,
    /// returning `nil` whenever matching is ambiguous or unavailable so callers
    /// can safely fall back to the device's Messages list.
    static func matchThreadId(
        title: String,
        text: String,
        threads: [SMSConversation],
        contacts: ContactBook
    ) -> Int64? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !threads.isEmpty else { return nil }

        if let phoneKey = ContactBook.key(for: trimmedTitle) {
            let phoneMatches = threads.filter { thread in
                thread.addresses.count == 1 && ContactBook.key(for: thread.addresses[0]) == phoneKey
            }
            if phoneMatches.count == 1 {
                return phoneMatches[0].threadId
            }
            if phoneMatches.count > 1,
               let resolved = narrowBySnippet(trimmedText, candidates: phoneMatches) {
                return resolved
            }
        }

        let titleMatches = threads.filter { thread in
            let displayTitle = resolvedTitle(for: thread, contacts: contacts)
            if displayTitle.caseInsensitiveCompare(trimmedTitle) == .orderedSame {
                return true
            }
            if thread.addresses.count == 1 {
                let rawAddress = thread.addresses[0].trimmingCharacters(in: .whitespacesAndNewlines)
                if rawAddress.caseInsensitiveCompare(trimmedTitle) == .orderedSame {
                    return true
                }
                if let contactName = contacts.contact(for: rawAddress)?.name,
                   contactName.caseInsensitiveCompare(trimmedTitle) == .orderedSame {
                    return true
                }
            }
            return false
        }

        if titleMatches.count == 1 {
            return titleMatches[0].threadId
        }
        if titleMatches.count > 1,
           let resolved = narrowBySnippet(trimmedText, candidates: titleMatches) {
            return resolved
        }

        return nil
    }

    private static func resolvedTitle(for thread: SMSConversation, contacts: ContactBook) -> String {
        guard !thread.addresses.isEmpty else { return thread.title }
        return thread.addresses.map { contacts.contact(for: $0)?.name ?? $0 }.joined(separator: ", ")
    }

    private static func narrowBySnippet(_ text: String, candidates: [SMSConversation]) -> Int64? {
        guard !text.isEmpty else { return nil }
        let matched = candidates.filter { thread in
            thread.messages.contains { message in
                let body = message.body.trimmingCharacters(in: .whitespacesAndNewlines)
                return !body.isEmpty && (body == text || text.contains(body) || body.contains(text))
            }
        }
        return matched.count == 1 ? matched[0].threadId : nil
    }
}
