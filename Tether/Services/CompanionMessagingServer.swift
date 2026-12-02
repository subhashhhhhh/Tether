//
//  CompanionMessagingServer.swift
//  Tether
//
//  Authoritative @MainActor bridge exposing Tether's messaging, contacts,
//  unread counts, and send/read actions over local authenticated IPC to
//  Tether Messages.app.
//

import Foundation
import Observation

nonisolated enum CompanionSnapshotBuilder {
    @MainActor
    static func build(
        devices: [DeviceViewModel],
        backendRunning: Bool,
        unreadSummary: UnreadMessagingSummary,
        isBadgeAuthorized: Bool,
        includeSMSNotificationsFallback: Bool,
        simNamesJSON: String? = nil
    ) -> CompanionSnapshotDTO {
        let resolvedSimNames = simNamesJSON ?? UserDefaults.standard.string(forKey: SIMNames.key) ?? "{}"
        let connectedDevices = devices.filter(\.isConnected)

        let deviceDTOs: [CompanionDeviceDTO] = connectedDevices.map { dev in
            let sims = dev.sims.map { sim in
                CompanionSIMDTO(
                    id: sim.id,
                    displayName: SIMNames.label(for: sim, deviceId: dev.id, in: resolvedSimNames),
                    networkType: sim.networkType
                )
            }
            return CompanionDeviceDTO(
                id: dev.id,
                name: dev.name,
                deviceTypeRaw: dev.deviceType.rawValue,
                isConnected: dev.isConnected,
                batteryPercent: dev.batteryPercent,
                isCharging: dev.isCharging,
                networkType: dev.networkType,
                isViaTailscale: dev.isViaTailscale,
                sims: sims
            )
        }

        var conversationsByDevice: [String: [CompanionConversationDTO]] = [:]
        var contactsByDevice: [String: [CompanionContactDTO]] = [:]
        var perDeviceCounts: [String: Int] = [:]

        for dev in connectedDevices {
            perDeviceCounts[dev.id] = dev.unreadMessageCount

            let convDTOs: [CompanionConversationDTO] = dev.smsThreads.map { thread in
                let msgDTOs = thread.messages.map { msg in
                    let attDTOs = msg.attachments.map { att in
                        CompanionAttachmentDTO(
                            partId: att.partId,
                            mimeType: att.mimeType,
                            uniqueIdentifier: att.uniqueIdentifier,
                            localFilePath: att.localURL?.path,
                            isImage: att.mimeType.lowercased().hasPrefix("image/")
                        )
                    }
                    return CompanionMessageDTO(
                        id: msg.id.uuidString,
                        messageId: msg.messageId,
                        body: msg.body,
                        addresses: msg.addresses,
                        timestampMs: msg.timestampMs,
                        type: msg.type,
                        threadId: msg.threadId,
                        read: msg.read || isMessageLocallyRead(msg, watermarks: dev.localReadWatermarks),
                        subId: msg.subId,
                        attachments: attDTOs
                    )
                }

                let firstContactName: String? = thread.addresses.count == 1
                    ? dev.contacts.contact(for: thread.addresses[0])?.name
                    : nil

                return CompanionConversationDTO(
                    deviceId: dev.id,
                    threadId: thread.threadId,
                    addresses: thread.addresses,
                    contactName: firstContactName,
                    displayTitle: dev.title(for: thread),
                    messages: msgDTOs,
                    unreadCount: dev.unreadCount(for: thread),
                    lastTimestampMs: thread.lastMessage?.timestampMs ?? 0,
                    snippet: thread.snippet,
                    hydrationStateRaw: hydrationString(thread.hydrationState)
                )
            }
            conversationsByDevice[dev.id] = convDTOs

            var contactDTOs: [CompanionContactDTO] = []
            for contact in dev.contacts.contacts.values {
                for number in contact.numbers where !number.isEmpty {
                    contactDTOs.append(CompanionContactDTO(name: contact.name, number: number))
                }
            }
            contactDTOs.sort {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            contactsByDevice[dev.id] = contactDTOs
        }

        let accuracyRaw = unreadSummary.accuracy == .partial ? "partial" : "complete"
        let unreadDTO = CompanionUnreadSummaryDTO(
            totalCount: unreadSummary.totalCount,
            accuracyRaw: accuracyRaw,
            perDeviceCounts: perDeviceCounts,
            isBadgeAuthorized: isBadgeAuthorized,
            includeSMSNotificationsFallback: includeSMSNotificationsFallback
        )

        return CompanionSnapshotDTO(
            generatedAtMs: Int64((Date().timeIntervalSince1970 * 1000.0).rounded()),
            backendRunning: backendRunning,
            devices: deviceDTOs,
            conversationsByDevice: conversationsByDevice,
            contactsByDevice: contactsByDevice,
            unreadSummary: unreadDTO,
            readStateIsLocal: true
        )
    }

    private static func isMessageLocallyRead(
        _ message: SMSMessage,
        watermarks: [Int64: ThreadReadWatermark]
    ) -> Bool {
        guard let wm = watermarks[message.threadId] else { return false }
        if message.timestampMs < wm.lastReadTimestampMs { return true }
        if message.timestampMs > wm.lastReadTimestampMs { return false }
        if let msgId = message.messageId, let wmId = wm.lastReadMessageId {
            return msgId <= wmId
        }
        return wm.lastReadMessageId == nil
    }

    private static func hydrationString(_ state: ThreadHydrationState) -> String {
        switch state {
        case .summaryOnly: "summary"
        case .hydratedExhaustive: "exhaustive"
        case .hydratedBounded(let requested, let received): "bounded:\(requested):\(received)"
        }
    }
}

nonisolated public struct CompanionIdempotencyLedger: Sendable {
    private let maxEntries: Int
    private var orderedKeys: [UUID] = []
    private var keySet: Set<UUID> = []

    public init(maxEntries: Int = 256) {
        self.maxEntries = max(1, maxEntries)
    }

    /// Returns `true` if `key` is new and recorded; `false` if already submitted.
    public mutating func recordIfNew(_ key: UUID) -> Bool {
        guard !keySet.contains(key) else { return false }
        keySet.insert(key)
        orderedKeys.append(key)
        while orderedKeys.count > maxEntries {
            let evicted = orderedKeys.removeFirst()
            keySet.remove(evicted)
        }
        return true
    }
}

@MainActor
@Observable
public final class CompanionMessagingServer {
    public static let shared = CompanionMessagingServer()

    public private(set) var isRunning = false
    public private(set) var connectedClientCount = 0

    @ObservationIgnored private var transport: CompanionIPCServer?
    @ObservationIgnored private let socketURL: URL
    @ObservationIgnored private let peerPolicy: CompanionPeerPolicy
    @ObservationIgnored private var pendingCommand: CompanionNavigationCommand?
    @ObservationIgnored private var broadcastTask: Task<Void, Never>?
    @ObservationIgnored private var sendLedger = CompanionIdempotencyLedger()

    public init(
        socketURL: URL = CompanionIPCPaths.defaultSocketURL(),
        peerPolicy: CompanionPeerPolicy? = nil
    ) {
        self.socketURL = socketURL
        self.peerPolicy = peerPolicy ?? .backendAcceptingCompanion()
    }

    public func start() {
        guard !isRunning else { return }

        let server = CompanionIPCServer(
            socketURL: socketURL,
            peerPolicy: peerPolicy,
            onClientCountChanged: { [weak self] count in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.connectedClientCount = count
                    DockBadgeController.shared.isDelegatedToCompanion = (count > 0)
                }
            },
            requestHandler: { [weak self] request in
                guard let server = self else {
                    return .error(message: "Backend stopped")
                }
                return await server.handleRequest(request)
            }
        )

        do {
            try server.start()
            self.transport = server
            self.isRunning = true
            TetherLog("[CompanionMessagingServer] Listening on companion IPC socket")
        } catch {
            TetherLog("[CompanionMessagingServer] Failed to start companion IPC socket: \(error)")
        }
    }

    public func stop() {
        broadcastTask?.cancel()
        broadcastTask = nil
        pendingCommand = nil
        transport?.stop()
        transport = nil
        isRunning = false
        connectedClientCount = 0
        DockBadgeController.shared.isDelegatedToCompanion = false
    }

    public func dispatchNavigationCommand(_ command: CompanionNavigationCommand) {
        if connectedClientCount > 0, let transport {
            transport.broadcast(.navigate(command))
        } else {
            pendingCommand = command
        }
    }

    public func scheduleSnapshotBroadcast() {
        guard isRunning, connectedClientCount > 0 else { return }
        broadcastTask?.cancel()
        broadcastTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let self, self.connectedClientCount > 0 else { return }
            self.transport?.broadcast(.snapshotUpdated(self.buildCurrentSnapshot()))
        }
    }

    public func buildCurrentSnapshot() -> CompanionSnapshotDTO {
        let model = TetherAppModel.shared
        let badge = DockBadgeController.shared
        return CompanionSnapshotBuilder.build(
            devices: model.connectedDevices,
            backendRunning: model.isRunning,
            unreadSummary: badge.summary,
            isBadgeAuthorized: badge.isBadgeAuthorized,
            includeSMSNotificationsFallback: badge.includeSMSNotificationsFallback
        )
    }

    private func handleRequest(_ request: CompanionIPCRequest) -> CompanionIPCResponse {
        switch request {
        case .hello:
            let pending = pendingCommand
            pendingCommand = nil
            return .welcome(
                protocolVersion: CompanionIPCProtocol.version,
                snapshot: buildCurrentSnapshot(),
                pendingCommand: pending
            )

        case .getSnapshot:
            return .snapshot(buildCurrentSnapshot())

        case .refreshMessages(let deviceId):
            if let device = TetherAppModel.shared.connectedDevices.first(where: { $0.id == deviceId }) {
                device.refreshMessages()
            }
            return .ack

        case .openThread(let deviceId, let threadId, let numberToRequest):
            if let conn = TetherService.shared.connectedDevices[deviceId] {
                let sms = TetherService.shared.smsPlugin
                sms.setActiveThread(threadId, for: deviceId)
                sms.requestConversation(threadId: threadId, numberToRequest: max(20, numberToRequest), connection: conn)
            }
            return .ack

        case .loadMoreMessages(let deviceId, let threadId, let numberToRequest):
            if let conn = TetherService.shared.connectedDevices[deviceId] {
                let sms = TetherService.shared.smsPlugin
                let loaded = sms.conversation(deviceId: deviceId, threadId: threadId)?.messages ?? []
                if let oldest = loaded.first {
                    sms.requestConversation(
                        threadId: threadId,
                        rangeStartTimestamp: oldest.timestampMs,
                        numberToRequest: max(50, numberToRequest),
                        connection: conn
                    )
                } else {
                    sms.requestConversation(threadId: threadId, numberToRequest: max(50, numberToRequest), connection: conn)
                }
            }
            return .ack

        case .markThreadRead(let deviceId, let threadId):
            if let device = TetherAppModel.shared.connectedDevices.first(where: { $0.id == deviceId }) {
                device.markThreadRead(threadId)
            } else {
                TetherService.shared.smsPlugin.markThreadReadLocally(deviceId: deviceId, threadId: threadId)
            }
            return .ack

        case .requestAttachment(let deviceId, let partId, let uniqueIdentifier):
            if let conn = TetherService.shared.connectedDevices[deviceId] {
                TetherService.shared.smsPlugin.requestAttachment(
                    partId: partId,
                    uniqueIdentifier: uniqueIdentifier,
                    connection: conn
                )
            }
            return .ack

        case .sendMessage(let key, let deviceId, let addresses, let body, let threadId, let subId):
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !addresses.isEmpty else {
                return .sendResult(idempotencyKey: key, status: .invalidInput, detail: "Message or recipient is empty")
            }
            guard sendLedger.recordIfNew(key) else {
                return .sendResult(idempotencyKey: key, status: .alreadySubmitted, detail: nil)
            }
            guard let conn = TetherService.shared.connectedDevices[deviceId],
                  !conn.isDisconnected,
                  conn.pairState == .paired else {
                return .sendResult(idempotencyKey: key, status: .deviceUnavailable, detail: "Phone not connected")
            }

            TetherService.shared.smsPlugin.sendSMS(
                text: body,
                to: addresses,
                threadId: threadId,
                subId: subId,
                connection: conn
            )
            if let threadId {
                TetherService.shared.smsPlugin.markThreadReadLocally(deviceId: deviceId, threadId: threadId)
            }
            scheduleSnapshotBroadcast()
            return .sendResult(idempotencyKey: key, status: .submitted, detail: nil)

        case .openTetherDashboard:
            TetherAppModel.shared.openDashboard(section: .overview)
            AppLifecycleController.shared.requestOpenMainWindow(forReopen: false)
            return .ack

        case .openTetherSettings:
            AppLifecycleController.shared.requestOpenSettings()
            return .ack
        }
    }
}
