//
//  TetherMessagesApp.swift
//  TetherMessages
//
//  Dedicated Dock-resident macOS companion messaging app powered by Tether's
//  authoritative background backend over authenticated local Unix socket IPC.
//

import AppKit
import Foundation
import SwiftUI

@main
struct TetherMessagesApp: App {
    @NSApplicationDelegateAdaptor(TetherMessagesDelegate.self) private var delegate
    @State private var model = CompanionMessagesModel.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        let _ = configureBridges()

        Window("Tether Messages", id: "messages") {
            CompanionMessagesView(model: model)
        }
        .defaultSize(width: 860, height: 640)
        .defaultLaunchBehavior(delegate.launchedAtLogin ? .suppressed : .presented)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Message") {
                    model.startComposing()
                    delegate.openMainWindow()
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(model.selectedDevice == nil)
            }

            CommandMenu("Messages") {
                Button("Refresh Messages") {
                    model.refreshMessages()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.selectedDevice == nil || model.connectionState != .connected)

                Divider()

                Toggle("Launch Tether Messages at Login", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))

                Divider()

                Button("Open Tether Dashboard") {
                    model.openTetherDashboard()
                }

                Button("Tether Settings…") {
                    model.openTetherSettings()
                }
            }
        }
    }

    private func configureBridges() {
        let openWin = openWindow
        DispatchQueue.main.async {
            if delegate.openWindowAction == nil {
                delegate.openWindowAction = {
                    openWin(id: "messages")
                }
            }
            if model.onActivateWindow == nil {
                model.onActivateWindow = {
                    delegate.openMainWindow()
                }
            }
        }
    }
}
