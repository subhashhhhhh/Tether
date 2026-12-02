//
//  TetherAppModel.swift
//  Tether
//
//  Root @Observable view model providing unified application state to SwiftUI surfaces.
//

import SwiftUI
import Observation
import Combine
import AppKit
import UserNotifications

public struct PairRequestViewModel: Identifiable, Sendable {
    public let id: String
    public let deviceName: String
    public let deviceType: DeviceType
    public let fingerprint: String?

    public init(id: String, deviceName: String, deviceType: DeviceType = .phone, fingerprint: String? = nil) {
        self.id = id
        self.deviceName = deviceName
        self.deviceType = deviceType
        self.fingerprint = fingerprint
    }
}

public struct UnreadThreadPreview: Identifiable {
    public var id: String { "\(device.id):\(thread.threadId)" }
    public let device: DeviceViewModel
    public let thread: SMSConversation
    public let unreadCount: Int
}

@Observable
@MainActor
public final class TetherAppModel {
    public static let shared = TetherAppModel()

    public var connectedDevices: [DeviceViewModel] = []
    public var availableDevices: [DeviceViewModel] = []
    public var offlineDevices: [DeviceViewModel] = []
    public var incomingPairRequest: PairRequestViewModel?
    public var selectedDeviceId: String?
    public var isShowingConnectByIP = false
    public var isRunning: Bool = false
    public var notificationAuthStatus: UNAuthorizationStatus = .authorized
    public var pendingRoute: MainWindowRoute?

    public var isNotificationPermissionDenied: Bool {
        notificationAuthStatus == .denied
    }

    @ObservationIgnored private var cancellables = Set<AnyCancellable>()
    @ObservationIgnored private var deviceCache: [String: DeviceViewModel] = [:]
    @ObservationIgnored private var isMockMode: Bool = false
    private var quickReplyDrafts: [String: String] = [:]

    /// Paired devices first (connected, then offline), as shown in the sidebar.
    public var pairedDevices: [DeviceViewModel] {
        connectedDevices + offlineDevices
    }

    public var allDevices: [DeviceViewModel] {
        connectedDevices + availableDevices + offlineDevices
    }

    public var selectedDevice: DeviceViewModel? {
        guard let id = selectedDeviceId else { return nil }
        return allDevices.first { $0.id == id }
    }

    /// The device the menu bar acts on: the selected one if connected, else the first connected.
    public var primaryDevice: DeviceViewModel? {
        if let selected = selectedDevice, selected.isConnected { return selected }
        return connectedDevices.first
    }

    public var statusMenuBarImageName: String {
        connectedDevices.isEmpty ? "MenuBarDisconnected" : "MenuBarConnected"
    }

    public var totalUnreadMessageCount: Int {
        if isMockMode {
            return connectedDevices.reduce(0) { $0 + $1.unreadMessageCount }
        }
        return DockBadgeController.shared.summary.totalCount
    }

    public var unreadAccuracy: UnreadCountAccuracy {
        if isMockMode {
            return connectedDevices.contains { $0.unreadAccuracy == .partial } ? .partial : .complete
        }
        return DockBadgeController.shared.summary.accuracy
    }

    public init(isMock: Bool = false) {
        self.isMockMode = isMock
        if !isMock {
            DockBadgeController.shared.onPreferenceChange = { [weak self] in
                self?.updateDevicePluginStates()
            }
            DockBadgeController.shared.onSummaryChange = { [weak self] in
                _ = self
                CompanionMessagingServer.shared.scheduleSnapshotBroadcast()
            }
            AppLifecycleController.shared.dockMenuBuilder = { [weak self] in
                self?.buildDockMenu()
            }
            setupLiveSubscriptions()
            rebuildDeviceLists()
            checkNotificationStatus()
        }
    }

    private func setupLiveSubscriptions() {
        let service = TetherService.shared

        service.$isRunning
            .receive(on: DispatchQueue.main)
            .sink { [weak self] running in self?.isRunning = running }
            .store(in: &cancellables)

        service.$incomingPairRequest
            .receive(on: DispatchQueue.main)
            .sink { [weak self] request in
                self?.incomingPairRequest = request.map {
                    PairRequestViewModel(
                        id: $0.info.deviceId,
                        deviceName: $0.info.deviceName,
                        deviceType: $0.info.deviceType,
                        fingerprint: $0.connection.peerCertificateFingerprint
                    )
                }
            }
            .store(in: &cancellables)

        let deviceListChanges: [AnyPublisher<Void, Never>] = [
            service.$connectedDevices.map { _ in () }.eraseToAnyPublisher(),
            service.$discoveredDevices.map { _ in () }.eraseToAnyPublisher(),
            TrustStore.shared.$pairedDevices.map { _ in () }.eraseToAnyPublisher()
        ]
        Publishers.MergeMany(deviceListChanges)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.rebuildDeviceLists() }
            .store(in: &cancellables)

        let pluginChanges: [AnyPublisher<Void, Never>] = [
            service.batteryPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.connectivityReportPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.sharePlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.smsPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.runCommandPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.mediaControlPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.remoteVolumePlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.notificationPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            service.contactsPlugin.objectWillChange.map { _ in () }.eraseToAnyPublisher()
        ]
        // objectWillChange fires before the value lands; hop a runloop turn and
        // coalesce bursts (a single SMS sync can publish hundreds of times).
        Publishers.MergeMany(pluginChanges)
            .debounce(for: .milliseconds(30), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.updateDevicePluginStates() }
            .store(in: &cancellables)
    }

    /// Returns the cached view model for `id`, creating it once.
    private func device(id: String, name: String, type: DeviceType, status: DeviceStatus) -> DeviceViewModel {
        let vm = deviceCache[id] ?? DeviceViewModel(id: id, name: name, deviceType: type, status: status)
        deviceCache[id] = vm
        if vm.name != name { vm.name = name }
        if vm.deviceType != type { vm.deviceType = type }
        if vm.status != status {
            vm.status = status
            vm.isAwaitingPairing = false
        }
        return vm
    }

    public func rebuildDeviceLists() {
        guard !isMockMode else { return }
        let service = TetherService.shared
        let trustStore = TrustStore.shared

        var connected: [DeviceViewModel] = []
        var available: [DeviceViewModel] = []
        var offline: [DeviceViewModel] = []
        var connectedIds = Set<String>()

        // A connection only counts once its certificate has been verified.
        for (deviceId, conn) in service.connectedDevices where !conn.isDisconnected && conn.pairState == .paired {
            connectedIds.insert(deviceId)
            let paired = trustStore.pairedDevice(for: deviceId)
            let vm = device(
                id: deviceId,
                name: conn.peerDeviceInfo?.deviceName ?? paired?.deviceName ?? "Device",
                type: conn.peerDeviceInfo?.deviceType ?? paired?.deviceType ?? .phone,
                status: .connected
            )
            wireConnectedActions(to: vm, connection: conn)
            connected.append(vm)
        }

        // Connected but not verified: never paired, or presenting a different
        // certificate than the pinned one (e.g. KDE Connect was reinstalled).
        // Either way the fix is to pair, so these show as nearby, not offline.
        let unverifiedIds = Set(service.connectedDevices.compactMap { id, conn in
            !conn.isDisconnected && conn.pairState != .paired ? id : nil
        })

        for (pairedId, paired) in trustStore.pairedDevices where !connectedIds.contains(pairedId) && !unverifiedIds.contains(pairedId) {
            let vm = device(id: pairedId, name: paired.deviceName, type: paired.deviceType, status: .offline)
            vm.lastSeen = paired.lastSeenDate
            vm.onUnpair = { [weak self] in self?.unpair(deviceId: pairedId) }
            offline.append(vm)
        }

        // Nearby, unpaired: anything heard through discovery, plus devices that
        // connected straight in without broadcasting first (common over
        // Tailscale or when the phone was given this Mac's address).
        var nearby: [String: DeviceInfo] = [:]
        for disc in service.discoveredDevices { nearby[disc.deviceId] = disc }
        for (deviceId, conn) in service.connectedDevices where !conn.isDisconnected && conn.pairState != .paired {
            if let info = conn.peerDeviceInfo { nearby[deviceId] = info }
        }
        let knownIds = connectedIds.union(Set(trustStore.pairedDevices.keys).subtracting(unverifiedIds))
        for info in nearby.values where !knownIds.contains(info.deviceId) {
            let vm = device(id: info.deviceId, name: info.deviceName, type: info.deviceType, status: .available)
            let nearbyId = info.deviceId
            vm.onPair = { [weak self] in self?.pair(with: nearbyId) }
            available.append(vm)
        }

        let byName: (DeviceViewModel, DeviceViewModel) -> Bool = {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        connectedDevices = connected.sorted(by: byName)
        availableDevices = available.sorted(by: byName)
        offlineDevices = offline.sorted(by: byName)

        updateDevicePluginStates()
        ShareInbox.shared.publishConnectedDevices(connectedDevices)
        PhoneFilesController.shared.update(
            paired: trustStore.pairedDevices.mapValues(\.deviceName),
            connected: connectedIds
        )

        if selectedDeviceId == nil || !allDevices.contains(where: { $0.id == selectedDeviceId }) {
            selectedDeviceId = connectedDevices.first?.id ?? offlineDevices.first?.id ?? availableDevices.first?.id
        }
    }

    private func wireConnectedActions(to vm: DeviceViewModel, connection: DeviceConnection) {
        let deviceId = vm.id
        let service = TetherService.shared

        vm.onPing = { service.sendPing(to: deviceId) }
        vm.onSendClipboard = {
            if let text = NSPasteboard.general.string(forType: .string) {
                service.clipboardPlugin.broadcastClipboard(content: text)
            }
        }
        vm.onSendFiles = { urls in service.sendFiles(urls, to: deviceId) }
        vm.onFindPhone = { service.ringPhone(deviceId) }
        vm.onLockDevice = { service.lockPhone(deviceId) }
        let canLock = connection.peerDeviceInfo?.incomingCapabilities.contains("kdeconnect.lock.request") ?? false
        if vm.canLock != canLock { vm.canLock = canLock }
        // Tailscale addresses are in 100.64.0.0/10.
        let octets = connection.host.split(separator: ".").compactMap { Int($0) }
        let viaTailscale = octets.count == 4 && octets[0] == 100 && (64...127).contains(octets[1])
        if vm.isViaTailscale != viaTailscale { vm.isViaTailscale = viaTailscale }
        vm.onUnpair = { service.unpair(deviceId: deviceId) }
        vm.onExecuteCommand = { cmdId in
            service.runCommandPlugin.startCommand(key: cmdId, connection: service.connectedDevices[deviceId])
        }
        vm.onSaveCommand = { command in
            let plugin = service.runCommandPlugin
            if plugin.commands.contains(where: { $0.id == command.id }) {
                plugin.updateCommand(command, connection: service.connectedDevices[deviceId])
            } else {
                plugin.addCommand(command, connection: service.connectedDevices[deviceId])
            }
        }
        vm.onDeleteCommand = { cmdId in
            service.runCommandPlugin.removeCommand(id: cmdId, connection: service.connectedDevices[deviceId])
        }
        vm.onSendSMS = { addresses, text, threadId, subId in
            guard let conn = service.connectedDevices[deviceId] else { return }
            service.smsPlugin.sendSMS(text: text, to: addresses, threadId: threadId, subId: subId, connection: conn)
        }
        vm.onRefreshMessages = {
            guard let conn = service.connectedDevices[deviceId] else { return }
            service.smsPlugin.requestAllConversations(connection: conn)
        }
        vm.onOpenThread = { threadId in
            guard let conn = service.connectedDevices[deviceId] else { return }
            service.smsPlugin.setActiveThread(threadId, for: deviceId)
            service.smsPlugin.requestConversation(threadId: threadId, connection: conn)
        }
        vm.onLoadEarlierMessages = { threadId in
            guard let conn = service.connectedDevices[deviceId] else { return }
            service.smsPlugin.requestEarlierMessages(threadId: threadId, connection: conn)
        }
        vm.onMarkThreadRead = { [weak self] threadId in
            service.smsPlugin.markThreadReadLocally(deviceId: deviceId, threadId: threadId)
            self?.updateDevicePluginStates()
        }
        vm.onSetVolume = { val in service.setPhoneVolume(Int(val * 100), deviceId: deviceId) }
        vm.onMediaAction = { action in service.mediaAction(action, deviceId: deviceId) }
        vm.onReplyToNotification = { notification, text in
            service.notificationPlugin.reply(to: notification, text: text)
        }
        vm.onDismissNotification = { notification in
            service.notificationPlugin.dismiss(notification)
        }
    }

    private func updateDevicePluginStates() {
        guard !isMockMode else { return }
        let service = TetherService.shared
        let allWatermarks = service.smsPlugin.readStateStore.allWatermarks()
        let includeFallback = DockBadgeController.shared.includeSMSNotificationsFallback
        var connectedSummaries: [String: DeviceUnreadSummary] = [:]

        for dev in connectedDevices {
            let id = dev.id
            let threads = service.smsPlugin.conversations(for: id)
            let contacts = service.contactsPlugin.books[id] ?? ContactBook()
            let activeNotifications = service.notificationPlugin.notifications[id] ?? []
            let summary = UnreadMessagingCalculator.summarizeDevice(
                deviceId: id,
                conversations: threads,
                activeNotifications: activeNotifications,
                contacts: contacts,
                readStore: service.smsPlugin.readStateStore,
                includeSMSNotificationFallback: includeFallback,
                autoHydrationCapped: service.smsPlugin.isAutoHydrationCapped(for: id)
            )
            connectedSummaries[id] = summary

            // Assign only on change: this runs after every plugin update (a busy
            // SMS sync publishes hundreds of times) and each write re-renders.
            if let battery = service.batteryPlugin.deviceBatteries[id] {
                update(dev, \.batteryPercent, battery.currentCharge)
                update(dev, \.isCharging, battery.isCharging)
            }
            if let signal = service.connectivityReportPlugin.signalStrength[id] {
                update(dev, \.networkType, signal.networkType)
                update(dev, \.cellularSignalStrength, signal.strength)
            }
            let sims = (service.connectivityReportPlugin.subscriptions[id] ?? [:])
                .sorted { $0.key < $1.key }
                .enumerated()
                .map { PhoneSIM(id: $1.key, number: $0 + 1, networkType: $1.value.shortLabel) }
            update(dev, \.sims, sims)
            update(dev, \.transfers, service.sharePlugin.transfers.filter { $0.deviceId == id })
            update(dev, \.smsThreads, threads)
            update(dev, \.localReadWatermarks, allWatermarks[id] ?? [:])
            update(dev, \.unreadMessageCount, summary.totalCount)
            update(dev, \.unreadAccuracy, summary.accuracy)
            update(dev, \.contacts, contacts)
            update(dev, \.commands, service.runCommandPlugin.commands)
            update(dev, \.notifications, activeNotifications)

            let nowPlaying = service.mediaControlPlugin.nowPlaying[id]
            update(dev, \.nowPlayingTitle, nowPlaying?.title)
            update(dev, \.nowPlayingArtist, nowPlaying?.artist)
            update(dev, \.nowPlayingAlbum, nowPlaying?.album)
            update(dev, \.nowPlayingIsPlaying, nowPlaying?.isPlaying ?? false)
            dev.setAlbumArt(service.mediaControlPlugin.albumArt[id])

            // Same order as TetherService.setPhoneVolume: the media player's
            // volume on a phone, a sink's on a desktop.
            let hasPlayer = !(service.mediaControlPlugin.players[id] ?? []).isEmpty
            let sinks = service.remoteVolumePlugin.sinks[id]
            if hasPlayer, let nowPlaying {
                update(dev, \.volume, Float(nowPlaying.volume) / 100)
                update(dev, \.isMuted, false)
            } else if let sink = sinks?.first(where: { $0.enabled }) ?? sinks?.first {
                update(dev, \.volume, Float(sink.fraction))
                update(dev, \.isMuted, sink.muted)
            }
            update(dev, \.canSetVolume, hasPlayer || !(sinks ?? []).isEmpty)
        }

        DockBadgeController.shared.update(connectedSummaries: connectedSummaries)
        CompanionMessagingServer.shared.scheduleSnapshotBroadcast()
    }

    private func update<Value: Equatable>(_ device: DeviceViewModel, _ keyPath: ReferenceWritableKeyPath<DeviceViewModel, Value>, _ value: Value) {
        if device[keyPath: keyPath] != value { device[keyPath: keyPath] = value }
    }

    // MARK: - Actions

    public func acceptIncomingPairRequest(_ request: PairRequestViewModel) {
        // The service clears its request when it accepts and the change reaches
        // us; clearing here too would hide a newer request it refused to accept.
        TetherService.shared.acceptIncomingPairRequest(deviceId: request.id, fingerprint: request.fingerprint)
    }

    public func rejectIncomingPairRequest() {
        TetherService.shared.rejectIncomingPairRequest()
        incomingPairRequest = nil
    }

    public func pair(with deviceId: String) {
        let service = TetherService.shared
        if let info = service.connectedDevices[deviceId]?.peerDeviceInfo
            ?? service.discoveredDevices.first(where: { $0.deviceId == deviceId }) {
            service.requestPair(with: info)
        }
    }

    public func unpair(deviceId: String) {
        DockBadgeController.shared.removeDevice(deviceId)
        TetherService.shared.unpair(deviceId: deviceId)
    }

    public func refreshDiscovery(thorough: Bool = true) {
        guard !isMockMode else { return }
        TetherService.shared.refreshDiscovery(thorough: thorough)
        checkNotificationStatus()
    }

    /// Adds a device by IPv4 address or host name; false if the name doesn't resolve.
    public func addManualPeer(address: String) async -> Bool {
        guard !isMockMode else { return true }
        return await TetherService.shared.addManualPeer(address: address)
    }

    public func checkNotificationStatus() {
        guard !isMockMode else { return }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                self?.notificationAuthStatus = settings.authorizationStatus
                DockBadgeController.shared.isBadgeAuthorized = (
                    settings.authorizationStatus != .denied &&
                    settings.badgeSetting != .disabled
                )
            }
        }
    }

    public func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Menu Bar Unread & Quick Reply

    public func recentUnreadConversations(limit: Int = 4) -> [UnreadThreadPreview] {
        var results: [UnreadThreadPreview] = []
        for device in connectedDevices {
            for thread in device.smsThreads {
                let unread = device.unreadCount(for: thread)
                if unread > 0 {
                    results.append(UnreadThreadPreview(device: device, thread: thread, unreadCount: unread))
                }
            }
        }
        results.sort { $0.thread.lastDate > $1.thread.lastDate }
        return Array(results.prefix(max(0, limit)))
    }

    private static func quickReplyKey(deviceId: String, threadId: Int64) -> String {
        "\(deviceId):\(threadId)"
    }

    public func quickReplyDraft(deviceId: String, threadId: Int64) -> String {
        quickReplyDrafts[Self.quickReplyKey(deviceId: deviceId, threadId: threadId)] ?? ""
    }

    public func setQuickReplyDraft(_ text: String, deviceId: String, threadId: Int64) {
        let key = Self.quickReplyKey(deviceId: deviceId, threadId: threadId)
        if text.isEmpty {
            quickReplyDrafts.removeValue(forKey: key)
        } else {
            quickReplyDrafts[key] = text
        }
    }

    @discardableResult
    public func sendQuickReply(deviceId: String, threadId: Int64) -> Bool {
        let key = Self.quickReplyKey(deviceId: deviceId, threadId: threadId)
        let rawText = quickReplyDrafts[key] ?? ""
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              let device = connectedDevices.first(where: { $0.id == deviceId }),
              let thread = device.smsThreads.first(where: { $0.threadId == threadId }),
              !thread.addresses.isEmpty else {
            return false
        }
        device.sendSMS(
            to: thread.addresses,
            message: text,
            threadId: thread.threadId,
            subId: device.defaultSIM(for: thread)
        )
        device.markThreadRead(thread.threadId)
        quickReplyDrafts.removeValue(forKey: key)
        return true
    }

    // MARK: - Navigation & Dock Menu

    public func openMessages(deviceId: String? = nil, threadId: Int64? = nil) {
        let targetId = resolvedTargetDeviceId(preferred: deviceId)
        if let targetId { selectedDeviceId = targetId }
        pendingRoute = MainWindowRoute(
            deviceId: targetId,
            section: .messages,
            threadId: threadId,
            startComposing: false
        )
    }

    /// Routes "Open Messages" (from menu bar, Dock menu, or SMS notification click)
    /// to `Tether Messages.app` when enabled and installed; returns `true` when the
    /// companion handled the route, or `false` to fall back to Tether's main window.
    @discardableResult
    public func routeOpenMessages(
        deviceId: String? = nil,
        threadId: Int64? = nil,
        launcher: CompanionAppLauncher? = nil
    ) -> Bool {
        let targetId = resolvedTargetDeviceId(preferred: deviceId)
        let activeLauncher = launcher ?? .shared
        if (!isMockMode || launcher != nil),
           activeLauncher.openCompanionIfEnabled(command: .openMessages(deviceId: targetId, threadId: threadId)) {
            return true
        }
        openMessages(deviceId: targetId, threadId: threadId)
        return false
    }

    public func openNewMessage(deviceId: String? = nil) {
        let targetId = resolvedTargetDeviceId(preferred: deviceId)
        if let targetId { selectedDeviceId = targetId }
        pendingRoute = MainWindowRoute(
            deviceId: targetId,
            section: .messages,
            threadId: nil,
            startComposing: true
        )
    }

    @discardableResult
    public func routeNewMessage(
        deviceId: String? = nil,
        launcher: CompanionAppLauncher? = nil
    ) -> Bool {
        let targetId = resolvedTargetDeviceId(preferred: deviceId)
        let activeLauncher = launcher ?? .shared
        if (!isMockMode || launcher != nil),
           activeLauncher.openCompanionIfEnabled(command: .openNewMessage(deviceId: targetId)) {
            return true
        }
        openNewMessage(deviceId: targetId)
        return false
    }

    public func openDashboard(deviceId: String? = nil, section: DeviceSection = .overview) {
        let targetId = resolvedTargetDeviceId(preferred: deviceId)
        if let targetId { selectedDeviceId = targetId }
        pendingRoute = MainWindowRoute(
            deviceId: targetId,
            section: section,
            threadId: nil,
            startComposing: false
        )
    }

    public func applyNavigationIntent(_ intent: MessagingNavigationIntent) {
        switch intent {
        case .openMessages(let deviceId, let threadId):
            openMessages(deviceId: deviceId, threadId: threadId)
        case .composeNewMessage(let deviceId):
            openNewMessage(deviceId: deviceId)
        case .openDashboard(let deviceId, let section):
            openDashboard(deviceId: deviceId, section: section)
        }
    }

    public func routeForWindowOpen(
        forReopen: Bool,
        preferences: AppNavigationPreferences? = nil
    ) -> MainWindowRoute {
        let prefs = preferences ?? .shared
        return MainWindowRoute(
            deviceId: selectedDeviceId ?? primaryDevice?.id,
            section: prefs.resolveSection(forReopen: forReopen)
        )
    }

    private func resolvedTargetDeviceId(preferred: String?) -> String? {
        if let preferred, allDevices.contains(where: { $0.id == preferred }) {
            return preferred
        }
        return primaryDevice?.id ?? selectedDeviceId
    }

    public func buildDockMenu() -> NSMenu {
        let menu = NSMenu()
        let hasConnectedDevice = primaryDevice != nil

        let messagesItem = NSMenuItem(title: "Open Messages", action: #selector(DockMenuHandler.openMessages), keyEquivalent: "")
        messagesItem.target = dockMenuHandler
        menu.addItem(messagesItem)

        let newMessageItem = NSMenuItem(title: "New Message", action: #selector(DockMenuHandler.newMessage), keyEquivalent: "")
        newMessageItem.target = dockMenuHandler
        newMessageItem.isEnabled = hasConnectedDevice
        menu.addItem(newMessageItem)

        let dashboardItem = NSMenuItem(title: "Open Dashboard", action: #selector(DockMenuHandler.openDashboard), keyEquivalent: "")
        dashboardItem.target = dockMenuHandler
        menu.addItem(dashboardItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(DockMenuHandler.openSettings), keyEquivalent: "")
        settingsItem.target = dockMenuHandler
        menu.addItem(settingsItem)

        return menu
    }

    @ObservationIgnored private lazy var dockMenuHandler = DockMenuHandler(appModel: self)
}

@MainActor
private final class DockMenuHandler: NSObject {
    weak var appModel: TetherAppModel?

    init(appModel: TetherAppModel) {
        self.appModel = appModel
    }

    @objc func openMessages() {
        guard let appModel else { return }
        if !appModel.routeOpenMessages() {
            AppLifecycleController.shared.requestOpenMainWindow(forReopen: false)
        }
    }

    @objc func newMessage() {
        guard let appModel else { return }
        if !appModel.routeNewMessage() {
            AppLifecycleController.shared.requestOpenMainWindow(forReopen: false)
        }
    }

    @objc func openDashboard() {
        appModel?.openDashboard(section: .overview)
        AppLifecycleController.shared.requestOpenMainWindow(forReopen: false)
    }

    @objc func openSettings() {
        AppLifecycleController.shared.requestOpenSettings()
    }
}

#if DEBUG
// MARK: - Mocks for Previews

extension TetherAppModel {
    public static func mock() -> TetherAppModel {
        let model = TetherAppModel(isMock: true)
        model.isRunning = true
        model.connectedDevices = [.mockConnectedPhone(), .mockConnectedTablet()]
        model.availableDevices = [.mockAvailablePhone()]
        model.offlineDevices = [.mockOfflinePhone()]
        model.selectedDeviceId = "mock_phone"
        return model
    }

    public static func mockEmpty() -> TetherAppModel {
        let model = TetherAppModel(isMock: true)
        model.isRunning = true
        return model
    }

    public static func mockPairRequest() -> TetherAppModel {
        let model = TetherAppModel.mock()
        model.incomingPairRequest = PairRequestViewModel(
            id: "pair_req_dev",
            deviceName: "Nothing Phone (2)",
            deviceType: .phone,
            fingerprint: "a4:1f:9c:22:7e:d0:4b:88:13:6a:f2:e5:90:3c:7d:01:bb:48:c6:5e:09:d7:21:f3:6e:84:a0:55:cd:12:9b:3f"
        )
        return model
    }
}
#endif
