import Foundation

/// Frame-rate-independent scroll glide physics for mouse wheels.
/// Turns stepped wheel notches into crisp, weighted high-refresh glides with instant direction reversal and exact pixel conservation.
package struct ScrollGlide: Equatable, Sendable {
    /// Target points left to travel on each axis.
    package private(set) var remainingX: Double = 0
    package private(set) var remainingY: Double = 0
    /// Fractional points carried between frames so integer pixel steps never lose distance or oscillate.
    private var carryX: Double = 0
    private var carryY: Double = 0
    /// Smoothed decay time constant (seconds). Short for single clicks, slightly longer for rapid flicks.
    private var tau: Double = Self.baseTau
    /// Timestamp (seconds) of the previous wheel impulse, for flick momentum detection.
    private var lastImpulse: Double = -.infinity
    /// Current flick streak intensity in `0...1`.
    private var momentum: Double = 0

    /// Base points per discrete line step (WebKit's default line step is 40 pt).
    package static let pointsPerLine = 46.0
    /// Crisp settling time constant for single deliberate notches (~290 ms to 98% settled).
    package static let baseTau = 0.072
    /// Extended settling time constant during fast consecutive flicks (~420 ms to 98% settled).
    package static let flickTau = 0.105
    /// Threshold below which remaining travel flushes cleanly and stops the display link.
    package static let stopThreshold = 0.25

    package var isActive: Bool {
        abs(remainingX) >= Self.stopThreshold || abs(remainingY) >= Self.stopThreshold || abs(carryX) >= 0.5 || abs(carryY) >= 0.5
    }

    package init() {}

    /// Adds a mouse-wheel impulse. `precise` is true when deltas are already in points (Hi-Res wheel), false when in lines.
    package mutating func add(deltaX: Double, deltaY: Double, precise: Bool, at now: Double) {
        let scale = precise ? 1.15 : Self.pointsPerLine
        var dx = deltaX * scale
        var dy = deltaY * scale

        let reversedX = dx != 0 && remainingX != 0 && (dx > 0) != (remainingX > 0)
        let reversedY = dy != 0 && remainingY != 0 && (dy > 0) != (remainingY > 0)
        if reversedX {
            remainingX = 0
            carryX = 0
        }
        if reversedY {
            remainingY = 0
            carryY = 0
        }

        let gap = now - lastImpulse
        if reversedX || reversedY || gap > 0.22 || gap < 0 {
            momentum = 0
        } else {
            // Rapid consecutive wheel notches build a smooth, bounded flywheel boost.
            let closeness = max(0, min(1, (0.20 - gap) / 0.16))
            momentum = min(1, momentum * 0.65 + closeness * 0.45)
        }
        lastImpulse = now

        let boost = 1.0 + momentum * 1.15
        dx *= boost
        dy *= boost

        remainingX += dx
        remainingY += dy
        tau = Self.baseTau + (Self.flickTau - Self.baseTau) * momentum
    }

    /// Advances the glide by `dt` seconds and returns the integer point deltas to dispatch on this display frame.
    package mutating func step(dt rawDT: Double) -> (dx: Int, dy: Int) {
        guard isActive else { return (0, 0) }
        let dt = min(max(rawDT, 1.0 / 480.0), 0.05)
        let factor = 1.0 - exp(-dt / tau)

        let moveX = consume(&remainingX, carry: &carryX, factor: factor)
        let moveY = consume(&remainingY, carry: &carryY, factor: factor)

        // Gradually relax tau back toward the crisp baseline as the glide finishes.
        if !isActive {
            reset()
        } else {
            tau = Self.baseTau + (tau - Self.baseTau) * exp(-dt / 0.25)
        }
        return (moveX, moveY)
    }

    /// Immediately halts any in-flight glide.
    package mutating func reset() {
        remainingX = 0
        remainingY = 0
        carryX = 0
        carryY = 0
        tau = Self.baseTau
        momentum = 0
    }

    private func consume(_ remaining: inout Double, carry: inout Double, factor: Double) -> Int {
        if abs(remaining) < Self.stopThreshold {
            let total = remaining + carry
            remaining = 0
            carry = 0
            return abs(total) >= 0.5 ? Int(total.rounded()) : 0
        }
        let delta = remaining * factor
        remaining -= delta
        let total = delta + carry
        let whole = total.rounded(.towardZero)
        carry = total - whole
        return Int(whole)
    }
}
