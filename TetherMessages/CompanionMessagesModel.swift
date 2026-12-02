//
//  CompanionMessagesModel.swift
//  TetherMessages
//
//  Observable state store for Tether Messages.app communicating with Tether.app
//  over the authenticated local Unix socket, managing Dock badges, active-window
//  read marking, send idempotency, and backend discovery/startup.
//

import AppKit
import Foundation
import Observation
import ServiceManagement

nonisolated public enum CompanionConnectionState: Equatable, Sendable {
    case connecting
    case launchingBackend
    case connected
    case backendStoppedByUser
    case disconnected(String)
}

nonisolated public struct PendingOutgoingMessage: Identifiable, Equatable, Sendable {
    public enum DeliveryState: Equatable, Sendable {
        case sending
        case submitted
        case unconfirmed(String)
    }

    public let id: UUID
    public let deviceId: String
    public let threadId: Int64?
    public let addresses: [String]
    public let body: String
    public let subId: Int64?
    public let timestampMs: Int64
    public var state: DeliveryState

    public init(
        id: UUID = UUID(),
        deviceId: String,
        threadId: Int64?,
        addresses: [String],
        body: String,
        subId: Int64?,
        timestampMs: Int64,
        state: DeliveryState = .sending
    ) {
        self.id = id
        self.deviceId = deviceId
        self.threadId = threadId
        self.addresses = addresses
        self.body = body
        self.subId = subId
        self.timestampMs = timestampMs
        self.state = state
    }
}

nonisolated enum CompanionContactSearch {
    static func numberKey(_ raw: String) -> String? {
        let digits = raw.filter(\.isWholeNumber)
        guard !digits.isEmpty, digits.count * 2 >= raw.filter({ !$0.isWhitespace }).count else {
            return nil
        }
        return digits.count > 10 ? String(digits.suffix(10)) : digits
    }

    static func search(
        query: String,
        in contacts: [CompanionContactDTO],
        limit: Int = 8
    ) -> [CompanionContactDTO] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let digits = trimmed.filter(\.isWholeNumber)
        var results: [CompanionContactDTO] = []
        var seen = Set<String>()
        for contact in contacts {
            let nameMatch = contact.name.localizedCaseInsensitiveContains(trimmed)
            let numMatch = digits.count >= 3 && contact.number.filter(\.isWholeNumber).contains(digits)
            if (nameMatch || numMatch), seen.insert("\(contact.name)|\(contact.number)").inserted {
                results.append(contact)
                if results.count >= limit { break }
            }
        }
        return results
    }
}

@MainActor
@Observable
public final class CompanionMessagesModel {
    public static let shared = CompanionMessagesModel()
    public static let draftThreadTag: Int64 = Int64.min

    public private(set) var connectionState: CompanionConnectionState = .connecting
    public private(set) var snapshot: CompanionSnapshotDTO = .empty
    public var selectedDeviceId: String? {
        didSet {
            guard oldValue != selectedDeviceId else { return }
            reconcileThreadSelection()
        }
    }
    public var selectedThreadId: Int64? {
        didSet {
            guard oldValue != selectedThreadId else { return }
            guard let selectedThreadId, selectedThreadId != Self.draftThreadTag else { return }
            isComposing = false
            requestOpenThreadIfNeeded()
            markSelectedThreadReadIfActivelyViewed()
        }
    }
    public var searchText: String = ""
    public var isComposing: Bool = false
    public var pendingOutgoing: [PendingOutgoingMessage] = []
    public var launchAtLogin: Bool = false
    public var isWindowActivelyViewed: Bool = false {
        didSet {
            guard oldValue != isWindowActivelyViewed else { return }
            markSelectedThreadReadIfActivelyViewed()
        }
    }

    @ObservationIgnored public var onActivateWindow: (() -> Void)?

    @ObservationIgnored private var client: CompanionIPCClient?
    @ObservationIgnored private let socketURL: URL
    @ObservationIgnored private let peerPolicy: CompanionPeerPolicy
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var hasAttemptedBackendStart = false
    @ObservationIgnored private var threadBeforeComposing: Int64?
    @ObservationIgnored private var pendingNewRecipientNumber: String?
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var lastRequestedHydrationThread: String?
    @ObservationIgnored private lazy var dockMenuHandler = CompanionDockMenuHandler(model: self)

    public init(
        socketURL: URL = CompanionIPCPaths.defaultSocketURL(),
        peerPolicy: CompanionPeerPolicy? = nil
    ) {
        self.socketURL = socketURL
        self.peerPolicy = peerPolicy ?? .companionConnectingToBackend()
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    public var connectedDevices: [CompanionDeviceDTO] {
        snapshot.devices.filter(\.isConnected)
    }

    public var selectedDevice: CompanionDeviceDTO? {
        if let selectedDeviceId,
           let match = connectedDevices.first(where: { $0.id == selectedDeviceId }) {
            return match
        }
        return connectedDevices.first
    }

    public var threadsForSelectedDevice: [CompanionConversationDTO] {
        guard let device = selectedDevice else { return [] }
        let raw = snapshot.conversationsByDevice[device.id] ?? []
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return raw }
        return raw.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(trimmed)
                || ($0.contactName?.localizedCaseInsensitiveContains(trimmed) ?? false)
                || $0.snippet.localizedCaseInsensitiveContains(trimmed)
                || $0.addresses.contains { $0.localizedCaseInsensitiveContains(trimmed) }
        }
    }

    public var selectedThread: CompanionConversationDTO? {
        guard let device = selectedDevice,
              let selectedThreadId,
              selectedThreadId != Self.draftThreadTag else { return nil }
        return (snapshot.conversationsByDevice[device.id] ?? []).first { $0.threadId == selectedThreadId }
    }

    public var contactsForSelectedDevice: [CompanionContactDTO] {
        guard let device = selectedDevice else { return [] }
        return snapshot.contactsByDevice[device.id] ?? []
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        refreshLaunchAtLoginStatus()
        beginConnectLoop()
    }

    public func shutdown() {
        isStarted = false
        connectTask?.cancel()
        connectTask = nil
        client?.disconnect(notify: false)
        client = nil
        let app: NSApplication? = NSApp
        app?.dockTile.badgeLabel = nil
    }

    public func startTetherBackendAndReconnect() {
        hasAttemptedBackendStart = false
        connectionState = .launchingBackend
        launchBackendProcess()
        beginConnectLoop()
    }

    public func refreshMessages() {
        guard let deviceId = selectedDevice?.id, let client, client.isConnected else { return }
        Task {
            _ = try? await client.sendRequest(.refreshMessages(deviceId: deviceId))
        }
    }

    public func loadEarlierMessages() {
        guard let deviceId = selectedDevice?.id,
              let threadId = selectedThreadId,
              let thread = selectedThread,
              let client,
              client.isConnected else { return }
        let requestedCount = max(50, thread.messages.count + 30)
        Task {
            _ = try? await client.sendRequest(
                .loadMoreMessages(deviceId: deviceId, threadId: threadId, numberToRequest: requestedCount)
            )
        }
    }

    public func requestAttachment(partId: Int64, uniqueIdentifier: String) {
        guard let deviceId = selectedDevice?.id, let client, client.isConnected else { return }
        Task {
            _ = try? await client.sendRequest(
                .requestAttachment(deviceId: deviceId, partId: partId, uniqueIdentifier: uniqueIdentifier)
            )
        }
    }

    public func startComposing() {
        if let current = selectedThreadId, current != Self.draftThreadTag {
            threadBeforeComposing = current
        }
        pendingNewRecipientNumber = nil
        isComposing = true
        selectedThreadId = Self.draftThreadTag
    }

    public func cancelComposing() {
        isComposing = false
        if selectedThreadId == nil || selectedThreadId == Self.draftThreadTag {
            selectedThreadId = threadBeforeComposing ?? threadsForSelectedDevice.first?.threadId
        }
    }

    public func sendMessage(
        body: String,
        to addresses: [String],
        threadId: Int64?,
        subId: Int64?
    ) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !addresses.isEmpty, let deviceId = selectedDevice?.id else { return }
        let pending = PendingOutgoingMessage(
            id: UUID(),
            deviceId: deviceId,
            threadId: threadId,
            addresses: addresses,
            body: body,
            subId: subId,
            timestampMs: Int64((Date().timeIntervalSince1970 * 1000.0).rounded()),
            state: .sending
        )
        pendingOutgoing.append(pending)
        if threadId == nil, let first = addresses.first {
            pendingNewRecipientNumber = first
        }
        dispatchSend(pending)
    }

    public func retryPendingSend(_ id: UUID) {
        guard let idx = pendingOutgoing.firstIndex(where: { $0.id == id }) else { return }
        pendingOutgoing[idx].state = .sending
        dispatchSend(pendingOutgoing[idx])
    }

    public func dismissPendingSend(_ id: UUID) {
        pendingOutgoing.removeAll { $0.id == id }
    }

    public func openTetherDashboard() {
        guard let client, client.isConnected else {
            launchBackendProcess(activates: true)
            return
        }
        Task {
            _ = try? await client.sendRequest(.openTetherDashboard)
        }
    }

    public func openTetherSettings() {
        guard let client, client.isConnected else {
            launchBackendProcess(activates: true)
            return
        }
        Task {
            _ = try? await client.sendRequest(.openTetherSettings)
        }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled { try service.register() }
            } else {
                if service.status == .enabled { try service.unregister() }
            }
        } catch {
            // Keep accurate status even when system rejects registration in unsigned dev builds.
        }
        refreshLaunchAtLoginStatus()
    }

    public func refreshLaunchAtLoginStatus() {
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    public func defaultSIMId(for thread: CompanionConversationDTO?) -> Int64? {
        guard let device = selectedDevice else { return nil }
        let simIds = Set(device.sims.map(\.id))
        guard simIds.count > 1 else { return device.sims.first?.id }
        if let thread,
           let used = thread.messages.last(where: { $0.subId.map(simIds.contains) ?? false })?.subId {
            return used
        }
        let allMsgs = (snapshot.conversationsByDevice[device.id] ?? []).flatMap(\.messages)
        if let recentOut = allMsgs
            .filter({ $0.isOutgoing && ($0.subId.map(simIds.contains) ?? false) })
            .max(by: { $0.timestampMs < $1.timestampMs })?.subId {
            return recentOut
        }
        return device.sims.first?.id
    }

    public func existingThread(forPhoneNumber number: String) -> CompanionConversationDTO? {
        guard let device = selectedDevice,
              let targetKey = CompanionContactSearch.numberKey(number) else {
            return nil
        }
        return (snapshot.conversationsByDevice[device.id] ?? []).first {
            $0.addresses.count == 1 && CompanionContactSearch.numberKey($0.addresses[0]) == targetKey
        }
    }

    public func buildDockMenu() -> NSMenu {
        let menu = NSMenu()
        let hasPhone = selectedDevice != nil

        let newMsgItem = NSMenuItem(title: "New Message", action: #selector(CompanionDockMenuHandler.newMessage), keyEquivalent: "")
        newMsgItem.target = dockMenuHandler
        newMsgItem.isEnabled = hasPhone
        menu.addItem(newMsgItem)

        let refreshItem = NSMenuItem(title: "Refresh Messages", action: #selector(CompanionDockMenuHandler.refreshMessages), keyEquivalent: "")
        refreshItem.target = dockMenuHandler
        refreshItem.isEnabled = hasPhone && (connectionState == .connected)
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let dashboardItem = NSMenuItem(title: "Open Tether Dashboard", action: #selector(CompanionDockMenuHandler.openDashboard), keyEquivalent: "")
        dashboardItem.target = dockMenuHandler
        menu.addItem(dashboardItem)

        let settingsItem = NSMenuItem(title: "Tether Settings…", action: #selector(CompanionDockMenuHandler.openSettings), keyEquivalent: "")
        settingsItem.target = dockMenuHandler
        menu.addItem(settingsItem)

        return menu
    }

    // MARK: - Private Networking & Reconciliation

    private func beginConnectLoop() {
        connectTask?.cancel()
        connectTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isStarted else { return }
                if self.connectionState == .backendStoppedByUser { return }
                if self.client?.isConnected == true { return }

                let connected = await self.attemptConnectAndHandshake()
                if connected { return }

                if !self.hasAttemptedBackendStart {
                    self.hasAttemptedBackendStart = true
                    self.connectionState = .launchingBackend
                    self.launchBackendProcess(activates: false)
                }

                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func attemptConnectAndHandshake() async -> Bool {
        let ipcClient = CompanionIPCClient(
            socketURL: socketURL,
            peerPolicy: peerPolicy,
            onEvent: { [weak self] event in
                Task { @MainActor [weak self] in
                    self?.handleEvent(event)
                }
            },
            onDisconnect: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleDisconnect()
                }
            }
        )

        do {
            try ipcClient.connect()
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.9.1"
            let bundleId = Bundle.main.bundleIdentifier ?? CompanionIPCProtocol.companionBundleIdentifier
            let response = try await ipcClient.sendRequest(
                .hello(clientBundleId: bundleId, clientVersion: version),
                timeout: .seconds(5)
            )
            guard case .welcome(_, let initialSnapshot, let pendingCommand) = response else {
                ipcClient.disconnect(notify: false)
                return false
            }

            self.client = ipcClient
            self.connectionState = .connected
            self.hasAttemptedBackendStart = false
            self.applySnapshot(initialSnapshot)
            if let pendingCommand {
                self.applyNavigationCommand(pendingCommand)
            }
            return true
        } catch {
            ipcClient.disconnect(notify: false)
            if case CompanionIPCTransportError.unauthorizedPeer = error {
                connectionState = .disconnected("IPC peer authentication failed")
            } else if connectionState != .launchingBackend {
                connectionState = .connecting
            }
            return false
        }
    }

    private func handleEvent(_ event: CompanionIPCEvent) {
        switch event {
        case .snapshotUpdated(let updated):
            applySnapshot(updated)
        case .navigate(let command):
            applyNavigationCommand(command)
        case .backendShuttingDown:
            connectionState = .backendStoppedByUser
            connectTask?.cancel()
            connectTask = nil
            client?.disconnect(notify: false)
            client = nil
            renderDockBadge(from: .empty)
        }
    }

    private func handleDisconnect() {
        guard isStarted else { return }
        client = nil
        // Mark any in-flight optimistic messages unconfirmed so the user explicitly chooses Retry.
        for idx in pendingOutgoing.indices {
            if case .sending = pendingOutgoing[idx].state {
                pendingOutgoing[idx].state = .unconfirmed("Tether disconnected before confirming delivery")
            }
        }
        guard connectionState != .backendStoppedByUser else { return }
        connectionState = .connecting
        renderDockBadge(from: .empty)
        beginConnectLoop()
    }

    private func applySnapshot(_ newSnapshot: CompanionSnapshotDTO) {
        snapshot = newSnapshot
        reconcilePendingSends(with: newSnapshot)
        reconcileDeviceAndThreadSelection()
        renderDockBadge(from: newSnapshot.unreadSummary)
        markSelectedThreadReadIfActivelyViewed()
    }

    private func applyNavigationCommand(_ command: CompanionNavigationCommand) {
        switch command {
        case .openMessages(let deviceId, let threadId):
            if let deviceId, connectedDevices.contains(where: { $0.id == deviceId }) {
                selectedDeviceId = deviceId
            }
            isComposing = false
            if let threadId {
                selectedThreadId = threadId
            } else if selectedThreadId == nil || selectedThreadId == Self.draftThreadTag {
                selectedThreadId = threadsForSelectedDevice.first?.threadId
            }
        case .openNewMessage(let deviceId):
            if let deviceId, connectedDevices.contains(where: { $0.id == deviceId }) {
                selectedDeviceId = deviceId
            }
            startComposing()
        }
        onActivateWindow?()
    }

    private func reconcileDeviceAndThreadSelection() {
        if selectedDeviceId == nil || !connectedDevices.contains(where: { $0.id == selectedDeviceId }) {
            selectedDeviceId = connectedDevices.first?.id
        }
        reconcileThreadSelection()
    }

    private func reconcileThreadSelection() {
        if let number = pendingNewRecipientNumber, let match = existingThread(forPhoneNumber: number) {
            pendingNewRecipientNumber = nil
            isComposing = false
            selectedThreadId = match.threadId
            return
        }
        guard !isComposing else { return }
        let threads = threadsForSelectedDevice
        if let current = selectedThreadId, threads.contains(where: { $0.threadId == current }) {
            return
        }
        selectedThreadId = threads.first?.threadId
    }

    private func reconcilePendingSends(with snapshot: CompanionSnapshotDTO) {
        pendingOutgoing.removeAll { item in
            guard case .submitted = item.state else { return false }
            let threads = snapshot.conversationsByDevice[item.deviceId] ?? []
            let matchThread = threads.first { thread in
                if let tid = item.threadId, thread.threadId == tid { return true }
                return thread.messages.contains { $0.isOutgoing && $0.body == item.body && $0.timestampMs >= item.timestampMs - 5_000 }
            }
            guard let matchThread else { return false }
            return matchThread.messages.contains {
                $0.isOutgoing && $0.body == item.body && $0.timestampMs >= item.timestampMs - 5_000
            }
        }
    }

    private func dispatchSend(_ pending: PendingOutgoingMessage) {
        guard let client, client.isConnected else {
            if let idx = pendingOutgoing.firstIndex(where: { $0.id == pending.id }) {
                pendingOutgoing[idx].state = .unconfirmed("Not connected to Tether backend")
            }
            return
        }

        Task { [weak self] in
            let (status, detail) = await client.sendMessageOnce(
                idempotencyKey: pending.id,
                deviceId: pending.deviceId,
                addresses: pending.addresses,
                body: pending.body,
                threadId: pending.threadId,
                subId: pending.subId
            )
            await MainActor.run {
                guard let self, let idx = self.pendingOutgoing.firstIndex(where: { $0.id == pending.id }) else { return }
                switch status {
                case .submitted, .alreadySubmitted:
                    self.pendingOutgoing[idx].state = .submitted
                case .deviceUnavailable, .invalidInput, .unconfirmed:
                    self.pendingOutgoing[idx].state = .unconfirmed(detail ?? "Delivery unconfirmed")
                }
            }
        }
    }

    private func requestOpenThreadIfNeeded() {
        guard let deviceId = selectedDevice?.id,
              let threadId = selectedThreadId,
              threadId != Self.draftThreadTag,
              let client,
              client.isConnected else { return }
        let cacheKey = "\(deviceId):\(threadId)"
        guard lastRequestedHydrationThread != cacheKey else { return }
        lastRequestedHydrationThread = cacheKey
        Task {
            _ = try? await client.sendRequest(.openThread(deviceId: deviceId, threadId: threadId, numberToRequest: 50))
        }
    }

    private func markSelectedThreadReadIfActivelyViewed() {
        guard isWindowActivelyViewed,
              !isComposing,
              let deviceId = selectedDevice?.id,
              let thread = selectedThread,
              thread.unreadCount > 0,
              let client,
              client.isConnected else { return }
        Task {
            _ = try? await client.sendRequest(.markThreadRead(deviceId: deviceId, threadId: thread.threadId))
        }
    }

    private func renderDockBadge(from summary: CompanionUnreadSummaryDTO) {
        let label = (summary.isBadgeAuthorized && summary.totalCount > 0) ? "\(summary.totalCount)" : nil
        let app: NSApplication? = NSApp
        app?.dockTile.badgeLabel = label
    }

    private func launchBackendProcess(activates: Bool = false) {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: CompanionIPCProtocol.backendBundleIdentifier).first {
            if activates {
                running.activate(options: [])
            }
            return
        }

        let targetURL = CompanionIPCPaths.enclosingBackendAppURL(from: Bundle.main.bundleURL)
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: CompanionIPCProtocol.backendBundleIdentifier)
        guard let targetURL else {
            connectionState = .disconnected("Tether.app not found")
            return
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = activates
        config.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at: targetURL, configuration: config) { [weak self] _, error in
            if let error {
                Task { @MainActor [weak self] in
                    self?.connectionState = .disconnected(error.localizedDescription)
                }
            }
        }
    }
}

@MainActor
private final class CompanionDockMenuHandler: NSObject {
    weak var model: CompanionMessagesModel?

    init(model: CompanionMessagesModel) {
        self.model = model
    }

    @objc func newMessage() {
        model?.startComposing()
        model?.onActivateWindow?()
    }

    @objc func refreshMessages() {
        model?.refreshMessages()
    }

    @objc func openDashboard() {
        model?.openTetherDashboard()
    }

    @objc func openSettings() {
        model?.openTetherSettings()
    }
}
