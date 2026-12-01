//
//  InputSynthesizer.swift
//  Tether
//
//  Synthesizes mouse and keyboard events using CoreGraphics.
//  Direct port of upstream macOS remote input (macosremoteinput.mm).
//

import Foundation
import CoreGraphics
import ApplicationServices
import Carbon.HIToolbox
import AppKit

public final class InputSynthesizer: @unchecked Sendable {
    public static let shared = InputSynthesizer()

    private let lock = NSLock()
    private var isLeftButtonPressed = false

    // Touchpad state. Packets arrive on the main actor, and the timers below
    // run there too.
    private var pointer = PointerTracker()
    private var scrollRemainder = SubpixelAccumulator()
    private var momentum = ScrollMomentum()
    private var tapGuard = ScrollTapGuard()
    /// True between the first scroll step of a gesture and its end.
    private var isScrolling = false
    private var liftTimer: Timer?
    private var coastTimer: Timer?

    /// Upstream SpecialKeysMap table verbatim (macosremoteinput.mm:16-50)
    private static let specialKeysMap: [CGKeyCode] = [
        0,                                      // 0: Invalid
        CGKeyCode(kVK_Delete),                  // 1
        CGKeyCode(kVK_Tab),                     // 2
        CGKeyCode(kVK_Return),                  // 3
        CGKeyCode(kVK_LeftArrow),               // 4
        CGKeyCode(kVK_UpArrow),                 // 5
        CGKeyCode(kVK_RightArrow),              // 6
        CGKeyCode(kVK_DownArrow),               // 7
        CGKeyCode(kVK_PageUp),                  // 8
        CGKeyCode(kVK_PageDown),                // 9
        CGKeyCode(kVK_Home),                    // 10
        CGKeyCode(kVK_End),                     // 11
        CGKeyCode(kVK_Return),                  // 12
        CGKeyCode(kVK_ForwardDelete),           // 13
        CGKeyCode(kVK_Escape),                  // 14
        0,                                      // 15
        0,                                      // 16
        CGKeyCode(kVK_Control),                 // 17
        CGKeyCode(kVK_Option),                  // 18
        CGKeyCode(kVK_Shift),                   // 19
        CGKeyCode(kVK_Command),                 // 20
        CGKeyCode(kVK_F1),                      // 21
        CGKeyCode(kVK_F2),                      // 22
        CGKeyCode(kVK_F3),                      // 23
        CGKeyCode(kVK_F4),                      // 24
        CGKeyCode(kVK_F5),                      // 25
        CGKeyCode(kVK_F6),                      // 26
        CGKeyCode(kVK_F7),                      // 27
        CGKeyCode(kVK_F8),                      // 28
        CGKeyCode(kVK_F9),                      // 29
        CGKeyCode(kVK_F10),                     // 30
        CGKeyCode(kVK_F11),                     // 31
        CGKeyCode(kVK_F12),                     // 32
    ]

    private init() {}

    /// Checks if accessibility permission is granted to synthesize events.
    public var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// Prompts the user to grant accessibility permission in System Settings.
    public func promptAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Opens System Settings -> Privacy & Security -> Accessibility
    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Handles a kdeconnect.mousepad.request packet and synthesizes events.
    @discardableResult
    public func handlePacket(_ packet: NetworkPacket) -> Bool {
        guard isAccessibilityTrusted else {
            TetherLog("[InputSynthesizer] Dropped event: Accessibility permission not granted")
            return false
        }

        let dx = packet.double(for: "dx")
        let dy = packet.double(for: "dy")
        let x = packet.has("x") ? packet.double(for: "x") : nil
        let y = packet.has("y") ? packet.double(for: "y") : nil

        let isSingleClick = packet.bool(for: "singleclick")
        let isDoubleClick = packet.bool(for: "doubleclick")
        let isMiddleClick = packet.bool(for: "middleclick")
        let isRightClick = packet.bool(for: "rightclick")
        let isSingleHold = packet.bool(for: "singlehold")
        let isSingleRelease = packet.bool(for: "singlerelease")
        let isScroll = packet.bool(for: "scroll")
        let key = packet.string(for: "key") ?? ""
        let specialKey = packet.int(for: "specialKey")
        let validSpecialKey = (specialKey > 0 && specialKey < Self.specialKeysMap.count)

        if isSingleClick || isDoubleClick || isMiddleClick || isRightClick ||
            isSingleHold || isSingleRelease || isScroll || !key.isEmpty || validSpecialKey {

            let currentPoint = currentMousePosition()

            if (isSingleClick || isDoubleClick) && tapGuard.shouldIgnoreTap(at: ProcessInfo.processInfo.systemUptime) {
                // The second finger of a two-finger scroll leaving the glass.
                return true
            }

            // Anything but more scrolling stops a coasting scroll, the way
            // touching a trackpad does.
            if !isScroll { stopScrolling() }

            if isSingleClick {
                postMouseEvent(type: .leftMouseDown, point: currentPoint, button: .left)
                postMouseEvent(type: .leftMouseUp, point: currentPoint, button: .left)
                lock.withLock { self.isLeftButtonPressed = false }
            } else if isDoubleClick {
                // First click
                postMouseEvent(type: .leftMouseDown, point: currentPoint, button: .left)
                postMouseEvent(type: .leftMouseUp, point: currentPoint, button: .left)

                // Second click with click state = 2
                if let eventDown = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: currentPoint, mouseButton: .left) {
                    eventDown.setIntegerValueField(.mouseEventClickState, value: 2)
                    eventDown.post(tap: .cghidEventTap)
                }
                if let eventUp = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: currentPoint, mouseButton: .left) {
                    eventUp.setIntegerValueField(.mouseEventClickState, value: 2)
                    eventUp.post(tap: .cghidEventTap)
                }
                lock.withLock { self.isLeftButtonPressed = false }
            } else if isMiddleClick {
                postMouseEvent(type: .otherMouseDown, point: currentPoint, button: .center)
                postMouseEvent(type: .otherMouseUp, point: currentPoint, button: .center)
            } else if isRightClick {
                postMouseEvent(type: .rightMouseDown, point: currentPoint, button: .right)
                postMouseEvent(type: .rightMouseUp, point: currentPoint, button: .right)
            } else if isSingleHold {
                postMouseEvent(type: .leftMouseDown, point: currentPoint, button: .left)
                lock.withLock { self.isLeftButtonPressed = true }
            } else if isSingleRelease {
                postMouseEvent(type: .leftMouseUp, point: currentPoint, button: .left)
                lock.withLock { self.isLeftButtonPressed = false }
            } else if isScroll {
                scroll(dx: dx, dy: dy)
            } else if !key.isEmpty || validSpecialKey {
                let ctrl = packet.bool(for: "ctrl") ?? false
                let alt = packet.bool(for: "alt") ?? false
                let shift = packet.bool(for: "shift") ?? false
                let superKey = packet.bool(for: "super") ?? false

                // Press modifiers
                if ctrl { postKeyEvent(keyCode: CGKeyCode(kVK_Control), isDown: true) }
                if alt { postKeyEvent(keyCode: CGKeyCode(kVK_Option), isDown: true) }
                if shift { postKeyEvent(keyCode: CGKeyCode(kVK_Shift), isDown: true) }
                if superKey { postKeyEvent(keyCode: CGKeyCode(kVK_Command), isDown: true) }

                if validSpecialKey {
                    let code = Self.specialKeysMap[specialKey]
                    postKeyEvent(keyCode: code, isDown: true)
                    postKeyEvent(keyCode: code, isDown: false)
                } else {
                    for char in key.utf16 {
                        var unichar = char
                        if let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true) {
                            event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unichar)
                            event.post(tap: .cgSessionEventTap)
                        }
                    }
                }

                // Release modifiers in reverse order
                if superKey { postKeyEvent(keyCode: CGKeyCode(kVK_Command), isDown: false) }
                if shift { postKeyEvent(keyCode: CGKeyCode(kVK_Shift), isDown: false) }
                if alt { postKeyEvent(keyCode: CGKeyCode(kVK_Option), isDown: false) }
                if ctrl { postKeyEvent(keyCode: CGKeyCode(kVK_Control), isDown: false) }
            }
        } else {
            // Mouse move / drag event
            if dx != 0 || dy != 0 {
                stopScrolling()
                let target = pointer.move(from: currentMousePosition(), dx: dx, dy: dy, displays: Self.displayBounds())
                moveMouse(to: target, dx: dx, dy: dy)
            } else if let x = x, let y = y {
                stopScrolling()
                let current = currentMousePosition()
                let target = pointer.jump(to: CGPoint(x: CGFloat(x), y: CGFloat(y)), displays: Self.displayBounds())
                moveMouse(to: target, dx: target.x - current.x, dy: target.y - current.y)
            }
        }

        return true
    }

    // MARK: - Event Helpers

    private func currentMousePosition() -> CGPoint {
        // CGEvent(source: nil)?.location gives global screen coordinates where (0,0) is top-left
        if let event = CGEvent(source: nil) {
            return event.location
        }
        return .zero
    }

    /// Moves the pointer the way a mouse does: a mouse-moved (or dragged)
    /// event carrying how far it went. Warping the cursor instead put it in
    /// the right place without telling anything it had moved, so cursor
    /// shapes didn't change over window edges or links and a hidden Dock
    /// never appeared.
    private func moveMouse(to point: CGPoint, dx: Double, dy: Double) {
        let isDragging = lock.withLock { self.isLeftButtonPressed }
        // When the button is held, a dragged event is what selects text and moves windows.
        let type: CGEventType = isDragging ? .leftMouseDragged : .mouseMoved
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded()))
        event.post(tap: .cghidEventTap)
    }

    /// Every screen, in the global coordinates mouse events use.
    private static func displayBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return [] }
        return displays.prefix(Int(count)).map(CGDisplayBounds)
    }

    // MARK: - Scrolling

    /// One scroll step from the phone, posted as part of a trackpad-style
    /// gesture so apps scroll smoothly and can coast after it.
    private func scroll(dx: Double, dy: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        if coastTimer != nil {
            // Fingers back on the glass while the page coasts: stop it first.
            coastTimer?.invalidate()
            coastTimer = nil
            postScroll(dx: 0, dy: 0, momentum: .end)
        }
        tapGuard.scrolled(at: now)
        momentum.record(dx: dx, dy: dy, at: now)

        let step = scrollRemainder.take(dx: dx, dy: dy)
        postScroll(dx: step.dx, dy: step.dy, phase: isScrolling ? .changed : .began)
        isScrolling = true

        // The phone doesn't say when the fingers lift; a pause means they did.
        liftTimer?.invalidate()
        liftTimer = Self.schedule(after: ScrollMomentum.liftDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fingersLifted() }
        }
    }

    private func fingersLifted() {
        liftTimer = nil
        guard isScrolling else { return }
        isScrolling = false
        postScroll(dx: 0, dy: 0, phase: .ended)
        let velocity = momentum.velocity()
        momentum.reset()
        coast(ScrollMomentum.coast(from: velocity))
    }

    /// Posts the coasting steps one frame at a time.
    private func coast(_ steps: [CGVector]) {
        guard !steps.isEmpty else { return }
        var remaining = steps[...]
        var accumulator = SubpixelAccumulator()
        var first = true
        coastTimer = Self.schedule(after: ScrollMomentum.frameInterval, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                guard let step = remaining.popFirst() else {
                    self.postScroll(dx: 0, dy: 0, momentum: .end)
                    timer.invalidate()
                    self.coastTimer = nil
                    return
                }
                let whole = accumulator.take(dx: step.dx, dy: step.dy)
                self.postScroll(dx: whole.dx, dy: whole.dy, momentum: first ? .begin : .continuous)
                first = false
            }
        }
    }

    /// A main run loop timer that also fires while a menu is open or a
    /// window is being dragged.
    private static func schedule(after interval: TimeInterval, repeats: Bool, _ block: @escaping @Sendable (Timer) -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: repeats, block: block)
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    /// Ends a scroll in progress or a coast at once: the fingers came back.
    private func stopScrolling() {
        liftTimer?.invalidate()
        liftTimer = nil
        if isScrolling {
            isScrolling = false
            postScroll(dx: 0, dy: 0, phase: .ended)
        }
        if coastTimer != nil {
            coastTimer?.invalidate()
            coastTimer = nil
            postScroll(dx: 0, dy: 0, momentum: .end)
        }
        momentum.reset()
        scrollRemainder.reset()
    }

    /// kCGScrollPhase* values.
    private enum ScrollPhase: Int64 {
        case began = 1, changed = 2, ended = 4
    }

    /// kCGMomentumScrollPhase* values.
    private enum MomentumPhase: Int64 {
        case begin = 1, continuous = 2, end = 3
    }

    /// Posts a scroll of `dx`, `dy` as the phone measures it: dy is vertical,
    /// and dx runs the opposite way to the horizontal wheel.
    private func postScroll(dx: Int32, dy: Int32, phase: ScrollPhase? = nil, momentum: MomentumPhase? = nil) {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: -dx, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        if let phase { event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue) }
        if let momentum { event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum.rawValue) }
        event.post(tap: .cghidEventTap)
    }

    private func postMouseEvent(type: CGEventType, point: CGPoint, button: CGMouseButton) {
        if let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button) {
            event.post(tap: .cghidEventTap)
        }
    }

    private func postKeyEvent(keyCode: CGKeyCode, isDown: Bool) {
        if let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: isDown) {
            event.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Media keys

    enum MediaKey: Int32 {
        case playPause = 16 // NX_KEYTYPE_PLAY
        case next = 17      // NX_KEYTYPE_NEXT
        case previous = 18  // NX_KEYTYPE_PREVIOUS
    }

    /// Presses a media key, as the keyboard's ⏯ ⏭ ⏮ do. Unlike MediaRemote
    /// commands, every player obeys these, Safari included. Returns false
    /// without Accessibility access.
    @discardableResult
    func pressMediaKey(_ key: MediaKey) -> Bool {
        guard isAccessibilityTrusted else { return false }
        for down in [true, false] {
            let event = NSEvent.otherEvent(
                with: .systemDefined, location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00),
                timestamp: 0, windowNumber: 0, context: nil,
                subtype: 8, data1: Int((key.rawValue << 16) | ((down ? 0xa : 0xb) << 8)), data2: -1
            )
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
        return true
    }
}
