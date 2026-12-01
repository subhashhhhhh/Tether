//
//  SMSReadStateStore.swift
//  Tether
//
//  Persists Mac-local per-device, per-thread read watermarks across
//  reconnects and app restarts. Stock KDE Connect Android does not expose
//  a remote mark-as-read API because Android restricts SMS database writes
//  to the default SMS app.
//

import Foundation

nonisolated public struct ThreadReadWatermark: Codable, Equatable, Sendable {
    public var lastReadTimestampMs: Int64
    public var lastReadMessageId: Int64?

    public init(lastReadTimestampMs: Int64, lastReadMessageId: Int64? = nil) {
        self.lastReadTimestampMs = lastReadTimestampMs
        self.lastReadMessageId = lastReadMessageId
    }
}

nonisolated public final class SMSReadStateStore: @unchecked Sendable {
    public static let shared = SMSReadStateStore()
    public static let userDefaultsKey = "tether_sms_local_read_watermarks"

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var watermarks: [String: [Int64: ThreadReadWatermark]] = [:]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.watermarks = Self.load(from: defaults)
    }

    public func watermark(deviceId: String, threadId: Int64) -> ThreadReadWatermark? {
        lock.withLock {
            watermarks[deviceId]?[threadId]
        }
    }

    public func allWatermarks() -> [String: [Int64: ThreadReadWatermark]] {
        lock.withLock { watermarks }
    }

    public func markThreadRead(deviceId: String, threadId: Int64, messages: [SMSMessage]) {
        guard let newest = messages.max(by: Self.isEarlier(_:_:)) else { return }
        markThreadRead(
            deviceId: deviceId,
            threadId: threadId,
            timestampMs: newest.timestampMs,
            messageId: newest.messageId
        )
    }

    public func markThreadRead(deviceId: String, threadId: Int64, timestampMs: Int64, messageId: Int64?) {
        lock.withLock {
            var deviceMap = watermarks[deviceId] ?? [:]
            if let existing = deviceMap[threadId] {
                if timestampMs < existing.lastReadTimestampMs {
                    return
                }
                if timestampMs == existing.lastReadTimestampMs {
                    let mergedId: Int64?
                    switch (existing.lastReadMessageId, messageId) {
                    case let (lhs?, rhs?):
                        mergedId = max(lhs, rhs)
                    case let (lhs?, nil):
                        mergedId = lhs
                    case let (nil, rhs?):
                        mergedId = rhs
                    case (nil, nil):
                        mergedId = nil
                    }
                    deviceMap[threadId] = ThreadReadWatermark(
                        lastReadTimestampMs: existing.lastReadTimestampMs,
                        lastReadMessageId: mergedId
                    )
                } else {
                    deviceMap[threadId] = ThreadReadWatermark(
                        lastReadTimestampMs: timestampMs,
                        lastReadMessageId: messageId
                    )
                }
            } else {
                deviceMap[threadId] = ThreadReadWatermark(
                    lastReadTimestampMs: timestampMs,
                    lastReadMessageId: messageId
                )
            }
            watermarks[deviceId] = deviceMap
            persistLocked()
        }
    }

    public func isLocallyRead(deviceId: String, message: SMSMessage) -> Bool {
        lock.withLock {
            guard let watermark = watermarks[deviceId]?[message.threadId] else {
                return false
            }
            return Self.message(message, isAtOrBefore: watermark)
        }
    }

    /// Prunes a local watermark only once exhaustive thread history confirms
    /// the phone itself now reports every incoming message in the thread read.
    public func reconcileRemoteMessages(
        deviceId: String,
        threadId: Int64,
        messages: [SMSMessage],
        isExhaustive: Bool
    ) {
        guard isExhaustive else { return }
        lock.withLock {
            guard let watermark = watermarks[deviceId]?[threadId] else { return }
            let hasUnreadAtOrBeforeWatermark = messages.contains { message in
                message.isIncoming && !message.read && Self.message(message, isAtOrBefore: watermark)
            }
            if !hasUnreadAtOrBeforeWatermark {
                watermarks[deviceId]?.removeValue(forKey: threadId)
                if watermarks[deviceId]?.isEmpty == true {
                    watermarks.removeValue(forKey: deviceId)
                }
                persistLocked()
            }
        }
    }

    public func removeDevice(_ deviceId: String) {
        lock.withLock {
            guard watermarks.removeValue(forKey: deviceId) != nil else { return }
            persistLocked()
        }
    }

    // MARK: - Helpers

    private static func message(_ message: SMSMessage, isAtOrBefore watermark: ThreadReadWatermark) -> Bool {
        if message.timestampMs < watermark.lastReadTimestampMs {
            return true
        }
        if message.timestampMs > watermark.lastReadTimestampMs {
            return false
        }
        if let msgId = message.messageId, let wmId = watermark.lastReadMessageId {
            return msgId <= wmId
        }
        return watermark.lastReadMessageId == nil
    }

    private static func isEarlier(_ lhs: SMSMessage, _ rhs: SMSMessage) -> Bool {
        if lhs.timestampMs != rhs.timestampMs {
            return lhs.timestampMs < rhs.timestampMs
        }
        return (lhs.messageId ?? Int64.min) < (rhs.messageId ?? Int64.min)
    }

    private func persistLocked() {
        let encodedPayload: [String: [String: ThreadReadWatermark]] = watermarks.mapValues { threadMap in
            Dictionary(uniqueKeysWithValues: threadMap.map { (String($0.key), $0.value) })
        }
        if let data = try? JSONEncoder().encode(encodedPayload) {
            defaults.set(data, forKey: Self.userDefaultsKey)
        }
    }

    private static func load(from defaults: UserDefaults) -> [String: [Int64: ThreadReadWatermark]] {
        guard let data = defaults.data(forKey: Self.userDefaultsKey),
              let raw = try? JSONDecoder().decode([String: [String: ThreadReadWatermark]].self, from: data) else {
            return [:]
        }
        var result: [String: [Int64: ThreadReadWatermark]] = [:]
        for (deviceId, threads) in raw {
            var threadMap: [Int64: ThreadReadWatermark] = [:]
            for (threadKey, watermark) in threads {
                if let threadId = Int64(threadKey) {
                    threadMap[threadId] = watermark
                }
            }
            if !threadMap.isEmpty {
                result[deviceId] = threadMap
            }
        }
        return result
    }
}
