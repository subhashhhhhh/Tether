//
//  CompanionMessagesView.swift
//  TetherMessages
//
//  Dedicated native macOS 2-column messaging window for Tether Messages.app.
//

import AppKit
import Foundation
import SwiftUI

struct CompanionMessagesView: View {
    @Bindable var model: CompanionMessagesModel
    @State private var draftsByThread: [String: String] = [:]
    @State private var selectedSIMId: Int64?
    @FocusState private var isComposerFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            statusBanner

            if model.connectedDevices.isEmpty {
                ContentUnavailableView {
                    Label("No Connected Phone", systemImage: "iphone.slash")
                } description: {
                    Text(model.connectionState == .backendStoppedByUser
                         ? "Start Tether in the menu bar to connect your paired phone."
                         : "Connect your paired Android phone to Tether to view and send messages.")
                } actions: {
                    if model.connectionState == .backendStoppedByUser {
                        Button("Start Tether") { model.startTetherBackendAndReconnect() }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button("Open Tether") { model.openTetherDashboard() }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    sidebar
                        .frame(width: 280)
                    Divider()
                    detailPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(CompanionWindowVisibilityObserver(model: model))
        .frame(minWidth: 720, minHeight: 500)
    }

    @ViewBuilder
    private var statusBanner: some View {
        switch model.connectionState {
        case .connected:
            EmptyView()
        case .connecting, .launchingBackend:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(model.connectionState == .launchingBackend ? "Starting Tether backend…" : "Connecting to Tether…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)
            Divider()
        case .backendStoppedByUser:
            HStack(spacing: 10) {
                Image(systemName: "power.circle")
                    .foregroundStyle(.secondary)
                Text("Tether backend isn't running.")
                    .font(.callout)
                Spacer()
                Button("Start Tether") { model.startTetherBackendAndReconnect() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)
            Divider()
        case .disconnected(let reason):
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Text("Disconnected: \(reason)")
                    .font(.callout)
                    .lineLimit(1)
                Spacer()
                Button("Reconnect") { model.startTetherBackendAndReconnect() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)
            Divider()
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            if model.connectedDevices.count > 1 {
                HStack {
                    Picker("Device", selection: $model.selectedDeviceId) {
                        ForEach(model.connectedDevices) { dev in
                            Text(dev.name).tag(Optional(dev.id))
                        }
                    }
                    .labelsHidden()
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.top, 10)
            }

            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search", text: $model.searchText)
                        .textFieldStyle(.plain)
                    if !model.searchText.isEmpty {
                        Button("Clear", systemImage: "xmark.circle.fill") { model.searchText = "" }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.quaternary.opacity(0.6), in: .capsule)

                Button("New Message", systemImage: "square.and.pencil", action: model.startComposing)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .font(.title3)
                    .help("New Message (⌘N)")
            }
            .padding(10)

            List(selection: $model.selectedThreadId) {
                if model.isComposing {
                    HStack(spacing: 10) {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.tint)
                            .frame(width: 36, height: 36)
                            .background(.tint.opacity(0.15), in: .circle)
                        Text("New Message")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .tag(CompanionMessagesModel.draftThreadTag)
                }

                ForEach(model.threadsForSelectedDevice, id: \.threadId) { thread in
                    CompanionThreadRow(thread: thread)
                        .tag(thread.threadId)
                }
            }
            .id(model.selectedDevice?.id)
            .listStyle(.inset)
            .scrollContentBackground(.hidden)

            Divider()

            HStack(spacing: 5) {
                Image(systemName: "info.circle")
                    .font(.caption2)
                Text(model.snapshot.unreadSummary.accuracyRaw == "partial"
                     ? "Read status is tracked on this Mac · Estimate"
                     : "Read status is tracked on this Mac")
                    .font(.caption2)
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .help("Android does not allow KDE Connect to mark SMS conversations as read on your phone.")
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if model.isComposing {
            CompanionNewConversationView(model: model)
        } else if let thread = model.selectedThread {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    CompanionAvatar(name: thread.displayTitle, size: 28)
                    Text(thread.displayTitle)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise", action: model.refreshMessages)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Refresh Messages (⌘R)")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                Divider()

                CompanionMessageList(
                    thread: thread,
                    pending: model.pendingOutgoing.filter {
                        $0.deviceId == thread.deviceId && $0.threadId == thread.threadId
                    },
                    onLoadEarlier: model.loadEarlierMessages,
                    onRequestAttachment: model.requestAttachment,
                    onRetryPending: model.retryPendingSend,
                    onDismissPending: model.dismissPendingSend
                )
                .id(thread.id)

                composerBar(
                    isEnabled: !thread.addresses.isEmpty && model.connectionState == .connected,
                    thread: thread
                ) { text, sim in
                    model.sendMessage(body: text, to: thread.addresses, threadId: thread.threadId, subId: sim)
                }
            }
        } else {
            ContentUnavailableView("No Conversation Selected", systemImage: "bubble.left.and.bubble.right")
        }
    }

    private func composerBar(
        isEnabled: Bool,
        thread: CompanionConversationDTO,
        send: @escaping (String, Int64?) -> Void
    ) -> some View {
        let draftBinding = Binding<String>(
            get: { draftsByThread[thread.id, default: ""] },
            set: { draftsByThread[thread.id] = $0 }
        )
        let currentDraft = draftsByThread[thread.id, default: ""]

        return HStack(alignment: .bottom, spacing: 8) {
            TextField("Text Message", text: draftBinding, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .focused($isComposerFocused)
                .onSubmit { submit(threadId: thread.id, isEnabled: isEnabled, send: send) }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.quaternary.opacity(0.6), in: .capsule)
                .contentShape(.capsule)
                .simultaneousGesture(TapGesture().onEnded { isComposerFocused = true })

            HStack(alignment: .center, spacing: 8) {
                if let sims = model.selectedDevice?.sims, sims.count > 1 {
                    Menu {
                        Picker("Send From", selection: $selectedSIMId) {
                            ForEach(sims) { sim in
                                Text("\(sim.displayName) · \(sim.networkType)").tag(Optional(sim.id))
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Label(
                            sims.first { $0.id == selectedSIMId }?.displayName ?? "SIM",
                            systemImage: "simcard"
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                Button("Send", systemImage: "arrow.up.circle.fill") {
                    submit(threadId: thread.id, isEnabled: isEnabled, send: send)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .font(.title)
                .foregroundStyle(.tint)
                .disabled(!isEnabled || currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.bottom, 3.5)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .onChange(of: thread.threadId, initial: true) {
            selectedSIMId = model.defaultSIMId(for: thread)
        }
    }

    private func submit(threadId: String, isEnabled: Bool, send: (String, Int64?) -> Void) {
        let trimmed = draftsByThread[threadId, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEnabled, !trimmed.isEmpty else { return }
        let simsCount = model.selectedDevice?.sims.count ?? 0
        send(trimmed, simsCount > 1 ? selectedSIMId : nil)
        draftsByThread[threadId] = ""
        isComposerFocused = true
    }
}

private struct CompanionThreadRow: View {
    let thread: CompanionConversationDTO

    private var formattedDate: String {
        guard thread.lastTimestampMs > 0 else { return "" }
        let date = Date(timeIntervalSince1970: Double(thread.lastTimestampMs) / 1000.0)
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if cal.isDateInYesterday(date) {
            return "Yesterday"
        }
        if let days = cal.dateComponents([.day], from: date, to: .now).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(date: .numeric, time: .omitted)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            CompanionAvatar(name: thread.displayTitle, size: 36)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(thread.displayTitle)
                        .fontWeight(thread.unreadCount > 0 ? .semibold : .regular)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(formattedDate)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .top) {
                    Text(thread.snippet)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if thread.unreadCount > 0 {
                        Circle()
                            .fill(.tint)
                            .frame(width: 8, height: 8)
                            .padding(.top, 4)
                            .accessibilityLabel("\(thread.unreadCount) unread")
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

private struct CompanionMessageList: View {
    let thread: CompanionConversationDTO
    let pending: [PendingOutgoingMessage]
    let onLoadEarlier: () -> Void
    let onRequestAttachment: (Int64, String) -> Void
    let onRetryPending: (UUID) -> Void
    let onDismissPending: (UUID) -> Void

    private struct DayGroup: Identifiable {
        let day: Date
        var messages: [CompanionMessageDTO]
        var id: Date { day }
    }

    private var days: [DayGroup] {
        let cal = Calendar.current
        var result: [DayGroup] = []
        for message in thread.messages.sorted(by: { $0.timestampMs < $1.timestampMs }) {
            let date = Date(timeIntervalSince1970: Double(message.timestampMs) / 1000.0)
            let day = cal.startOfDay(for: date)
            if result.last?.day == day {
                result[result.count - 1].messages.append(message)
            } else {
                result.append(DayGroup(day: day, messages: [message]))
            }
        }
        return result
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                Button("Load Earlier Messages", action: onLoadEarlier)
                    .buttonStyle(.link)
                    .font(.callout)
                    .padding(.top, 12)

                ForEach(days) { group in
                    Text(group.day.formatted(date: .complete, time: .omitted))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 14)
                        .padding(.bottom, 6)
                    ForEach(group.messages) { msg in
                        CompanionMessageBubble(message: msg, onRequestAttachment: onRequestAttachment)
                    }
                }

                ForEach(pending) { item in
                    CompanionPendingBubble(
                        item: item,
                        onRetry: { onRetryPending(item.id) },
                        onDismiss: { onDismissPending(item.id) }
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .defaultScrollAnchor(.bottom)
    }
}

private struct CompanionMessageBubble: View {
    let message: CompanionMessageDTO
    let onRequestAttachment: (Int64, String) -> Void

    var body: some View {
        HStack {
            if message.isOutgoing { Spacer(minLength: 80) }

            VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 6) {
                ForEach(message.attachments) { att in
                    if let path = att.localFilePath,
                       att.isImage,
                       let nsImage = NSImage(contentsOfFile: path) {
                        Image(nsImage: nsImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 260, maxHeight: 220)
                            .clipShape(.rect(cornerRadius: 12, style: .continuous))
                    } else {
                        Button {
                            onRequestAttachment(att.partId, att.uniqueIdentifier)
                        } label: {
                            Label(
                                att.localFilePath != nil ? "Saved Attachment" : "Download Attachment",
                                systemImage: "paperclip"
                            )
                            .font(.caption)
                        }
                        .buttonStyle(.borderless)
                    }
                }

                if !message.body.isEmpty {
                    Text(message.body)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .foregroundStyle(message.isOutgoing ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(
                message.isOutgoing ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.08)),
                in: .rect(cornerRadius: 17, style: .continuous)
            )
            .help(Date(timeIntervalSince1970: Double(message.timestampMs) / 1000.0).formatted(date: .abbreviated, time: .shortened))

            if !message.isOutgoing { Spacer(minLength: 80) }
        }
    }
}

private struct CompanionPendingBubble: View {
    let item: PendingOutgoingMessage
    let onRetry: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack {
                Spacer(minLength: 80)
                Text(item.body)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .foregroundStyle(.white)
                    .background(Color.accentColor.opacity(0.65), in: .rect(cornerRadius: 17, style: .continuous))
            }
            HStack(spacing: 8) {
                Spacer()
                switch item.state {
                case .sending:
                    Text("Sending…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                case .submitted:
                    Text("Sent")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                case .unconfirmed(let reason):
                    Text("Not confirmed: \(reason)")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Button("Retry", action: onRetry)
                        .font(.caption2)
                        .controlSize(.mini)
                    Button("Dismiss", action: onDismiss)
                        .font(.caption2)
                        .buttonStyle(.borderless)
                }
            }
        }
    }
}

private struct CompanionNewConversationView: View {
    @Bindable var model: CompanionMessagesModel

    @State private var query = ""
    @State private var recipient: CompanionContactDTO?
    @State private var draft = ""
    @State private var highlighted = 0
    @FocusState private var isToFocused: Bool
    @FocusState private var isMessageFocused: Bool

    private var suggestions: [CompanionContactDTO] {
        recipient == nil ? CompanionContactSearch.search(query: query, in: model.contactsForSelectedDevice) : []
    }

    private var typedNumber: String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return CompanionContactSearch.numberKey(trimmed) == nil ? nil : trimmed
    }

    private var existingThread: CompanionConversationDTO? {
        guard let recipient else { return nil }
        return model.existingThread(forPhoneNumber: recipient.number)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("To:")
                    .foregroundStyle(.secondary)
                if let recipient {
                    HStack(spacing: 4) {
                        Text(recipient.name.isEmpty ? recipient.number : recipient.name)
                            .lineLimit(1)
                        Button("Remove", systemImage: "xmark.circle.fill") {
                            self.recipient = nil
                            query = ""
                            isToFocused = true
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 6)
                    .padding(.vertical, 3)
                    .background(.tint.opacity(0.15), in: .capsule)
                } else {
                    TextField("Name or phone number", text: $query)
                        .textFieldStyle(.plain)
                        .focused($isToFocused)
                        .onSubmit(choose)
                        .onKeyPress(.downArrow) {
                            highlighted = min(highlighted + 1, max(suggestions.count - 1, 0))
                            return .handled
                        }
                        .onKeyPress(.upArrow) {
                            highlighted = max(highlighted - 1, 0)
                            return .handled
                        }
                }
                Spacer()
                Button("Cancel") { model.cancelComposing() }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 28)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .onExitCommand(perform: model.cancelComposing)

            Divider()

            ZStack(alignment: .topLeading) {
                if let existingThread {
                    CompanionMessageList(
                        thread: existingThread,
                        pending: model.pendingOutgoing.filter {
                            $0.deviceId == existingThread.deviceId && $0.threadId == existingThread.threadId
                        },
                        onLoadEarlier: model.loadEarlierMessages,
                        onRequestAttachment: model.requestAttachment,
                        onRetryPending: model.retryPendingSend,
                        onDismissPending: model.dismissPendingSend
                    )
                } else {
                    Color.clear
                }

                if !suggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(suggestions.enumerated()), id: \.offset) { index, contact in
                            Button {
                                pick(contact)
                            } label: {
                                HStack(spacing: 10) {
                                    CompanionAvatar(name: contact.name, size: 28)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(contact.name).lineLimit(1)
                                        Text(contact.number)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(index == highlighted ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(6)
                    .frame(width: 320)
                    .background(.regularMaterial, in: .rect(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
                    .padding(.leading, 46)
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(alignment: .bottom, spacing: 8) {
                TextField("Text Message", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .focused($isMessageFocused)
                    .onSubmit(submitNew)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.quaternary.opacity(0.6), in: .capsule)
                    .contentShape(.capsule)
                    .simultaneousGesture(TapGesture().onEnded { isMessageFocused = true })

                Button("Send", systemImage: "arrow.up.circle.fill", action: submitNew)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .font(.title)
                    .foregroundStyle(.tint)
                    .disabled(recipient == nil || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .onAppear { isToFocused = true }
    }

    private func choose() {
        if suggestions.indices.contains(highlighted) {
            pick(suggestions[highlighted])
        } else if let typedNumber {
            pick(CompanionContactDTO(name: "", number: typedNumber))
        }
    }

    private func pick(_ chosen: CompanionContactDTO) {
        recipient = chosen
        query = ""
        isMessageFocused = true
    }

    private func submitNew() {
        guard let recipient else { return }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        model.sendMessage(
            body: trimmed,
            to: [recipient.number],
            threadId: existingThread?.threadId,
            subId: model.defaultSIMId(for: existingThread)
        )
        draft = ""
    }
}

private struct CompanionAvatar: View {
    let name: String
    var size: CGFloat = 32

    private var initials: String {
        let letters = name
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .prefix(2)
            .compactMap(\.first)
        return letters.isEmpty ? "#" : String(letters).uppercased()
    }

    private var isPhoneNumber: Bool {
        name.first?.isNumber == true || name.hasPrefix("+")
    }

    var body: some View {
        Circle()
            .fill(Color.gray.gradient)
            .frame(width: size, height: size)
            .overlay {
                if isPhoneNumber {
                    Image(systemName: "person.fill")
                        .font(.system(size: size * 0.44, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                } else {
                    Text(initials)
                        .font(.system(size: size * 0.4, weight: .medium, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
            .accessibilityHidden(true)
    }
}

private struct CompanionWindowVisibilityObserver: NSViewRepresentable {
    let model: CompanionMessagesModel

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onChange = { [weak view] window in
            let delegate = NSApp.delegate as? TetherMessagesDelegate
            if let window, delegate?.mainWindow !== window {
                delegate?.mainWindow = window
                delegate?.onWindowVisibilityMaybeChanged = { [weak view] in
                    view?.evaluate()
                }
            }
            let active = NSApp.isActive
                && (window?.isVisible == true)
                && (window?.isMiniaturized == false)
                && (window?.isKeyWindow == true)
            if model.isWindowActivelyViewed != active {
                model.isWindowActivelyViewed = active
            }
        }
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.evaluate()
    }

    final class ObserverView: NSView {
        var onChange: ((NSWindow?) -> Void)?
        nonisolated(unsafe) private var observerTasks: [Task<Void, Never>] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observerTasks.forEach { $0.cancel() }
            observerTasks.removeAll()

            guard let window else {
                onChange?(nil)
                return
            }

            let names: [Notification.Name] = [
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
                NSWindow.willCloseNotification
            ]
            for name in names {
                let task = Task { @MainActor [weak self, weak window] in
                    guard let window else { return }
                    for await _ in NotificationCenter.default.notifications(named: name, object: window) {
                        guard !Task.isCancelled else { break }
                        self?.evaluate()
                    }
                }
                observerTasks.append(task)
            }
            for appNotif in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
                let task = Task { @MainActor [weak self] in
                    for await _ in NotificationCenter.default.notifications(named: appNotif) {
                        guard !Task.isCancelled else { break }
                        self?.evaluate()
                    }
                }
                observerTasks.append(task)
            }
            evaluate()
        }

        @MainActor
        func evaluate() {
            onChange?(window)
        }

        deinit {
            observerTasks.forEach { $0.cancel() }
        }
    }
}
