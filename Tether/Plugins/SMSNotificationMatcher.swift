//
//  SMSNotificationMatcher.swift
//  Tether
//
//  Identifies Android SMS/Messages notifications via KDE Connect's
//  StatusBarNotification key (`userId|packageName|notificationId|tag|uid`).
//

import Foundation

nonisolated public enum SMSNotificationMatcher {
    public static let knownSMSPackages: Set<String> = [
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

    public static func packageName(fromNotificationId id: String) -> String? {
        let fields = id.split(separator: "|", omittingEmptySubsequences: false)
        if fields.count >= 5, Int(fields[0]) != nil, Int(fields[2]) != nil {
            let pkg = String(fields[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            return pkg.isEmpty ? nil : pkg
        }
        return nil
    }

    public static func isSMSApp(appName: String, notificationId: String) -> Bool {
        if let pkg = packageName(fromNotificationId: notificationId) {
            return knownSMSPackages.contains(pkg)
        }
        let normalizedName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return fallbackAppNames.contains(normalizedName)
    }
}
