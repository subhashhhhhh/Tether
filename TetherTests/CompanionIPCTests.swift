//
//  CompanionIPCTests.swift
//  TetherTests
//
//  Tests shared IPC framing, Unix socket permissions (0700/0600),
//  peer policy rejection/acceptance, push event streaming, and
//  non-retrying `.unconfirmed` send semantics on disconnect.
//

import Darwin
import Foundation
import Testing
@testable import Tether

@Suite(.serialized)
struct CompanionIPCTests {
    @Test func encodesAndReassemblesFragmentedFrames() throws {
        let dto = CompanionUnreadSummaryDTO(
            totalCount: 3,
            accuracyRaw: "complete",
            perDeviceCounts: ["dev1": 3],
            isBadgeAuthorized: true,
            includeSMSNotificationsFallback: false
        )
        let snapshot = CompanionSnapshotDTO(
            generatedAtMs: 12345,
            backendRunning: true,
            devices: [],
            conversationsByDevice: [:],
            contactsByDevice: [:],
            unreadSummary: dto
        )
        let reqId = UUID()
        let e1 = CompanionIPCEnvelope(requestId: reqId, payload: .response(.snapshot(snapshot)))
        let e2 = CompanionIPCEnvelope(requestId: nil, payload: .event(.navigate(.openMessages(deviceId: "dev1", threadId: 42))))

        var wire = try CompanionIPCFraming.encodeFrame(e1)
        wire.append(try CompanionIPCFraming.encodeFrame(e2))

        // Feed byte slices in awkward fragments
        var buffer = Data()
        let split1 = 3
        let split2 = wire.count / 2
        buffer.append(wire[..<split1])
        #expect(try CompanionIPCFraming.extractFrames(from: &buffer).isEmpty)

        buffer.append(wire[split1..<split2])
        let firstBatch = try CompanionIPCFraming.extractFrames(from: &buffer)
        #expect(firstBatch.count <= 1)

        buffer.append(wire[split2...])
        let secondBatch = try CompanionIPCFraming.extractFrames(from: &buffer)
        let all = firstBatch + secondBatch
        #expect(all == [e1, e2])
        #expect(buffer.isEmpty)
    }

    @Test func rejectsZeroAndOversizedFrameHeaders() {
        var zero = Data([0, 0, 0, 0])
        #expect(throws: CompanionFramingError.invalidLengthPrefix) {
            _ = try CompanionIPCFraming.extractFrames(from: &zero)
        }

        var oversizedLen = UInt32(CompanionIPCProtocol.maxFrameBytes + 1).bigEndian
        var oversized = Data(bytes: &oversizedLen, count: 4)
        #expect(throws: CompanionFramingError.frameTooLarge(CompanionIPCProtocol.maxFrameBytes + 1)) {
            _ = try CompanionIPCFraming.extractFrames(from: &oversized)
        }
    }

    @Test func serverAndClientRoundTripEventsAndStrictPermissions() async throws {
        let dir = URL(fileURLWithPath: "/tmp/tether-ipc-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let socketURL = dir.appendingPathComponent("m.sock")
        defer { try? FileManager.default.removeItem(at: dir) }

        let allowSameProcess = CompanionPeerPolicy(
            allowedBundleIdentifiers: [],
            expectedLeafCertificate: nil,
            expectedCDHashes: [],
            customValidator: { fd in
                var uid: uid_t = 0
                var gid: gid_t = 0
                return getpeereid(fd, &uid, &gid) == 0 && uid == geteuid()
            }
        )

        let expectedSnapshot = CompanionSnapshotDTO(
            generatedAtMs: 999,
            backendRunning: true,
            devices: [
                CompanionDeviceDTO(
                    id: "pixel_11",
                    name: "Pixel 11",
                    deviceTypeRaw: "phone",
                    isConnected: true,
                    batteryPercent: 80,
                    isCharging: false,
                    networkType: "5G",
                    isViaTailscale: false,
                    sims: []
                )
            ],
            conversationsByDevice: [:],
            contactsByDevice: [:],
            unreadSummary: CompanionUnreadSummaryDTO(
                totalCount: 2,
                accuracyRaw: "complete",
                perDeviceCounts: ["pixel_11": 2],
                isBadgeAuthorized: true,
                includeSMSNotificationsFallback: false
            )
        )

        let server = CompanionIPCServer(
            socketURL: socketURL,
            peerPolicy: allowSameProcess
        ) { request in
            switch request {
            case .hello:
                return .welcome(
                    protocolVersion: CompanionIPCProtocol.version,
                    snapshot: expectedSnapshot,
                    pendingCommand: .openMessages(deviceId: "pixel_11", threadId: 7)
                )
            case .getSnapshot:
                return .snapshot(expectedSnapshot)
            case .sendMessage(let key, _, _, _, _, _):
                return .sendResult(idempotencyKey: key, status: .submitted, detail: nil)
            default:
                return .ack
            }
        }
        try server.start()
        defer { server.stop() }

        // Check POSIX permissions: 0700 directory, 0600 socket
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        let dirPerms = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(dirPerms == 0o700)

        let sockAttrs = try FileManager.default.attributesOfItem(atPath: socketURL.path)
        let sockPerms = (sockAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(sockPerms == 0o600)

        let eventBox = EventRecorder()
        let client = CompanionIPCClient(
            socketURL: socketURL,
            peerPolicy: allowSameProcess,
            onEvent: { event in
                eventBox.append(event)
            },
            onDisconnect: {
                eventBox.markDisconnected()
            }
        )
        try client.connect()
        defer { client.disconnect() }

        let welcome = try await client.sendRequest(.hello(clientBundleId: "com.subhashh.Tether.Messages", clientVersion: "1.9.1"))
        #expect(welcome == .welcome(
            protocolVersion: CompanionIPCProtocol.version,
            snapshot: expectedSnapshot,
            pendingCommand: .openMessages(deviceId: "pixel_11", threadId: 7)
        ))

        let sendKey = UUID()
        let (sendStatus, _) = await client.sendMessageOnce(
            idempotencyKey: sendKey,
            deviceId: "pixel_11",
            addresses: ["+15550100"],
            body: "Test",
            threadId: 7,
            subId: nil
        )
        #expect(sendStatus == .submitted)

        server.broadcast(.navigate(.openNewMessage(deviceId: "pixel_11")))
        try await Task.sleep(for: .milliseconds(100))
        #expect(eventBox.events.contains(.navigate(.openNewMessage(deviceId: "pixel_11"))))

        server.stop()
        try await Task.sleep(for: .milliseconds(100))
        #expect(eventBox.events.contains(.backendShuttingDown))
        #expect(eventBox.disconnected)
        #expect(!FileManager.default.fileExists(atPath: socketURL.path))
    }

    @Test func serverRejectsUnauthorizedPeersAndClientRejectsUnauthorizedServer() async throws {
        let dir = URL(fileURLWithPath: "/tmp/tether-ipc-auth-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let socketURL = dir.appendingPathComponent("m.sock")
        defer { try? FileManager.default.removeItem(at: dir) }

        let denyAll = CompanionPeerPolicy(
            allowedBundleIdentifiers: ["com.subhashh.Tether.Messages"],
            expectedLeafCertificate: nil,
            expectedCDHashes: [],
            customValidator: { _ in false }
        )
        let allowAll = CompanionPeerPolicy(
            allowedBundleIdentifiers: [],
            expectedLeafCertificate: nil,
            expectedCDHashes: [],
            customValidator: { _ in true }
        )

        let server = CompanionIPCServer(socketURL: socketURL, peerPolicy: denyAll) { _ in .ack }
        try server.start()
        defer { server.stop() }

        let clientWithUnauthServerCheck = CompanionIPCClient(socketURL: socketURL, peerPolicy: denyAll)
        #expect(throws: CompanionIPCTransportError.unauthorizedPeer) {
            try clientWithUnauthServerCheck.connect()
        }

        let clientRejectedByServer = CompanionIPCClient(socketURL: socketURL, peerPolicy: allowAll)
        try clientRejectedByServer.connect()
        defer { clientRejectedByServer.disconnect() }

        // Server immediately closes unauthenticated peer before servicing requests
        await #expect(throws: Error.self) {
            _ = try await clientRejectedByServer.sendRequest(.getSnapshot, timeout: .seconds(1))
        }
        #expect(server.connectedClientCount == 0)
    }

    @Test func disconnectMidSendReturnsUnconfirmedWithoutRetrying() async throws {
        let dir = URL(fileURLWithPath: "/tmp/tether-ipc-unconf-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let socketURL = dir.appendingPathComponent("m.sock")
        defer { try? FileManager.default.removeItem(at: dir) }

        let allowAll = CompanionPeerPolicy(
            allowedBundleIdentifiers: [],
            expectedLeafCertificate: nil,
            expectedCDHashes: [],
            customValidator: { _ in true }
        )
        let sendAttempts = AttemptCounter()
        let serverBox = ServerRef()

        let server = CompanionIPCServer(socketURL: socketURL, peerPolicy: allowAll) { request in
            if case .sendMessage = request {
                sendAttempts.increment()
                serverBox.server?.stop()
                return .ack
            }
            return .ack
        }
        serverBox.server = server
        try server.start()
        defer { server.stop() }

        let client = CompanionIPCClient(socketURL: socketURL, peerPolicy: allowAll)
        try client.connect()
        defer { client.disconnect() }

        let (status, _) = await client.sendMessageOnce(
            idempotencyKey: UUID(),
            deviceId: "pixel_11",
            addresses: ["+15550100"],
            body: "Don't duplicate",
            threadId: 1,
            subId: nil,
            timeout: .seconds(2)
        )
        #expect(status == .unconfirmed)
        #expect(sendAttempts.count == 1)
    }

    @Test func peerPolicyEvaluatesCertificateAndCDHashRules() {
        let certA = Data([1, 2, 3])
        let certB = Data([4, 5, 6])
        let cdHashA = Data([0xAA, 0xBB])
        let cdHashB = Data([0xCC, 0xDD])
        let uid = geteuid()

        let certPolicy = CompanionPeerPolicy(
            expectedUID: uid,
            allowedBundleIdentifiers: ["com.subhashh.Tether.Messages"],
            expectedLeafCertificate: certA,
            expectedCDHashes: []
        )
        #expect(certPolicy.matches(identity: .init(euid: uid, bundleIdentifier: "com.subhashh.Tether.Messages", leafCertificate: certA, cdHash: nil, isValidCode: true)))
        #expect(!certPolicy.matches(identity: .init(euid: uid, bundleIdentifier: "com.subhashh.Tether.Messages", leafCertificate: certB, cdHash: nil, isValidCode: true)))
        #expect(!certPolicy.matches(identity: .init(euid: uid + 1, bundleIdentifier: "com.subhashh.Tether.Messages", leafCertificate: certA, cdHash: nil, isValidCode: true)))
        #expect(!certPolicy.matches(identity: .init(euid: uid, bundleIdentifier: "com.evil.App", leafCertificate: certA, cdHash: nil, isValidCode: true)))
        #expect(!certPolicy.matches(identity: .init(euid: uid, bundleIdentifier: "com.subhashh.Tether.Messages", leafCertificate: certA, cdHash: nil, isValidCode: false)))

        let adHocPolicy = CompanionPeerPolicy(
            expectedUID: uid,
            allowedBundleIdentifiers: ["com.subhashh.Tether.Messages"],
            expectedLeafCertificate: nil,
            expectedCDHashes: [cdHashA]
        )
        #expect(adHocPolicy.matches(identity: .init(euid: uid, bundleIdentifier: "com.subhashh.Tether.Messages", leafCertificate: nil, cdHash: cdHashA, isValidCode: true)))
        #expect(!adHocPolicy.matches(identity: .init(euid: uid, bundleIdentifier: "com.subhashh.Tether.Messages", leafCertificate: nil, cdHash: cdHashB, isValidCode: true)))
        #expect(!adHocPolicy.matches(identity: .init(euid: uid, bundleIdentifier: "com.subhashh.Tether.Messages", leafCertificate: nil, cdHash: nil, isValidCode: true)))
    }

    @Test func prepareSecureSocketDirectoryRejectsSymlinkDirectory() throws {
        let base = URL(fileURLWithPath: "/private/tmp/tether-sym-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let targetDir = base.appendingPathComponent("real", isDirectory: true)
        let symlinkDir = base.appendingPathComponent("ipc-link", isDirectory: false)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: targetDir)
        let socketURL = symlinkDir.appendingPathComponent("m.sock")
        #expect(throws: CompanionIPCPathError.symlinkDetected(symlinkDir.path)) {
            try CompanionIPCPaths.prepareSecureSocketDirectory(for: socketURL)
        }
    }
}

private final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var events: [CompanionIPCEvent] = []
    private(set) var disconnected = false

    func append(_ event: CompanionIPCEvent) {
        lock.lock()
        events.append(event)
        lock.unlock()
    }

    func markDisconnected() {
        lock.lock()
        disconnected = true
        lock.unlock()
    }
}

private final class AttemptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}

private final class ServerRef: @unchecked Sendable {
    var server: CompanionIPCServer?
}
