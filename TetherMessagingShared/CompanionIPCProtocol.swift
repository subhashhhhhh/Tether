//
//  CompanionIPCProtocol.swift
//  TetherMessagingShared
//
//  Versioned, Codable IPC protocol and framing shared between Tether.app
//  (authoritative backend) and Tether Messages.app (Dock companion).
//

import Foundation

nonisolated public enum CompanionIPCProtocol {
    public static let version: Int = 1
    public static let maxFrameBytes: Int = 4 * 1024 * 1024
    public static let backendBundleIdentifier = "com.subhashh.Tether"
    public static let companionBundleIdentifier = "com.subhashh.Tether.Messages"
}

nonisolated public struct CompanionSIMDTO: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: Int64
    public let displayName: String
    public let networkType: String

    public init(id: Int64, displayName: String, networkType: String) {
        self.id = id
        self.displayName = displayName
        self.networkType = networkType
    }
}

nonisolated public struct CompanionDeviceDTO: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let deviceTypeRaw: String
    public let isConnected: Bool
    public let batteryPercent: Int?
    public let isCharging: Bool
    public let networkType: String?
    public let isViaTailscale: Bool
    public let sims: [CompanionSIMDTO]

    public init(
        id: String,
        name: String,
        deviceTypeRaw: String,
        isConnected: Bool,
        batteryPercent: Int? = nil,
        isCharging: Bool = false,
        networkType: String? = nil,
        isViaTailscale: Bool = false,
        sims: [CompanionSIMDTO] = []
    ) {
        self.id = id
        self.name = name
        self.deviceTypeRaw = deviceTypeRaw
        self.isConnected = isConnected
        self.batteryPercent = batteryPercent
        self.isCharging = isCharging
        self.networkType = networkType
        self.isViaTailscale = isViaTailscale
        self.sims = sims
    }
}

nonisolated public struct CompanionAttachmentDTO: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { "\(partId):\(uniqueIdentifier)" }
    public let partId: Int64
    public let mimeType: String
    public let uniqueIdentifier: String
    public let localFilePath: String?
    public let isImage: Bool

    public init(
        partId: Int64,
        mimeType: String,
        uniqueIdentifier: String,
        localFilePath: String? = nil,
        isImage: Bool = false
    ) {
        self.partId = partId
        self.mimeType = mimeType
        self.uniqueIdentifier = uniqueIdentifier
        self.localFilePath = localFilePath
        self.isImage = isImage
    }
}

nonisolated public struct CompanionMessageDTO: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let messageId: Int64?
    public let body: String
    public let addresses: [String]
    public let timestampMs: Int64
    public let type: Int
    public let threadId: Int64
    public let read: Bool
    public let subId: Int64?
    public let attachments: [CompanionAttachmentDTO]

    public var isOutgoing: Bool { type == 2 }
    public var isIncoming: Bool { type == 1 }

    public init(
        id: String,
        messageId: Int64? = nil,
        body: String,
        addresses: [String],
        timestampMs: Int64,
        type: Int,
        threadId: Int64,
        read: Bool,
        subId: Int64? = nil,
        attachments: [CompanionAttachmentDTO] = []
    ) {
        self.id = id
        self.messageId = messageId
        self.body = body
        self.addresses = addresses
        self.timestampMs = timestampMs
        self.type = type
        self.threadId = threadId
        self.read = read
        self.subId = subId
        self.attachments = attachments
    }
}

nonisolated public struct CompanionConversationDTO: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { "\(deviceId):\(threadId)" }
    public let deviceId: String
    public let threadId: Int64
    public let addresses: [String]
    public let contactName: String?
    public let displayTitle: String
    public let messages: [CompanionMessageDTO]
    public let unreadCount: Int
    public let lastTimestampMs: Int64
    public let snippet: String
    public let hydrationStateRaw: String

    public init(
        deviceId: String,
        threadId: Int64,
        addresses: [String],
        contactName: String?,
        displayTitle: String,
        messages: [CompanionMessageDTO],
        unreadCount: Int,
        lastTimestampMs: Int64,
        snippet: String,
        hydrationStateRaw: String
    ) {
        self.deviceId = deviceId
        self.threadId = threadId
        self.addresses = addresses
        self.contactName = contactName
        self.displayTitle = displayTitle
        self.messages = messages
        self.unreadCount = unreadCount
        self.lastTimestampMs = lastTimestampMs
        self.snippet = snippet
        self.hydrationStateRaw = hydrationStateRaw
    }
}

nonisolated public struct CompanionContactDTO: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { "\(name)|\(number)" }
    public let name: String
    public let number: String

    public init(name: String, number: String) {
        self.name = name
        self.number = number
    }
}

nonisolated public struct CompanionUnreadSummaryDTO: Codable, Equatable, Sendable {
    public let totalCount: Int
    public let accuracyRaw: String
    public let perDeviceCounts: [String: Int]
    public let isBadgeAuthorized: Bool
    public let includeSMSNotificationsFallback: Bool

    public static let empty = CompanionUnreadSummaryDTO(
        totalCount: 0,
        accuracyRaw: "complete",
        perDeviceCounts: [:],
        isBadgeAuthorized: true,
        includeSMSNotificationsFallback: false
    )

    public init(
        totalCount: Int,
        accuracyRaw: String,
        perDeviceCounts: [String: Int],
        isBadgeAuthorized: Bool,
        includeSMSNotificationsFallback: Bool
    ) {
        self.totalCount = totalCount
        self.accuracyRaw = accuracyRaw
        self.perDeviceCounts = perDeviceCounts
        self.isBadgeAuthorized = isBadgeAuthorized
        self.includeSMSNotificationsFallback = includeSMSNotificationsFallback
    }
}

nonisolated public struct CompanionSnapshotDTO: Codable, Equatable, Sendable {
    public let generatedAtMs: Int64
    public let backendRunning: Bool
    public let devices: [CompanionDeviceDTO]
    public let conversationsByDevice: [String: [CompanionConversationDTO]]
    public let contactsByDevice: [String: [CompanionContactDTO]]
    public let unreadSummary: CompanionUnreadSummaryDTO
    public let readStateIsLocal: Bool

    public static let empty = CompanionSnapshotDTO(
        generatedAtMs: 0,
        backendRunning: false,
        devices: [],
        conversationsByDevice: [:],
        contactsByDevice: [:],
        unreadSummary: .empty,
        readStateIsLocal: true
    )

    public init(
        generatedAtMs: Int64,
        backendRunning: Bool,
        devices: [CompanionDeviceDTO],
        conversationsByDevice: [String: [CompanionConversationDTO]],
        contactsByDevice: [String: [CompanionContactDTO]],
        unreadSummary: CompanionUnreadSummaryDTO,
        readStateIsLocal: Bool = true
    ) {
        self.generatedAtMs = generatedAtMs
        self.backendRunning = backendRunning
        self.devices = devices
        self.conversationsByDevice = conversationsByDevice
        self.contactsByDevice = contactsByDevice
        self.unreadSummary = unreadSummary
        self.readStateIsLocal = readStateIsLocal
    }
}

nonisolated public enum CompanionNavigationCommand: Codable, Equatable, Sendable {
    case openMessages(deviceId: String?, threadId: Int64?)
    case openNewMessage(deviceId: String?)
}

nonisolated public enum CompanionSendStatus: String, Codable, Equatable, Sendable {
    case submitted
    case alreadySubmitted
    case deviceUnavailable
    case invalidInput
    case unconfirmed
}

nonisolated public enum CompanionIPCRequest: Codable, Equatable, Sendable {
    case hello(clientBundleId: String, clientVersion: String)
    case getSnapshot
    case refreshMessages(deviceId: String)
    case openThread(deviceId: String, threadId: Int64, numberToRequest: Int)
    case loadMoreMessages(deviceId: String, threadId: Int64, numberToRequest: Int)
    case markThreadRead(deviceId: String, threadId: Int64)
    case requestAttachment(deviceId: String, partId: Int64, uniqueIdentifier: String)
    case sendMessage(
        idempotencyKey: UUID,
        deviceId: String,
        addresses: [String],
        body: String,
        threadId: Int64?,
        subId: Int64?
    )
    case openTetherDashboard
    case openTetherSettings
}

nonisolated public enum CompanionIPCResponse: Codable, Equatable, Sendable {
    case welcome(protocolVersion: Int, snapshot: CompanionSnapshotDTO, pendingCommand: CompanionNavigationCommand?)
    case snapshot(CompanionSnapshotDTO)
    case ack
    case sendResult(idempotencyKey: UUID, status: CompanionSendStatus, detail: String?)
    case error(message: String)
}

nonisolated public enum CompanionIPCEvent: Codable, Equatable, Sendable {
    case snapshotUpdated(CompanionSnapshotDTO)
    case navigate(CompanionNavigationCommand)
    case backendShuttingDown
}

nonisolated public struct CompanionIPCEnvelope: Codable, Equatable, Sendable {
    public enum Payload: Codable, Equatable, Sendable {
        case request(CompanionIPCRequest)
        case response(CompanionIPCResponse)
        case event(CompanionIPCEvent)
    }

    public let protocolVersion: Int
    public let requestId: UUID?
    public let payload: Payload

    public init(
        protocolVersion: Int = CompanionIPCProtocol.version,
        requestId: UUID? = nil,
        payload: Payload
    ) {
        self.protocolVersion = protocolVersion
        self.requestId = requestId
        self.payload = payload
    }
}

nonisolated public enum CompanionFramingError: Error, Equatable, Sendable {
    case frameTooLarge(Int)
    case invalidLengthPrefix
}

nonisolated public enum CompanionIPCFraming {
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        return d
    }()

    public static func encodeFrame(_ envelope: CompanionIPCEnvelope) throws -> Data {
        let payload = try encoder.encode(envelope)
        guard payload.count <= CompanionIPCProtocol.maxFrameBytes else {
            throw CompanionFramingError.frameTooLarge(payload.count)
        }
        var length = UInt32(payload.count).bigEndian
        var frame = Data(bytes: &length, count: MemoryLayout<UInt32>.size)
        frame.append(payload)
        return frame
    }

    public static func extractFrames(
        from buffer: inout Data,
        maxFrameBytes: Int = CompanionIPCProtocol.maxFrameBytes
    ) throws -> [CompanionIPCEnvelope] {
        var envelopes: [CompanionIPCEnvelope] = []
        let headerSize = MemoryLayout<UInt32>.size

        while buffer.count >= headerSize {
            let start = buffer.startIndex
            let lengthRange = start..<(start + headerSize)
            var rawLength: UInt32 = 0
            _ = withUnsafeMutableBytes(of: &rawLength) { dest in
                buffer.copyBytes(to: dest, from: lengthRange)
            }
            let frameLength = Int(UInt32(bigEndian: rawLength))
            guard frameLength > 0 else {
                throw CompanionFramingError.invalidLengthPrefix
            }
            guard frameLength <= maxFrameBytes else {
                throw CompanionFramingError.frameTooLarge(frameLength)
            }
            let totalSize = headerSize + frameLength
            guard buffer.count >= totalSize else {
                break
            }
            let payloadRange = (start + headerSize)..<(start + totalSize)
            let payloadData = Data(buffer[payloadRange])
            buffer.removeFirst(totalSize)
            let envelope = try decoder.decode(CompanionIPCEnvelope.self, from: payloadData)
            envelopes.append(envelope)
        }

        return envelopes
    }
}
