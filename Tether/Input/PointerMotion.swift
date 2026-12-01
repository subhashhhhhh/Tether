//
//  PointerMotion.swift
//  Tether
//
//  The arithmetic behind the phone's touchpad, kept apart from CoreGraphics
//  so it can be tested: where the pointer goes, when a scroll coasts, and
//  which taps to ignore.
//

import CoreGraphics
import Foundation

/// Where the pointer goes for each movement the phone sends.
///
/// The phone sends small fractional steps ("move 0.4 px right"). macOS keeps
/// the cursor on whole pixels, so reading the position back and adding the
/// step each time loses the fraction: steps right or down round back to where
/// they started, while steps left or up still move a pixel. The pointer then
/// drifted up and left and felt sluggish the other way. The tracker remembers
/// the exact position it moved to and only takes the system's position again
/// when something else (the Mac's own mouse) has moved the pointer.
nonisolated struct PointerTracker: Sendable {
    /// Exact position after the last move, in global display coordinates.
    private(set) var position: CGPoint?

    /// Farther than this from where the tracker left it, the pointer was moved
    /// by something else.
    static let tolerance: CGFloat = 1.5

    /// Moves by `dx`, `dy` from the pointer's current position, staying on
    /// the screens in `displays`.
    mutating func move(from system: CGPoint, dx: Double, dy: Double, displays: [CGRect]) -> CGPoint {
        var start = system
        if let position, abs(position.x - system.x) <= Self.tolerance, abs(position.y - system.y) <= Self.tolerance {
            start = position
        }
        let target = Self.clamp(CGPoint(x: start.x + dx, y: start.y + dy), to: displays)
        position = target
        return target
    }

    /// Jumps to an absolute position (the presenter's laser pointer).
    mutating func jump(to point: CGPoint, displays: [CGRect]) -> CGPoint {
        let target = Self.clamp(point, to: displays)
        position = target
        return target
    }

    /// The nearest point on any screen. Pressing against the bottom edge must
    /// land on the last row of pixels, where a hidden Dock appears.
    static func clamp(_ point: CGPoint, to displays: [CGRect]) -> CGPoint {
        guard !displays.isEmpty else { return point }
        if displays.contains(where: { $0.contains(point) }) { return point }
        var best = point
        var bestDistance = CGFloat.infinity
        for display in displays where !display.isEmpty {
            let candidate = CGPoint(
                x: min(max(point.x, display.minX), display.maxX - 1),
                y: min(max(point.y, display.minY), display.maxY - 1)
            )
            let distance = hypot(candidate.x - point.x, candidate.y - point.y)
            if distance < bestDistance {
                best = candidate
                bestDistance = distance
            }
        }
        return best
    }
}

/// Keeps the fractions of scroll steps, which are posted in whole pixels.
nonisolated struct SubpixelAccumulator: Sendable {
    private var remainder = CGVector.zero

    /// The whole pixels to post now; the rest carries over.
    mutating func take(dx: Double, dy: Double) -> (dx: Int32, dy: Int32) {
        remainder.dx += dx
        remainder.dy += dy
        let wholeX = remainder.dx.rounded(.towardZero)
        let wholeY = remainder.dy.rounded(.towardZero)
        remainder.dx -= wholeX
        remainder.dy -= wholeY
        return (Int32(clamping: Int(wholeX)), Int32(clamping: Int(wholeY)))
    }

    mutating func reset() { remainder = .zero }
}

/// Inertial scrolling. KDE Connect's touchpad only sends scroll steps while
/// the fingers move, so a flick stopped dead when the fingers lifted. This
/// estimates how fast the fingers were going and lets the page coast to a
/// stop, the way a Mac trackpad does.
nonisolated struct ScrollMomentum: Sendable {
    /// Coasting starts this long after the last step from the phone.
    static let liftDelay: TimeInterval = 0.06
    /// Only the last steps count towards the speed, so slowing down before
    /// lifting the fingers gives a short coast or none.
    static let sampleWindow: TimeInterval = 0.1
    /// Slower than this (points per second), the scroll just stops.
    static let minimumSpeed: Double = 250
    /// Faster than this is clamped, so one odd sample can't send the page flying.
    static let maximumSpeed: Double = 6000
    /// Speed kept from one frame to the next, at 60 frames a second.
    static let friction: Double = 0.95
    static let frameInterval: TimeInterval = 1.0 / 60
    /// A frame that would move less than this ends the coast.
    static let minimumStep: Double = 0.5

    private var samples: [(time: TimeInterval, dx: Double, dy: Double)] = []

    mutating func record(dx: Double, dy: Double, at time: TimeInterval) {
        samples.append((time, dx, dy))
        samples.removeAll { time - $0.time > Self.sampleWindow }
    }

    mutating func reset() { samples.removeAll() }

    /// Points per second, from the steps in the last `sampleWindow`.
    /// Zero when there's too little to go on or it's too slow to coast.
    func velocity() -> CGVector {
        guard samples.count >= 2, let first = samples.first, let last = samples.last else { return .zero }
        // Each step covers the time since the one before it, so the first
        // step's distance happened before the window began.
        let span = max(last.time - first.time, Self.frameInterval)
        let dx = samples.dropFirst().reduce(0) { $0 + $1.dx }
        let dy = samples.dropFirst().reduce(0) { $0 + $1.dy }
        var velocity = CGVector(dx: dx / span, dy: dy / span)
        let speed = hypot(velocity.dx, velocity.dy)
        guard speed >= Self.minimumSpeed else { return .zero }
        if speed > Self.maximumSpeed {
            velocity.dx *= Self.maximumSpeed / speed
            velocity.dy *= Self.maximumSpeed / speed
        }
        return velocity
    }

    /// The steps to post, one per frame, for a coast starting at `velocity`.
    static func coast(from velocity: CGVector) -> [CGVector] {
        var steps: [CGVector] = []
        var step = CGVector(dx: velocity.dx * frameInterval, dy: velocity.dy * frameInterval)
        // Three seconds at most, whatever the numbers say.
        while hypot(step.dx, step.dy) >= minimumStep, steps.count < 180 {
            step.dx *= friction
            step.dy *= friction
            steps.append(step)
        }
        return steps
    }
}

/// Ignores the tap that lifting two fingers unevenly can produce.
///
/// When one finger of a two-finger scroll leaves the glass a moment before the
/// other, the phone sees a one-finger tap and sends a click, which landed as a
/// stray click or double-click on whatever was under the pointer.
nonisolated struct ScrollTapGuard: Sendable {
    static let window: TimeInterval = 0.3
    private var lastScroll: TimeInterval = -.infinity

    mutating func scrolled(at time: TimeInterval) { lastScroll = time }

    func shouldIgnoreTap(at time: TimeInterval) -> Bool {
        time - lastScroll < Self.window
    }
}
