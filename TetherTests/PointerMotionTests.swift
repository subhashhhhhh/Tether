//
//  PointerMotionTests.swift
//  TetherTests
//

import CoreGraphics
import Foundation
import Testing
@testable import Tether

struct PointerTrackerTests {
    let screen = [CGRect(x: 0, y: 0, width: 1440, height: 900)]

    /// macOS reports the cursor on whole pixels. Before the tracker, small
    /// steps down or right rounded away while steps up or left still moved.
    @Test func smallStepsAddUpTheSameInEveryDirection() {
        var tracker = PointerTracker()
        var system = CGPoint(x: 700, y: 450)
        for _ in 0..<10 {
            let target = tracker.move(from: system, dx: 0.4, dy: 0.4, displays: screen)
            system = CGPoint(x: target.x.rounded(.down), y: target.y.rounded(.down))
        }
        #expect(abs(tracker.position!.x - 704) < 0.0001)
        #expect(abs(tracker.position!.y - 454) < 0.0001)

        for _ in 0..<10 {
            let target = tracker.move(from: system, dx: -0.4, dy: -0.4, displays: screen)
            system = CGPoint(x: target.x.rounded(.down), y: target.y.rounded(.down))
        }
        #expect(abs(tracker.position!.x - 700) < 0.0001)
        #expect(abs(tracker.position!.y - 450) < 0.0001)
    }

    @Test func followsTheMacsOwnMouse() {
        var tracker = PointerTracker()
        _ = tracker.move(from: CGPoint(x: 100, y: 100), dx: 0.5, dy: 0, displays: screen)
        // The Mac's mouse has since moved the pointer across the screen.
        let target = tracker.move(from: CGPoint(x: 900, y: 300), dx: 1, dy: 1, displays: screen)
        #expect(target == CGPoint(x: 901, y: 301))
    }

    /// Pushing against the bottom edge has to reach the last row of pixels,
    /// where a hidden Dock appears.
    @Test func staysOnScreenAndReachesTheEdges() {
        var tracker = PointerTracker()
        let bottom = tracker.move(from: CGPoint(x: 700, y: 890), dx: 0, dy: 50, displays: screen)
        #expect(bottom == CGPoint(x: 700, y: 899))
        let corner = tracker.move(from: CGPoint(x: 5, y: 5), dx: -40, dy: -40, displays: screen)
        #expect(corner == .zero)
    }

    @Test func crossesBetweenScreens() {
        let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 1440, y: -200, width: 1920, height: 1080)]
        var tracker = PointerTracker()
        // Onto the second screen.
        #expect(tracker.move(from: CGPoint(x: 1430, y: 100), dx: 30, dy: 0, displays: screens) == CGPoint(x: 1460, y: 100))
        // Above the first screen but beside the taller second one: the nearest
        // point on either screen.
        #expect(PointerTracker.clamp(CGPoint(x: 1000, y: -100), to: screens) == CGPoint(x: 1000, y: 0))
    }
}

struct SubpixelAccumulatorTests {
    @Test func keepsFractionsOfScrollSteps() {
        var accumulator = SubpixelAccumulator()
        var total: Int32 = 0
        for _ in 0..<12 { total += accumulator.take(dx: 0, dy: 0.25).dy }
        #expect(total == 3)

        var negative: Int32 = 0
        for _ in 0..<12 { negative += accumulator.take(dx: -0.25, dy: 0).dx }
        #expect(negative == -3)
    }
}

struct ScrollMomentumTests {
    @Test func aFlickCoastsInTheSameDirection() {
        var momentum = ScrollMomentum()
        for frame in 0..<6 {
            momentum.record(dx: 0, dy: 20, at: Double(frame) / 60)
        }
        let velocity = momentum.velocity()
        #expect(abs(velocity.dy - 1200) < 1)
        #expect(velocity.dx == 0)

        let steps = ScrollMomentum.coast(from: velocity)
        #expect(!steps.isEmpty)
        #expect(steps.allSatisfy { $0.dy > 0 })
        // Slows down every frame and stops by itself.
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $1.dy < $0.dy })
        #expect(steps.count < 180)
    }

    @Test func aSlowScrollDoesNotCoast() {
        var momentum = ScrollMomentum()
        for frame in 0..<6 {
            momentum.record(dx: 0, dy: 2, at: Double(frame) / 60)
        }
        #expect(momentum.velocity() == .zero)
        #expect(ScrollMomentum.coast(from: .zero).isEmpty)
    }

    /// Only the last moment of the gesture counts: slowing down before
    /// lifting the fingers means little or no coast.
    @Test func onlyRecentStepsCount() {
        var momentum = ScrollMomentum()
        for frame in 0..<10 { momentum.record(dx: 0, dy: 40, at: Double(frame) / 60) }
        for frame in 10..<30 { momentum.record(dx: 0, dy: 1, at: Double(frame) / 60) }
        #expect(momentum.velocity() == .zero)
    }

    @Test func oneOddSampleCannotFlingThePage() {
        var momentum = ScrollMomentum()
        momentum.record(dx: 0, dy: 10, at: 0)
        momentum.record(dx: 0, dy: 5000, at: 0.001)
        let velocity = momentum.velocity()
        #expect(hypot(velocity.dx, velocity.dy) <= ScrollMomentum.maximumSpeed + 0.001)
    }
}

struct ScrollTapGuardTests {
    @Test func ignoresATapRightAfterAScroll() {
        var guardrail = ScrollTapGuard()
        #expect(!guardrail.shouldIgnoreTap(at: 10))
        guardrail.scrolled(at: 10)
        #expect(guardrail.shouldIgnoreTap(at: 10.15))
        #expect(!guardrail.shouldIgnoreTap(at: 10.5))
    }
}
