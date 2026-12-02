//
//  DockBadgeController.swift
//  Tether
//
//  Renders authoritative unread messaging totals to NSDockTile.badgeLabel,
//  maintains a brief disconnect grace period across sleep/Wi-Fi roams, and
//  respects macOS notification badge permissions.
//

import AppKit
import Foundation
import Observation

@MainActor
@Observable
public final class DockBadgeController {
    public static let shared = DockBadgeController()
    public static let includeSMSNotificationsKey = "tether_badge_include_sms_notifications"

    public private(set) var summary: UnreadMessagingSummary = .empty
    public private(set) var renderedBadgeLabel: String?

    public var includeSMSNotificationsFallback: Bool {
        didSet {
            guard oldValue != includeSMSNotificationsFallback else { return }
            defaults.set(includeSMSNotificationsFallback, forKey: Self.includeSMSNotificationsKey)
            onPreferenceChange?()
        }
    }

    public var isBadgeAuthorized: Bool = true {
        didSet {
            guard oldValue != isBadgeAuthorized else { return }
            recomputeAndRender()
        }
    }

    /// True while an authenticated Tether Messages.app companion renders the primary Dock badge.
    public var isDelegatedToCompanion: Bool = false {
        didSet {
            guard oldValue != isDelegatedToCompanion else { return }
            recomputeAndRender()
        }
    }

    @ObservationIgnored public var onPreferenceChange: (() -> Void)?
    @ObservationIgnored public var onSummaryChange: (() -> Void)?

    @ObservationIgnored private var connectedSummaries: [String: DeviceUnreadSummary] = [:]
    @ObservationIgnored private var previouslyConnectedDeviceIds = Set<String>()
    @ObservationIgnored private var graceEntries: [String: GraceEntry] = [:]
    @ObservationIgnored private var graceTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let graceDuration: TimeInterval
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let nowProvider: @Sendable () -> Date
    @ObservationIgnored private let badgeWriter: @MainActor (String?) -> Void

    private struct GraceEntry {
        let summary: DeviceUnreadSummary
        let expiresAt: Date
    }

    public init(
        defaults: UserDefaults = .standard,
        graceDuration: TimeInterval = 30.0,
        nowProvider: @escaping @Sendable () -> Date = Date.init,
        badgeWriter: (@MainActor (String?) -> Void)? = nil
    ) {
        self.defaults = defaults
        self.graceDuration = graceDuration
        self.nowProvider = nowProvider
        self.includeSMSNotificationsFallback = defaults.bool(forKey: Self.includeSMSNotificationsKey)
        self.badgeWriter = badgeWriter ?? { label in
            let app: NSApplication? = NSApp
            app?.dockTile.badgeLabel = label
        }
    }

    public func reapplyRenderedBadge() {
        recomputeAndRender()
    }

    public func update(connectedSummaries newConnected: [String: DeviceUnreadSummary]) {
        let now = nowProvider()
        let newIds = Set(newConnected.keys)

        // Devices that reconnected leave grace immediately.
        for deviceId in newIds {
            graceEntries.removeValue(forKey: deviceId)
            graceTasks[deviceId]?.cancel()
            graceTasks.removeValue(forKey: deviceId)
        }

        // Devices that just disconnected enter a brief grace window if they had unread items.
        let droppedIds = previouslyConnectedDeviceIds.subtracting(newIds)
        for deviceId in droppedIds {
            if let last = connectedSummaries[deviceId], last.totalCount > 0, graceDuration > 0 {
                let expiresAt = now.addingTimeInterval(graceDuration)
                graceEntries[deviceId] = GraceEntry(summary: last, expiresAt: expiresAt)
                scheduleGraceExpiration(for: deviceId, duration: graceDuration)
            }
        }

        connectedSummaries = newConnected
        previouslyConnectedDeviceIds = newIds
        pruneExpiredGraceEntries(now: now)
        recomputeAndRender()
    }

    public func removeDevice(_ deviceId: String) {
        connectedSummaries.removeValue(forKey: deviceId)
        previouslyConnectedDeviceIds.remove(deviceId)
        graceEntries.removeValue(forKey: deviceId)
        graceTasks[deviceId]?.cancel()
        graceTasks.removeValue(forKey: deviceId)
        recomputeAndRender()
    }

    public func expireGraceNowForTesting(now: Date? = nil) {
        pruneExpiredGraceEntries(now: now ?? nowProvider().addingTimeInterval(graceDuration + 1))
        recomputeAndRender()
    }

    private func scheduleGraceExpiration(for deviceId: String, duration: TimeInterval) {
        graceTasks[deviceId]?.cancel()
        graceTasks[deviceId] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled, let self else { return }
            self.graceEntries.removeValue(forKey: deviceId)
            self.graceTasks.removeValue(forKey: deviceId)
            self.recomputeAndRender()
        }
    }

    private func pruneExpiredGraceEntries(now: Date) {
        for (deviceId, entry) in graceEntries where entry.expiresAt <= now {
            graceEntries.removeValue(forKey: deviceId)
            graceTasks[deviceId]?.cancel()
            graceTasks.removeValue(forKey: deviceId)
        }
    }

    private func recomputeAndRender() {
        var combined = connectedSummaries
        for (deviceId, entry) in graceEntries where combined[deviceId] == nil {
            combined[deviceId] = entry.summary
        }
        summary = UnreadMessagingSummary(perDevice: combined)
        let label = (isBadgeAuthorized && !isDelegatedToCompanion && summary.totalCount > 0)
            ? "\(summary.totalCount)"
            : nil
        renderedBadgeLabel = label
        badgeWriter(label)
        onSummaryChange?()
    }
}
