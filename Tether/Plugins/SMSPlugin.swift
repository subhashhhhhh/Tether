//
//  SMSPlugin.swift
//  Tether
//
//  Plugin for viewing and replying to SMS conversations from macOS,
//  scoped per device with Android `_id` reconciliation, Mac-local read
//  tracking, and bounded unread-thread hydration.
//

import Foundation
import Combine

@MainActor
public final class SMSPlugin: ObservableObject, TetherPlugin, @unchecked Sendable {
    public static let messagesType = "kdeconnect.sms.messages"
    public static let attachmentFileType = "kdeconnect.sms.attachment_file"
    public static let requestType = "kdeconnect.sms.request"
    public static let requestConversationsType = "kdeconnect.sms.request_conversations"
    public static let requestConversationType = "kdeconnect.sms.request_conversation"
    public static let requestAttachmentType = "kdeconnect.sms.request_attachment"

    public static let maxAutoHydratedThreadsPerDevice = 10
    public static let autoHydrationMessageLimit = 20

    public var supportedPacketTypes: [String] {
        [Self.messagesType, Self.attachmentFileType]
    }

    @Published public private(set) var conversationsByDevice: [String: [Int64: SMSConversation]] = [:]
    @Published public private(set) var activeThreadIdByDevice: [String: Int64] = [:]
    @Published public private(set) var autoHydrationCappedDevices: Set<String> = []
    @Published public private(set) var localReadRevision: Int = 0

    public let readStateStore: SMSReadStateStore

    private var pendingHydrationRequests: [String: [Int64: Int]] = [:]
    private var pendingEarlierRequests: [String: [Int64: Int]] = [:]
    private var autoHydratedThreads: [String: Set<Int64>] = [:]

    public init(readStateStore: SMSReadStateStore = .shared) {
        self.readStateStore = readStateStore
    }

    public func conversations(for deviceId: String) -> [SMSConversation] {
        (conversationsByDevice[deviceId] ?? [:]).values.sorted { $0.lastDate > $1.lastDate }
    }

    public func conversation(deviceId: String, threadId: Int64) -> SMSConversation? {
        conversationsByDevice[deviceId]?[threadId]
    }

    public func isAutoHydrationCapped(for deviceId: String) -> Bool {
        autoHydrationCappedDevices.contains(deviceId)
    }

    public func onConnected(connection: DeviceConnection) {
        if let deviceId = connection.peerDeviceInfo?.deviceId {
            autoHydratedThreads[deviceId] = []
            pendingHydrationRequests[deviceId] = [:]
            pendingEarlierRequests[deviceId] = [:]
            autoHydrationCappedDevices.remove(deviceId)
        }
        requestAllConversations(connection: connection)
    }

    public func onDisconnected(connection: DeviceConnection) {}

    public func removeDevice(deviceId: String) {
        conversationsByDevice.removeValue(forKey: deviceId)
        activeThreadIdByDevice.removeValue(forKey: deviceId)
        pendingHydrationRequests.removeValue(forKey: deviceId)
        pendingEarlierRequests.removeValue(forKey: deviceId)
        autoHydratedThreads.removeValue(forKey: deviceId)
        autoHydrationCappedDevices.remove(deviceId)
        readStateStore.removeDevice(deviceId)
    }

    public func handlePacket(connection: DeviceConnection, packet: NetworkPacket) {
        guard packet.type == Self.messagesType,
              let deviceId = connection.peerDeviceInfo?.deviceId else { return }
        handleIncomingMessagesPacket(packet, deviceId: deviceId) { [weak self] threadId, limit in
            self?.requestConversation(
                threadId: threadId,
                rangeStartTimestamp: -1,
                numberToRequest: limit,
                connection: connection
            )
        }
    }

    public func handlePayload(connection: DeviceConnection, packet: NetworkPacket, fileURL payloadURL: URL) {
        guard packet.type == Self.attachmentFileType,
              let deviceId = connection.peerDeviceInfo?.deviceId else { return }

        // `filename` is the attachment's identifier on the phone; sanitize before writing.
        let filename = packet.string(for: "filename") ?? "attachment"
        let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let attachmentDir = cachesDir.appendingPathComponent("TetherAttachments", isDirectory: true)

        try? FileManager.default.createDirectory(at: attachmentDir, withIntermediateDirectories: true)
        let fileURL = attachmentDir.appendingPathComponent(SafeFilename.sanitize(filename, fallback: "attachment"))

        do {
            try? FileManager.default.removeItem(at: fileURL)
            try FileManager.default.moveItem(at: payloadURL, to: fileURL)
            TetherLog("[SMSPlugin] Saved SMS attachment for device \(deviceId)")

            let rawThreadId = packet.int64(for: "thread_id")
            let targetThreadId = rawThreadId != 0 ? rawThreadId : nil
            if let threadId = targetThreadId,
               var conversation = conversationsByDevice[deviceId]?[threadId] {
                for msgIndex in conversation.messages.indices {
                    for attIndex in conversation.messages[msgIndex].attachments.indices {
                        if conversation.messages[msgIndex].attachments[attIndex].uniqueIdentifier == filename {
                            conversation.messages[msgIndex].attachments[attIndex].localURL = fileURL
                        }
                    }
                }
                conversationsByDevice[deviceId, default: [:]][threadId] = conversation
            }
        } catch {
            TetherLog("[SMSPlugin] Failed to save attachment: \(error.localizedDescription)")
        }
    }

    // MARK: - Actions

    public func requestAllConversations(connection: DeviceConnection) {
        if let deviceId = connection.peerDeviceInfo?.deviceId {
            autoHydratedThreads[deviceId] = []
            autoHydrationCappedDevices.remove(deviceId)
        }
        let packet = NetworkPacket(type: Self.requestConversationsType)
        connection.send(packet: packet)
        TetherLog("[SMSPlugin] Requested all SMS conversations")
    }

    public func requestConversation(
        threadId: Int64,
        rangeStartTimestamp: Int64 = -1,
        numberToRequest: Int = 50,
        connection: DeviceConnection
    ) {
        if let deviceId = connection.peerDeviceInfo?.deviceId {
            if rangeStartTimestamp < 0 {
                pendingHydrationRequests[deviceId, default: [:]][threadId] = numberToRequest
            } else {
                pendingEarlierRequests[deviceId, default: [:]][threadId] = numberToRequest
            }
        }
        let packet = NetworkPacket(
            type: Self.requestConversationType,
            body: [
                "threadID": AnyCodable(threadId),
                "rangeStartTimestamp": AnyCodable(rangeStartTimestamp),
                "numberToRequest": AnyCodable(numberToRequest)
            ]
        )
        connection.send(packet: packet)
        TetherLog("[SMSPlugin] Requested conversation \(threadId)")
    }

    public func requestEarlierMessages(threadId: Int64, connection: DeviceConnection) {
        guard let deviceId = connection.peerDeviceInfo?.deviceId else { return }
        let loaded = conversationsByDevice[deviceId]?[threadId]?.messages ?? []
        guard let oldest = loaded.first else {
            requestConversation(threadId: threadId, connection: connection)
            return
        }
        requestConversation(
            threadId: threadId,
            rangeStartTimestamp: oldest.timestampMs,
            numberToRequest: max(50, loaded.count),
            connection: connection
        )
    }

    public func requestAttachment(partId: Int64, uniqueIdentifier: String, connection: DeviceConnection) {
        let packet = NetworkPacket(
            type: Self.requestAttachmentType,
            body: [
                "part_id": AnyCodable(partId),
                "unique_identifier": AnyCodable(uniqueIdentifier)
            ]
        )
        connection.send(packet: packet)
    }

    /// Sends from SIM `subId` when given, else the one the conversation uses.
    public func sendSMS(
        text: String,
        to addresses: [String],
        threadId: Int64? = nil,
        subId: Int64? = nil,
        connection: DeviceConnection
    ) {
        guard !text.isEmpty, !addresses.isEmpty else { return }

        let deviceId = connection.peerDeviceInfo?.deviceId
        let addressList = addresses.map { ["address": AnyCodable($0)] }
        var body: [String: AnyCodable] = [
            "version": AnyCodable(2),
            "addresses": AnyCodable(addressList),
            "messageBody": AnyCodable(text)
        ]

        let activeSIMs = deviceId
            .flatMap { TetherService.shared.connectivityReportPlugin.subscriptions[$0] }
            .map { Set($0.keys) } ?? []
        let conversationSubId: Int64? = threadId.flatMap { tid in
            guard let deviceId else { return nil }
            return conversationsByDevice[deviceId]?[tid]?.messages.last(where: { $0.subId != nil })?.subId
        }
        let chosenSubId = (subId ?? conversationSubId).flatMap { activeSIMs.count > 1 && activeSIMs.contains($0) ? $0 : nil }
        if let chosenSubId {
            body["subID"] = AnyCodable(chosenSubId)
        }

        let packet = NetworkPacket(type: Self.requestType, body: body)
        connection.send(packet: packet)
        TetherLog("[SMSPlugin] Dispatched SMS to \(addresses.count) recipient(s), SIM \(chosenSubId.map(String.init) ?? "default")")

        if let deviceId, let targetThreadId = threadId {
            let now = Date()
            let optimisticMessage = SMSMessage(
                id: UUID(),
                messageId: nil,
                event: 1,
                body: text,
                addresses: addresses,
                date: now,
                timestampMs: Int64((now.timeIntervalSince1970 * 1000.0).rounded()),
                type: 2,
                threadId: targetThreadId,
                read: true,
                subId: chosenSubId
            )
            var conv = conversationsByDevice[deviceId]?[targetThreadId]
                ?? SMSConversation(deviceId: deviceId, threadId: targetThreadId, addresses: addresses)
            conv.messages.append(optimisticMessage)
            conv.messages.sort(by: Self.chronologicalOrder)
            conversationsByDevice[deviceId, default: [:]][targetThreadId] = conv
        }
    }

    public func setActiveThread(_ threadId: Int64?, for deviceId: String) {
        activeThreadIdByDevice[deviceId] = threadId
    }

    /// Marks `threadId` read locally on this Mac without claiming remote Android read sync.
    public func markThreadReadLocally(deviceId: String, threadId: Int64) {
        guard let conversation = conversationsByDevice[deviceId]?[threadId],
              !conversation.messages.isEmpty else { return }
        readStateStore.markThreadRead(deviceId: deviceId, threadId: threadId, messages: conversation.messages)
        localReadRevision &+= 1
    }

    // MARK: - Internal Message Processing

    public func handleIncomingMessagesPacket(
        _ packet: NetworkPacket,
        deviceId: String,
        requestHydration: ((Int64, Int) -> Void)? = nil
    ) {
        let rawMessages = packet.objectArray(for: "messages")
        guard !rawMessages.isEmpty else { return }

        var parsedMessages: [SMSMessage] = []
        for raw in rawMessages {
            if let msg = SMSMessage.from(dictionary: raw) {
                parsedMessages.append(msg)
            }
        }
        guard !parsedMessages.isEmpty else { return }

        let grouped = Dictionary(grouping: parsedMessages, by: \.threadId)
        var deviceConversations = conversationsByDevice[deviceId] ?? [:]

        for (threadId, threadMessages) in grouped {
            var conversation = deviceConversations[threadId]
                ?? SMSConversation(deviceId: deviceId, threadId: threadId, addresses: threadMessages.first?.addresses ?? [])

            if conversation.deviceId.isEmpty {
                conversation.deviceId = deviceId
            }
            if conversation.addresses.isEmpty, let nonEmptyAddresses = threadMessages.first(where: { !$0.addresses.isEmpty })?.addresses {
                conversation.addresses = nonEmptyAddresses
            }

            for incoming in threadMessages {
                mergeMessage(incoming, into: &conversation)
            }

            conversation.messages.sort(by: Self.chronologicalOrder)

            if grouped.count == 1,
               let requested = pendingHydrationRequests[deviceId]?.removeValue(forKey: threadId) {
                if threadMessages.count < requested {
                    conversation.hydrationState = .hydratedExhaustive
                } else if conversation.hydrationState != .hydratedExhaustive {
                    conversation.hydrationState = .hydratedBounded(requested: requested, received: threadMessages.count)
                }
            } else if grouped.count == 1,
                      let earlierRequested = pendingEarlierRequests[deviceId]?.removeValue(forKey: threadId),
                      threadMessages.count < earlierRequested {
                conversation.hydrationState = .hydratedExhaustive
            }

            readStateStore.reconcileRemoteMessages(
                deviceId: deviceId,
                threadId: threadId,
                messages: conversation.messages,
                isExhaustive: conversation.hydrationState == .hydratedExhaustive
            )

            deviceConversations[threadId] = conversation
        }

        conversationsByDevice[deviceId] = deviceConversations
        TetherLog("[SMSPlugin] Processed \(parsedMessages.count) message(s) for device \(deviceId) across \(deviceConversations.count) thread(s)")

        if let requestHydration {
            triggerBoundedAutoHydrationIfNeeded(for: deviceId, requestHydration: requestHydration)
        }
    }

    private func mergeMessage(_ incoming: SMSMessage, into conversation: inout SMSConversation) {
        if let incomingId = incoming.messageId,
           let existingIndex = conversation.messages.firstIndex(where: { $0.messageId == incomingId }) {
            var updated = incoming
            // Preserve locally downloaded attachment URLs across refreshes.
            for index in updated.attachments.indices {
                if let prior = conversation.messages[existingIndex].attachments.first(where: {
                    $0.uniqueIdentifier == updated.attachments[index].uniqueIdentifier
                }), let localURL = prior.localURL {
                    updated.attachments[index].localURL = localURL
                }
            }
            // Preserve explicit id so SwiftUI identity remains stable across updates.
            let preserved = SMSMessage(
                id: conversation.messages[existingIndex].id,
                messageId: updated.messageId,
                event: updated.event,
                body: updated.body,
                addresses: updated.addresses.isEmpty ? conversation.messages[existingIndex].addresses : updated.addresses,
                date: updated.date,
                timestampMs: updated.timestampMs,
                type: updated.type,
                threadId: updated.threadId,
                read: updated.read,
                subId: updated.subId ?? conversation.messages[existingIndex].subId,
                attachments: updated.attachments
            )
            conversation.messages[existingIndex] = preserved
            return
        }

        // Replace an optimistic outgoing placeholder once Android echoes its real `_id`.
        if incoming.messageId != nil, incoming.isOutgoing,
           let optimisticIndex = conversation.messages.firstIndex(where: {
               $0.messageId == nil &&
               $0.isOutgoing &&
               $0.body == incoming.body &&
               abs($0.timestampMs - incoming.timestampMs) <= 10_000
           }) {
            let preserved = SMSMessage(
                id: conversation.messages[optimisticIndex].id,
                messageId: incoming.messageId,
                event: incoming.event,
                body: incoming.body,
                addresses: incoming.addresses.isEmpty ? conversation.messages[optimisticIndex].addresses : incoming.addresses,
                date: incoming.date,
                timestampMs: incoming.timestampMs,
                type: incoming.type,
                threadId: incoming.threadId,
                read: incoming.read,
                subId: incoming.subId ?? conversation.messages[optimisticIndex].subId,
                attachments: incoming.attachments
            )
            conversation.messages[optimisticIndex] = preserved
            return
        }

        // Only fall back to timestamp/body deduplication when neither message has a phone `_id`.
        if incoming.messageId == nil,
           let existingIndex = conversation.messages.firstIndex(where: {
               $0.messageId == nil &&
               $0.body == incoming.body &&
               abs($0.date.timeIntervalSince(incoming.date)) < 2.0 &&
               $0.type == incoming.type
           }) {
            conversation.messages[existingIndex].read = incoming.read
            return
        }

        conversation.messages.append(incoming)
    }

    private func triggerBoundedAutoHydrationIfNeeded(
        for deviceId: String,
        requestHydration: (Int64, Int) -> Void
    ) {
        let sortedThreads = (conversationsByDevice[deviceId] ?? [:]).values.sorted { $0.lastDate > $1.lastDate }
        let alreadyHydrated = autoHydratedThreads[deviceId] ?? []
        let pending = pendingHydrationRequests[deviceId] ?? [:]

        let eligibleUnreadThreads = sortedThreads.filter { thread in
            guard thread.hydrationState == .summaryOnly,
                  let latest = thread.lastMessage,
                  latest.isIncoming,
                  !latest.read,
                  !readStateStore.isLocallyRead(deviceId: deviceId, message: latest),
                  !alreadyHydrated.contains(thread.threadId),
                  pending[thread.threadId] == nil else {
                return false
            }
            return true
        }

        guard !eligibleUnreadThreads.isEmpty else { return }

        let remainingBudget = max(0, Self.maxAutoHydratedThreadsPerDevice - alreadyHydrated.count)
        let toRequest = eligibleUnreadThreads.prefix(remainingBudget)
        if eligibleUnreadThreads.count > remainingBudget {
            autoHydrationCappedDevices.insert(deviceId)
        }

        for thread in toRequest {
            autoHydratedThreads[deviceId, default: []].insert(thread.threadId)
            pendingHydrationRequests[deviceId, default: [:]][thread.threadId] = Self.autoHydrationMessageLimit
            requestHydration(thread.threadId, Self.autoHydrationMessageLimit)
        }
    }

    private static func chronologicalOrder(_ lhs: SMSMessage, _ rhs: SMSMessage) -> Bool {
        if lhs.timestampMs != rhs.timestampMs {
            return lhs.timestampMs < rhs.timestampMs
        }
        return (lhs.messageId ?? Int64.min) < (rhs.messageId ?? Int64.min)
    }
}
