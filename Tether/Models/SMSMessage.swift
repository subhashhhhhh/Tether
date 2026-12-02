//
//  SMSMessage.swift
//  Tether
//
//  Data model for KDE Connect SMS messages and attachments.
//

import Foundation

nonisolated public struct SMSAttachment: Identifiable, Sendable, Equatable {
    public let id: String
    public let partId: Int64
    public let mimeType: String
    public let encodedThumbnail: String?
    public let uniqueIdentifier: String
    public var localURL: URL?

    public init(
        partId: Int64,
        mimeType: String,
        encodedThumbnail: String? = nil,
        uniqueIdentifier: String,
        localURL: URL? = nil
    ) {
        self.id = "\(partId)_\(uniqueIdentifier)"
        self.partId = partId
        self.mimeType = mimeType
        self.encodedThumbnail = encodedThumbnail
        self.uniqueIdentifier = uniqueIdentifier
        self.localURL = localURL
    }
}

nonisolated public struct SMSMessage: Identifiable, Sendable, Equatable {
    public let id: UUID
    /// Android telephony `_id` when reported by KDE Connect.
    public let messageId: Int64?
    public let event: Int
    public let body: String
    public let addresses: [String]
    public let date: Date
    public let timestampMs: Int64
    /// 1 = incoming/received, 2 = outgoing/sent, 3 = draft, 4 = outbox, 5 = failed, 6 = queued
    public let type: Int
    public let threadId: Int64
    public var read: Bool
    /// The SIM it went through (`sub_id`), when the phone knows.
    public let subId: Int64?
    public var attachments: [SMSAttachment]

    public var isIncoming: Bool {
        type == 1
    }

    public var isOutgoing: Bool {
        type == 2
    }

    public var isDraft: Bool {
        type == 3
    }

    public var formattedTime: String {
        let formatter = DateFormatter()
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            formatter.timeStyle = .short
            formatter.dateStyle = .none
        } else {
            formatter.timeStyle = .short
            formatter.dateStyle = .short
        }
        return formatter.string(from: date)
    }

    public init(
        id: UUID = UUID(),
        messageId: Int64? = nil,
        event: Int = 1,
        body: String,
        addresses: [String],
        date: Date,
        timestampMs: Int64? = nil,
        type: Int,
        threadId: Int64,
        read: Bool,
        subId: Int64? = nil,
        attachments: [SMSAttachment] = []
    ) {
        self.id = id
        self.messageId = messageId
        self.event = event
        self.body = body
        self.addresses = addresses
        self.date = date
        self.timestampMs = timestampMs ?? Int64((date.timeIntervalSince1970 * 1000.0).rounded())
        self.type = type
        self.threadId = threadId
        self.read = read
        self.subId = subId
        self.attachments = attachments
    }

    public static func from(dictionary dict: [String: Any]) -> SMSMessage? {
        let body = (dict["body"] as? String) ?? ""
        let event = (dict["event"] as? Int) ?? 1
        let type = (dict["type"] as? Int) ?? 1
        let threadId = int64Value(dict["thread_id"]) ?? 0
        let messageId = int64Value(dict["_id"])

        let readVal: Bool
        if let b = dict["read"] as? Bool {
            readVal = b
        } else if let i = dict["read"] as? Int {
            readVal = (i != 0)
        } else {
            readVal = true
        }

        // Phones that can't tell report 0, which isn't a real SIM.
        let subId = int64Value(dict["sub_id"])

        let rawDateMs = int64Value(dict["date"]) ?? 0
        let date = rawDateMs > 0 ? Date(timeIntervalSince1970: Double(rawDateMs) / 1000.0) : Date()
        let timestampMs = rawDateMs > 0 ? rawDateMs : Int64((date.timeIntervalSince1970 * 1000.0).rounded())

        var addressList: [String] = []
        if let addrArray = dict["addresses"] as? [[String: Any]] {
            for item in addrArray {
                if let addr = item["address"] as? String {
                    addressList.append(addr)
                }
            }
        }

        var parsedAttachments: [SMSAttachment] = []
        if let rawAttachments = dict["attachments"] as? [[String: Any]] {
            for att in rawAttachments {
                let partId = int64Value(att["part_id"]) ?? 0
                let mimeType = (att["mime_type"] as? String) ?? "application/octet-stream"
                let thumbnail = att["encoded_thumbnail"] as? String
                let uniqueId = (att["unique_identifier"] as? String) ?? UUID().uuidString
                parsedAttachments.append(SMSAttachment(
                    partId: partId,
                    mimeType: mimeType,
                    encodedThumbnail: thumbnail,
                    uniqueIdentifier: uniqueId
                ))
            }
        }

        return SMSMessage(
            messageId: messageId,
            event: event,
            body: body,
            addresses: addressList,
            date: date,
            timestampMs: timestampMs,
            type: type,
            threadId: threadId,
            read: readVal,
            subId: subId.flatMap { $0 > 0 ? $0 : nil },
            attachments: parsedAttachments
        )
    }

    private static func int64Value(_ raw: Any?) -> Int64? {
        if let value = raw as? Int64 { return value }
        if let value = raw as? Int { return Int64(value) }
        if let value = raw as? NSNumber { return value.int64Value }
        if let value = raw as? String { return Int64(value) }
        return nil
    }
}
