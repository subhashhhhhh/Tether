//
//  CompanionUnixSocketTransport.swift
//  TetherMessagingShared
//
//  Hardened AF_UNIX stream socket server and client with length-prefixed JSON
//  frames, SO_NOSIGPIPE protection, peer authentication on accept/connect,
//  and non-retrying send semantics on disconnect.
//

import Darwin
import Dispatch
import Foundation

nonisolated public enum CompanionIPCTransportError: Error, Equatable, Sendable {
    case socketCreationFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case connectFailed(Int32)
    case socketAlreadyActive
    case unauthorizedPeer
    case disconnected
    case timeout
    case writeFailed(Int32)
}

nonisolated private enum UnixSocketIO {
    static func writeAll(fd: Int32, data: Data) throws {
        var offset = 0
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            while offset < data.count {
                let remaining = data.count - offset
                let written = Darwin.write(fd, base.advanced(by: offset), remaining)
                if written > 0 {
                    offset += written
                } else if written == -1 && errno == EINTR {
                    continue
                } else {
                    throw CompanionIPCTransportError.writeFailed(errno)
                }
            }
        }
    }

    static func buildUnixAddress(path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let utf8 = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard utf8.count < capacity else {
            throw CompanionIPCPathError.socketPathTooLong(utf8.count)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { dest in
            dest.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, byte) in utf8.enumerated() {
                dest[i] = byte
            }
        }
        return addr
    }

    static func configureNoSigPipe(fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    static func isSocketLive(at path: String) -> Bool {
        guard let addr = try? buildUnixAddress(path: path) else { return false }
        let testFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard testFD >= 0 else { return false }
        defer { Darwin.close(testFD) }

        var mutableAddr = addr
        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &mutableAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(testFD, sa, addrLen)
            }
        }
        if result == 0 {
            return true
        }
        return errno == EINPROGRESS
    }
}

nonisolated public final class CompanionIPCServer: @unchecked Sendable {
    public typealias RequestHandler = @Sendable (CompanionIPCRequest) async -> CompanionIPCResponse

    public let socketURL: URL
    private let peerPolicy: CompanionPeerPolicy
    private let requestHandler: RequestHandler
    private let onClientCountChanged: (@Sendable (Int) -> Void)?

    private let stateLock = NSLock()
    private let acceptQueue = DispatchQueue(label: "com.subhashh.tether.ipc.accept", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "com.subhashh.tether.ipc.serverio", qos: .userInitiated, attributes: .concurrent)

    private var listenFD: Int32 = -1
    private var isRunningFlag = false
    private var clients: [UUID: ClientSession] = [:]

    private final class ClientSession: @unchecked Sendable {
        let id = UUID()
        let fd: Int32
        private let writeLock = NSLock()
        private var closed = false

        init(fd: Int32) {
            self.fd = fd
        }

        func send(_ envelope: CompanionIPCEnvelope) -> Bool {
            guard let frame = try? CompanionIPCFraming.encodeFrame(envelope) else { return false }
            writeLock.lock()
            defer { writeLock.unlock() }
            guard !closed else { return false }
            do {
                try UnixSocketIO.writeAll(fd: fd, data: frame)
                return true
            } catch {
                return false
            }
        }

        func close() {
            writeLock.lock()
            defer { writeLock.unlock() }
            guard !closed else { return }
            closed = true
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
    }

    public init(
        socketURL: URL = CompanionIPCPaths.defaultSocketURL(),
        peerPolicy: CompanionPeerPolicy,
        onClientCountChanged: (@Sendable (Int) -> Void)? = nil,
        requestHandler: @escaping RequestHandler
    ) {
        self.socketURL = socketURL
        self.peerPolicy = peerPolicy
        self.onClientCountChanged = onClientCountChanged
        self.requestHandler = requestHandler
    }

    public var connectedClientCount: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return clients.count
    }

    public func start() throws {
        stateLock.lock()
        if isRunningFlag {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        try CompanionIPCPaths.prepareSecureSocketDirectory(for: socketURL)

        let path = socketURL.path
        var existingStat = stat()
        if lstat(path, &existingStat) == 0 {
            if UnixSocketIO.isSocketLive(at: path) {
                throw CompanionIPCTransportError.socketAlreadyActive
            }
            Darwin.unlink(path)
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw CompanionIPCTransportError.socketCreationFailed(errno)
        }
        UnixSocketIO.configureNoSigPipe(fd: fd)

        var addr = try UnixSocketIO.buildUnixAddress(path: path)
        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, addrLen)
            }
        }
        guard bindRes == 0 else {
            let err = errno
            Darwin.close(fd)
            throw CompanionIPCTransportError.bindFailed(err)
        }

        chmod(path, 0o600)

        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            Darwin.unlink(path)
            throw CompanionIPCTransportError.listenFailed(err)
        }

        stateLock.lock()
        self.listenFD = fd
        self.isRunningFlag = true
        stateLock.unlock()

        acceptQueue.async { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
    }

    public func broadcast(_ event: CompanionIPCEvent) {
        stateLock.lock()
        let currentClients = Array(clients.values)
        stateLock.unlock()

        guard !currentClients.isEmpty else { return }
        let envelope = CompanionIPCEnvelope(requestId: nil, payload: .event(event))
        for session in currentClients {
            _ = session.send(envelope)
        }
    }

    public func stop() {
        stateLock.lock()
        guard isRunningFlag else {
            stateLock.unlock()
            return
        }
        isRunningFlag = false
        let fd = listenFD
        listenFD = -1
        let activeSessions = Array(clients.values)
        clients.removeAll()
        stateLock.unlock()

        let shutdownEnvelope = CompanionIPCEnvelope(requestId: nil, payload: .event(.backendShuttingDown))
        for session in activeSessions {
            _ = session.send(shutdownEnvelope)
            session.close()
        }

        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        Darwin.unlink(socketURL.path)
        onClientCountChanged?(0)
    }

    private func acceptLoop(listenFD: Int32) {
        while true {
            var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            let pollRes = Darwin.poll(&pfd, 1, 250)
            stateLock.lock()
            let running = isRunningFlag && self.listenFD == listenFD
            stateLock.unlock()
            guard running else { break }

            if pollRes < 0 {
                if errno == EINTR { continue }
                break
            }
            if pollRes == 0 {
                continue
            }

            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                break
            }

            UnixSocketIO.configureNoSigPipe(fd: clientFD)

            guard peerPolicy.isAuthorized(fileDescriptor: clientFD) else {
                Darwin.shutdown(clientFD, SHUT_RDWR)
                Darwin.close(clientFD)
                continue
            }

            let session = ClientSession(fd: clientFD)
            let newCount: Int
            stateLock.lock()
            clients[session.id] = session
            newCount = clients.count
            stateLock.unlock()
            onClientCountChanged?(newCount)

            ioQueue.async { [weak self] in
                self?.readLoop(session: session)
            }
        }
    }

    private func readLoop(session: ClientSession) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)

        while true {
            let bytesRead = chunk.withUnsafeMutableBytes { ptr in
                Darwin.read(session.fd, ptr.baseAddress, ptr.count)
            }
            if bytesRead > 0 {
                buffer.append(chunk, count: bytesRead)
                do {
                    let envelopes = try CompanionIPCFraming.extractFrames(from: &buffer)
                    for envelope in envelopes {
                        guard case .request(let request) = envelope.payload else { continue }
                        let requestId = envelope.requestId
                        let handler = self.requestHandler
                        Task {
                            let response = await handler(request)
                            let reply = CompanionIPCEnvelope(requestId: requestId, payload: .response(response))
                            _ = session.send(reply)
                        }
                    }
                } catch {
                    break
                }
            } else if bytesRead == -1 && errno == EINTR {
                continue
            } else {
                break
            }
        }

        session.close()
        let newCount: Int?
        stateLock.lock()
        if clients.removeValue(forKey: session.id) != nil {
            newCount = clients.count
        } else {
            newCount = nil
        }
        stateLock.unlock()
        if let newCount {
            onClientCountChanged?(newCount)
        }
    }
}

nonisolated public final class CompanionIPCClient: @unchecked Sendable {
    public let socketURL: URL
    private let peerPolicy: CompanionPeerPolicy
    private let onEvent: (@Sendable (CompanionIPCEvent) -> Void)?
    private let onDisconnect: (@Sendable () -> Void)?

    private let stateLock = NSLock()
    private let readQueue = DispatchQueue(label: "com.subhashh.tether.ipc.clientread", qos: .userInitiated)
    private var fd: Int32 = -1
    private var pendingRequests: [UUID: CheckedContinuation<CompanionIPCResponse, Error>] = [:]
    private var notifiedDisconnect = false

    public init(
        socketURL: URL = CompanionIPCPaths.defaultSocketURL(),
        peerPolicy: CompanionPeerPolicy,
        onEvent: (@Sendable (CompanionIPCEvent) -> Void)? = nil,
        onDisconnect: (@Sendable () -> Void)? = nil
    ) {
        self.socketURL = socketURL
        self.peerPolicy = peerPolicy
        self.onEvent = onEvent
        self.onDisconnect = onDisconnect
    }

    public var isConnected: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return fd >= 0
    }

    public func connect() throws {
        disconnect(notify: false)

        let sock = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else {
            throw CompanionIPCTransportError.socketCreationFailed(errno)
        }
        UnixSocketIO.configureNoSigPipe(fd: sock)

        var addr = try UnixSocketIO.buildUnixAddress(path: socketURL.path)
        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connectRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(sock, sa, addrLen)
            }
        }
        guard connectRes == 0 else {
            let err = errno
            Darwin.close(sock)
            throw CompanionIPCTransportError.connectFailed(err)
        }

        guard peerPolicy.isAuthorized(fileDescriptor: sock) else {
            Darwin.shutdown(sock, SHUT_RDWR)
            Darwin.close(sock)
            throw CompanionIPCTransportError.unauthorizedPeer
        }

        stateLock.lock()
        self.fd = sock
        self.notifiedDisconnect = false
        stateLock.unlock()

        readQueue.async { [weak self] in
            self?.readLoop(fd: sock)
        }
    }

    public func sendRequest(
        _ request: CompanionIPCRequest,
        timeout: Duration = .seconds(10)
    ) async throws -> CompanionIPCResponse {
        let requestId = UUID()
        let envelope = CompanionIPCEnvelope(requestId: requestId, payload: .request(request))
        let frame = try CompanionIPCFraming.encodeFrame(envelope)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                var writeError: Error?
                stateLock.withLock {
                    let currentFD = self.fd
                    guard currentFD >= 0 else {
                        writeError = CompanionIPCTransportError.disconnected
                        return
                    }
                    self.pendingRequests[requestId] = continuation
                    do {
                        try UnixSocketIO.writeAll(fd: currentFD, data: frame)
                    } catch {
                        self.pendingRequests.removeValue(forKey: requestId)
                        writeError = error
                    }
                }
                if let writeError {
                    continuation.resume(throwing: writeError)
                    if (writeError as? CompanionIPCTransportError) != .disconnected {
                        self.disconnect(notify: true)
                    }
                    return
                }

                Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    self?.failPendingRequest(id: requestId, error: CompanionIPCTransportError.timeout)
                }
            }
        } onCancel: {
            self.failPendingRequest(id: requestId, error: CancellationError())
        }
    }

    /// Never automatically retries sending SMS on disconnect or timeout; callers
    /// receive `.unconfirmed` and must let the user manually retry with the same UUID.
    public func sendMessageOnce(
        idempotencyKey: UUID,
        deviceId: String,
        addresses: [String],
        body: String,
        threadId: Int64?,
        subId: Int64?,
        timeout: Duration = .seconds(10)
    ) async -> (CompanionSendStatus, String?) {
        do {
            let response = try await sendRequest(
                .sendMessage(
                    idempotencyKey: idempotencyKey,
                    deviceId: deviceId,
                    addresses: addresses,
                    body: body,
                    threadId: threadId,
                    subId: subId
                ),
                timeout: timeout
            )
            switch response {
            case .sendResult(_, let status, let detail):
                return (status, detail)
            case .error(let detail):
                return (.unconfirmed, detail)
            default:
                return (.unconfirmed, nil)
            }
        } catch {
            return (.unconfirmed, nil)
        }
    }

    public func disconnect(notify: Bool = false) {
        let shouldNotify: Bool
        let continuations: [CheckedContinuation<CompanionIPCResponse, Error>]

        stateLock.lock()
        let currentFD = fd
        fd = -1
        continuations = Array(pendingRequests.values)
        pendingRequests.removeAll()
        if notify && !notifiedDisconnect {
            notifiedDisconnect = true
            shouldNotify = true
        } else {
            shouldNotify = false
        }
        stateLock.unlock()

        if currentFD >= 0 {
            Darwin.shutdown(currentFD, SHUT_RDWR)
            Darwin.close(currentFD)
        }
        for continuation in continuations {
            continuation.resume(throwing: CompanionIPCTransportError.disconnected)
        }
        if shouldNotify {
            onDisconnect?()
        }
    }

    private func failPendingRequest(id: UUID, error: Error) {
        stateLock.lock()
        let continuation = pendingRequests.removeValue(forKey: id)
        stateLock.unlock()
        continuation?.resume(throwing: error)
    }

    private func readLoop(fd: Int32) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)

        while true {
            let bytesRead = chunk.withUnsafeMutableBytes { ptr in
                Darwin.read(fd, ptr.baseAddress, ptr.count)
            }
            if bytesRead > 0 {
                buffer.append(chunk, count: bytesRead)
                do {
                    let envelopes = try CompanionIPCFraming.extractFrames(from: &buffer)
                    for envelope in envelopes {
                        switch envelope.payload {
                        case .response(let response):
                            if let reqId = envelope.requestId {
                                stateLock.lock()
                                let continuation = pendingRequests.removeValue(forKey: reqId)
                                stateLock.unlock()
                                continuation?.resume(returning: response)
                            }
                        case .event(let event):
                            onEvent?(event)
                        case .request:
                            break
                        }
                    }
                } catch {
                    break
                }
            } else if bytesRead == -1 && errno == EINTR {
                continue
            } else {
                break
            }
        }

        stateLock.lock()
        let stillOwnsFD = (self.fd == fd)
        stateLock.unlock()
        if stillOwnsFD {
            disconnect(notify: true)
        }
    }
}
