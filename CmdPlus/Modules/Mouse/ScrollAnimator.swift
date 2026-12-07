import Foundation

/// How smooth scrolling feels: how far a notch goes and how the glide moves.
nonisolated struct ScrollProfile: Sendable, Equatable {
    /// Pixels per notch when turning the wheel slowly…
    var minPixels: Double
    /// …and when spinning it fast.
    var maxPixels: Double
    /// Above 0 raises the distance at medium wheel speeds (used for Precision).
    var curvature: Double
    /// Length of the steady part of the glide, for slow and for fast turning.
    var slowSteadyDuration: Double
    var fastSteadyDuration: Double
    /// Deceleration after the steady part: dv/dt = −coefficient · v^exponent (px/s).
    var dragExponent: Double
    var dragCoefficient: Double
    /// Below this speed (px/s) the glide simply stops.
    var stopSpeed: Double

    static func make(smoothness: ScrollSmoothness, speed: ScrollSpeed, precision: Bool) -> ScrollProfile? {
        let index = switch speed { case .low: 0; case .medium: 1; case .high: 2 }
        switch smoothness {
        case .off:
            return nil
        case .regular:
            // Snappy: a short steady move, then a quick physical stop.
            return ScrollProfile(
                minPixels: precision ? 10 : [30, 60, 120][index],
                maxPixels: [90, 120, 180][index],
                curvature: precision ? 0.75 : 0,
                slowSteadyDuration: 0.18, fastSteadyDuration: 0.11,
                dragExponent: 1, dragCoefficient: 23, stopSpeed: 30
            )
        case .high:
            // Long, floaty inertia — like a trackpad flick.
            return ScrollProfile(
                minPixels: precision ? 10 : [60, 90, 150][index],
                maxPixels: [120, 180, 240][index],
                curvature: precision ? 1.25 : 0,
                slowSteadyDuration: 0.22, fastSteadyDuration: 0.22,
                dragExponent: 0.7, dragCoefficient: 40, stopSpeed: 30
            )
        }
    }
}

/// Turns wheel notches into a glide: a steady part, then a physical slow-down.
///
/// - A notch's distance grows with how fast the wheel turns (`ScrollProfile`).
/// - Every notch re-plans the glide so it covers exactly the distance still owed:
///   the steady speed is solved so that steady part + slow-down add up.
/// - Several quick swipes in a row speed up, for flying through long pages.
/// - Steps carry trackpad phases: began, changed…, ended, then momentum (the
///   slow-down) — so apps treat the wheel like a trackpad flick.
///
/// Pure value type driven by timestamps, so it's fully testable.
nonisolated struct ScrollAnimator {
    enum Phase: Equatable {
        case began, changed, ended
        case momentumBegan, momentumChanged, momentumEnded
    }

    struct Step: Equatable {
        let dx: Int32
        let dy: Int32
        let phase: Phase
    }

    /// Notches further apart than this are separate scrolls, not one movement.
    static let consecutiveInterval = 0.16
    /// Fastest notch rate that still counts (≈ 66 per second).
    static let fastestInterval = 0.015
    /// Swipes closer together than this can build up speed.
    static let swipeGap = 0.725
    static let maxSwipeBoost = 6.0

    var profile: ScrollProfile
    /// Send the slow-down as momentum events (trackpad simulation).
    var sendsMomentum: Bool

    // Wheel analysis
    private var lastTick: Double?
    private var smoothedInterval: Double?
    private var ticksInSwipe = 0
    private var swipeStreak = 0

    // Motion
    private enum State { case idle, gesture, momentum }
    private var state = State.idle
    private var directionX = 0.0
    private var directionY = 0.0
    private var remaining = 0.0
    private var velocity = 0.0
    private var steadyLeft = 0.0
    private var carryX = 0.0
    private var carryY = 0.0
    private var lastFrame: Double?
    private var pending: [Step] = []

    init(profile: ScrollProfile, sendsMomentum: Bool = false) {
        self.profile = profile
        self.sendsMomentum = sendsMomentum
    }

    var isIdle: Bool { state == .idle && pending.isEmpty }

    // MARK: - Input

    /// One notch. `dx`/`dy` give the direction (−1…1), `multiplier` scales the distance
    /// (⌃ swift, ⌥ precise). `time` is in seconds on any steady clock.
    mutating func addTick(dx: Double, dy: Double, multiplier: Double = 1, at time: Double) {
        guard dx != 0 || dy != 0 else { return }
        // Frames are timed from the first notch of a glide.
        if remaining == 0 { lastFrame = time }
        let length = (dx * dx + dy * dy).squareRoot()
        let newX = dx / length, newY = dy / length

        // A different direction stops the old glide right away.
        if newX != directionX || newY != directionY {
            // Speed and swipe streak belong to the old direction too.
            if state != .idle { stop() }
            swipeStreak = 0
            lastTick = nil
            smoothedInterval = nil
            ticksInSwipe = 0
        }
        directionX = newX
        directionY = newY

        let speed = analyzeTick(at: time)
        let boost = swipeStreak >= 2 ? min(pow(1.5, Double(swipeStreak - 1)), Self.maxSwipeBoost) : 1
        remaining += pixels(atSpeed: speed) * multiplier * boost

        if state == .momentum {
            // A new notch during the slow-down starts a fresh gesture, like a finger on the trackpad.
            pending.append(Step(dx: 0, dy: 0, phase: .momentumEnded))
            state = .idle
        }
        steadyLeft = steadyDuration(atSpeed: speed)
        velocity = Self.steadyVelocity(distance: remaining, duration: steadyLeft, profile: profile)
    }

    /// 0 for a lone notch, 1 when spinning as fast as counts.
    private mutating func analyzeTick(at time: Double) -> Double {
        defer { lastTick = time }
        guard let lastTick, time - lastTick <= Self.consecutiveInterval else {
            // A new swipe. Quick swipes after a real one build a streak.
            let gap = lastTick.map { time - $0 } ?? .infinity
            swipeStreak = (gap <= Self.swipeGap && ticksInSwipe >= 3) ? swipeStreak + 1 : 0
            ticksInSwipe = 1
            smoothedInterval = nil
            return 0
        }
        ticksInSwipe += 1
        let interval = max(time - lastTick, Self.fastestInterval)
        let smoothed = smoothedInterval.map { 0.5 * $0 + 0.5 * interval } ?? interval
        smoothedInterval = smoothed
        let rate = 1 / smoothed
        let slowRate = 1 / Self.consecutiveInterval, fastRate = 1 / Self.fastestInterval
        return min(max((rate - slowRate) / (fastRate - slowRate), 0), 1)
    }

    func pixels(atSpeed speed: Double) -> Double {
        let shaped = 1 - pow(1 - speed, 1 + profile.curvature)
        return profile.minPixels + (profile.maxPixels - profile.minPixels) * shaped
    }

    private func steadyDuration(atSpeed speed: Double) -> Double {
        profile.slowSteadyDuration + (profile.fastSteadyDuration - profile.slowSteadyDuration) * speed
    }

    // MARK: - Physics

    /// Distance the slow-down covers from speed `v` until it stops.
    static func dragDistance(from v: Double, profile: ScrollProfile) -> Double {
        let s = profile.stopSpeed, e = profile.dragExponent, c = profile.dragCoefficient
        guard v > s else { return 0 }
        return (pow(v, 2 - e) - pow(s, 2 - e)) / (c * (2 - e))
    }

    /// Steady speed such that steady part + slow-down cover exactly `distance`.
    static func steadyVelocity(distance: Double, duration: Double, profile: ScrollProfile) -> Double {
        guard distance > 0, duration > 0 else { return 0 }
        let upper = distance / duration
        guard upper > profile.stopSpeed else { return upper }
        var low = 0.0, high = upper
        for _ in 0..<50 {
            let mid = (low + high) / 2
            if mid * duration + dragDistance(from: mid, profile: profile) > distance { high = mid } else { low = mid }
        }
        return (low + high) / 2
    }

    /// Speed after `dt` seconds of slow-down, solved exactly (no frame-rate drift).
    private func decelerated(_ v: Double, by dt: Double) -> Double {
        let e = profile.dragExponent, c = profile.dragCoefficient
        if e == 1 { return v * exp(-c * dt) }
        let base = pow(v, 1 - e) - (1 - e) * c * dt
        return base > 0 ? pow(base, 1 / (1 - e)) : 0
    }

    // MARK: - Output

    /// Steps to post for the frame at `time`. Empty when there's nothing to do.
    mutating func frame(at time: Double) -> [Step] {
        var steps = pending
        pending = []
        let dt = min(max(time - (lastFrame ?? time), 0), 1.0 / 30)
        lastFrame = time
        guard remaining > 0 else { return steps }

        var move = 0.0
        var time = dt
        var finished = false
        var enteredMomentum = false
        if steadyLeft > 0 {
            let part = min(time, steadyLeft)
            move += velocity * part
            steadyLeft -= part
            time -= part
            if steadyLeft <= 0 {
                if velocity <= profile.stopSpeed {
                    finished = true
                } else {
                    enteredMomentum = true
                }
            }
        }
        if steadyLeft <= 0, !finished, time > 0 {
            let next = decelerated(velocity, by: time)
            if next <= profile.stopSpeed {
                finished = true
            } else {
                move += Self.dragDistance(from: velocity, profile: profile) - Self.dragDistance(from: next, profile: profile)
            }
            velocity = next
        }
        if finished || move >= remaining {
            move = remaining
            finished = true
        }
        remaining -= move

        let (dx, dy) = takePixels(move, flush: finished)
        steps += phasedSteps(dx: dx, dy: dy, enteringMomentum: enteredMomentum, finished: finished)
        if finished { reset() }
        return steps
    }

    /// Whole pixels; fractions carry over so the total is exact.
    private mutating func takePixels(_ move: Double, flush: Bool) -> (Int32, Int32) {
        let exactX = move * directionX + carryX
        let exactY = move * directionY + carryY
        let x = flush ? exactX.rounded() : exactX.rounded(.towardZero)
        let y = flush ? exactY.rounded() : exactY.rounded(.towardZero)
        carryX = flush ? 0 : exactX - x
        carryY = flush ? 0 : exactY - y
        return (Int32(x), Int32(y))
    }

    private mutating func phasedSteps(dx: Int32, dy: Int32, enteringMomentum: Bool, finished: Bool) -> [Step] {
        var steps: [Step] = []
        switch state {
        case .idle:
            steps.append(Step(dx: dx, dy: dy, phase: .began))
            state = .gesture
        case .gesture:
            steps.append(Step(dx: dx, dy: dy, phase: .changed))
        case .momentum:
            steps.append(Step(dx: dx, dy: dy, phase: .momentumChanged))
        }
        if finished {
            steps.append(Step(dx: 0, dy: 0, phase: state == .momentum ? .momentumEnded : .ended))
        } else if enteringMomentum, sendsMomentum, state == .gesture {
            // Finger lifted: the rest is momentum, like after a trackpad flick.
            steps.append(Step(dx: 0, dy: 0, phase: .ended))
            steps.append(Step(dx: 0, dy: 0, phase: .momentumBegan))
            state = .momentum
        }
        return steps
    }

    /// Stops right away, closing any open phase.
    private mutating func stop() {
        switch state {
        case .gesture: pending.append(Step(dx: 0, dy: 0, phase: .ended))
        case .momentum: pending.append(Step(dx: 0, dy: 0, phase: .momentumEnded))
        case .idle: break
        }
        reset()
    }

    private mutating func reset() {
        state = .idle
        remaining = 0
        velocity = 0
        steadyLeft = 0
        carryX = 0
        carryY = 0
    }
}
