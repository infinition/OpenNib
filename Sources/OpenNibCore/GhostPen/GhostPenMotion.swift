// Adapted from Ghost Pen by Ireh Choi (https://github.com/iretional/ghost-pen), MIT License.

import Foundation
import CoreGraphics

/// Thread-safe snapshot of the latest stylus HID sample consumed by the Ghost Pen overlay.
public struct GhostPenLiveInput: Sendable, Equatable {
    public var inProximity: Bool = false
    public var screenPointQuartz: CGPoint = .zero
    public var hasScreenPoint: Bool = false
    public var tiltXDegrees: Double = 0.0
    public var tiltYDegrees: Double = 0.0
    public var rotationDegrees: Double = 0.0     // barrel roll (Art Pen / Apple Pencil Pro)
    public var pressure: Double = 0.0            // 0...1
    public var hoverNormalized: Double = 0.0     // 0 (touching) ... 1 (max hover)
    public var isTipDown: Bool = false
    public var isEraser: Bool = false
    public var isLeftHanded: Bool = false
    public var hardwareSupportsTilt: Bool = true
    public var hardwareSupportsHover: Bool = true
    public var toolSupportsTilt: Bool = true
    public var eventsOnlyOnMove: Bool = false    // true for macOS Sidecar / NSEvent tablets (no 200Hz heartbeat when still)
    public var lastSampleUptime: TimeInterval = 0.0

    public init(
        inProximity: Bool = false,
        screenPointQuartz: CGPoint = .zero,
        hasScreenPoint: Bool = false,
        tiltXDegrees: Double = 0.0,
        tiltYDegrees: Double = 0.0,
        rotationDegrees: Double = 0.0,
        pressure: Double = 0.0,
        hoverNormalized: Double = 0.0,
        isTipDown: Bool = false,
        isEraser: Bool = false,
        isLeftHanded: Bool = false,
        hardwareSupportsTilt: Bool = true,
        hardwareSupportsHover: Bool = true,
        toolSupportsTilt: Bool = true,
        eventsOnlyOnMove: Bool = false,
        lastSampleUptime: TimeInterval = 0.0
    ) {
        self.inProximity = inProximity
        self.screenPointQuartz = screenPointQuartz
        self.hasScreenPoint = hasScreenPoint
        self.tiltXDegrees = tiltXDegrees
        self.tiltYDegrees = tiltYDegrees
        self.rotationDegrees = rotationDegrees
        self.pressure = pressure
        self.hoverNormalized = hoverNormalized
        self.isTipDown = isTipDown
        self.isEraser = isEraser
        self.isLeftHanded = isLeftHanded
        self.hardwareSupportsTilt = hardwareSupportsTilt
        self.hardwareSupportsHover = hardwareSupportsHover
        self.toolSupportsTilt = toolSupportsTilt
        self.eventsOnlyOnMove = eventsOnlyOnMove
        self.lastSampleUptime = lastSampleUptime
    }
}

/// Tracks whether the connected tablet and active stylus actually deliver tilt and hover telemetry,
/// enabling automatic fixed-angle fallback on tablets or styli without tilt support.
public struct GhostPenCapabilityTracker: Sendable, Equatable {
    public private(set) var hardwareSupportsTilt: Bool = true
    public private(set) var hardwareSupportsHover: Bool = true
    public private(set) var toolSupportsTilt: Bool = true
    public private(set) var nonZeroTiltObserved: Bool = false
    public private(set) var hoverVariationObserved: Bool = false
    public private(set) var movingSamplesWithoutTilt: Int = 0

    private var lastRawX: Int? = nil
    private var lastRawY: Int? = nil
    private var lastToolID: UInt32? = nil
    private var lastDistance: Int? = nil

    public static let noTiltDetectionThreshold = 80

    public init() {}

    public mutating func resetForDisconnect() {
        nonZeroTiltObserved = false
        hoverVariationObserved = false
        movingSamplesWithoutTilt = 0
        lastRawX = nil
        lastRawY = nil
        lastToolID = nil
        lastDistance = nil
    }

    public mutating func configureHardware(spec: TabletSpec) {
        hardwareSupportsTilt = spec.supportsTilt
        hardwareSupportsHover = spec.supportsHoverDistance
        if !spec.supportsTilt {
            nonZeroTiltObserved = false
        }
        if !spec.supportsHoverDistance {
            hoverVariationObserved = false
        }
    }

    public mutating func observeProximityEnter(toolID: UInt32, spec: TabletSpec) {
        hardwareSupportsTilt = spec.supportsTilt
        hardwareSupportsHover = spec.supportsHoverDistance
        let supports = StylusToolKind.toolSupportsTilt(toolID)
        toolSupportsTilt = supports
        if lastToolID != toolID {
            lastToolID = toolID
            nonZeroTiltObserved = false
            movingSamplesWithoutTilt = 0
            lastRawX = nil
            lastRawY = nil
        }
    }

    public mutating func observeSample(
        rawX: Int,
        rawY: Int,
        tiltXNormalized: Double,
        tiltYNormalized: Double,
        distance: Int,
        isTipDown: Bool,
        toolID: UInt32,
        spec: TabletSpec
    ) {
        hardwareSupportsTilt = spec.supportsTilt
        hardwareSupportsHover = spec.supportsHoverDistance
        toolSupportsTilt = StylusToolKind.toolSupportsTilt(toolID)

        if lastToolID != toolID {
            lastToolID = toolID
            nonZeroTiltObserved = false
            movingSamplesWithoutTilt = 0
        }

        if hardwareSupportsTilt && toolSupportsTilt {
            if abs(tiltXNormalized) >= 0.015 || abs(tiltYNormalized) >= 0.015 {
                nonZeroTiltObserved = true
                movingSamplesWithoutTilt = 0
            } else if !nonZeroTiltObserved && isTipDown {
                // Only count zero-tilt moving samples while the nib is actually touching the tablet,
                // because high hover on EMR tablets naturally attenuates tilt toward zero.
                let moved: Bool
                if let px = lastRawX, let py = lastRawY {
                    moved = abs(rawX - px) > 4 || abs(rawY - py) > 4
                } else {
                    moved = false
                }
                if moved {
                    movingSamplesWithoutTilt = min(Self.noTiltDetectionThreshold + 10, movingSamplesWithoutTilt + 1)
                }
            }
        }

        if hardwareSupportsHover {
            if let prevDist = lastDistance, prevDist != distance {
                hoverVariationObserved = true
            }
            lastDistance = distance
        }

        lastRawX = rawX
        lastRawY = rawY
    }

    public func tiltStatus(settings: GhostPenSettings) -> TiltCapabilityStatus {
        if settings.manualTilt {
            return .manualOverride
        }
        if !hardwareSupportsTilt || !toolSupportsTilt {
            return .unavailableHardware
        }
        if nonZeroTiltObserved {
            return .active
        }
        if movingSamplesWithoutTilt >= Self.noTiltDetectionThreshold {
            return .unavailableSignal
        }
        return .waiting
    }

    /// Returns true when the renderer should use a fixed tilt angle instead of live tilt values.
    public func shouldUseFixedAngle(settings: GhostPenSettings) -> Bool {
        if settings.manualTilt {
            return true
        }
        guard settings.autoFallbackWithoutTilt else {
            return false
        }
        switch tiltStatus(settings: settings) {
        case .unavailableHardware, .unavailableSignal:
            return true
        case .active, .waiting, .manualOverride:
            return false
        }
    }
}

/// Platform-neutral motion smoother for the virtual pen: One-Euro adaptive tilt filter,
/// pressure and hover-lift smoothing, dropout hold time, and smooth fade-in/out.
public final class GhostPenMotion {
    public static let signalTimeoutSeconds: TimeInterval = 0.25
    public static let eventDrivenHoverTimeoutSeconds: TimeInterval = 1.5

    public static func isInputLive(_ input: GhostPenLiveInput, now: TimeInterval) -> Bool {
        guard input.inProximity else { return false }
        if input.eventsOnlyOnMove {
            // macOS Sidecar / NSEvent tablets only emit events on movement or button changes.
            // Never time out while the tip is pressed on screen; use a generous hover timeout otherwise.
            if input.isTipDown { return true }
            return (now - input.lastSampleUptime) < eventDrivenHoverTimeoutSeconds
        }
        return (now - input.lastSampleUptime) < signalTimeoutSeconds
    }

    public private(set) var tiltX: Double = 0.0
    public private(set) var tiltY: Double = 0.0
    public private(set) var rotation: Double = 0.0
    public private(set) var pressure: Double = 0.0
    public private(set) var alpha: Double = 0.0
    public private(set) var lift: Double = 0.0

    private var lastActiveTime: TimeInterval = -1000.0
    private var lastStepTime: TimeInterval = 0.0
    private var wasActive: Bool = false
    private var dTiltX: Double = 0.0
    private var dTiltY: Double = 0.0
    private var lastReliableTiltX: Double = 0.0
    private var lastReliableTiltY: Double = 0.0
    private var hasReliableTilt: Bool = false

    public init() {}

    public func reset() {
        tiltX = 0.0
        tiltY = 0.0
        rotation = 0.0
        pressure = 0.0
        alpha = 0.0
        lift = 0.0
        lastActiveTime = -1000.0
        lastStepTime = 0.0
        wasActive = false
        dTiltX = 0.0
        dTiltY = 0.0
        lastReliableTiltX = 0.0
        lastReliableTiltY = 0.0
        hasReliableTilt = false
    }

    /// Speed-adaptive One-Euro filter: suppresses integer-degree quantization jitter when moving slowly
    /// while remaining near-instantaneous during rapid wrist/tilt changes.
    public static func oneEuro(
        prev: Double,
        raw: Double,
        dPrev: inout Double,
        dt: Double,
        minCutoff: Double,
        beta: Double
    ) -> Double {
        func smoothingFactor(cutoff: Double, dt: Double) -> Double {
            let tau = 1.0 / (2.0 * Double.pi * cutoff)
            return dt / (dt + tau)
        }
        let d = (raw - prev) / dt
        dPrev += (d - dPrev) * smoothingFactor(cutoff: 1.0, dt: dt)
        let cutoff = minCutoff + beta * abs(dPrev)
        return prev + (raw - prev) * smoothingFactor(cutoff: cutoff, dt: dt)
    }

    /// Advances smoothing by one frame. Returns true while the overlay should remain visible.
    @discardableResult
    public func step(
        input: GhostPenLiveInput,
        settings: GhostPenSettings,
        now: TimeInterval
    ) -> Bool {
        let isLive = Self.isInputLive(input, now: now)
        if isLive {
            lastActiveTime = now
        }

        let holdSeconds = max(0.05, min(0.50, settings.holdMs / 1000.0))
        let shouldShow = settings.enabled && (settings.alwaysShow || (now - lastActiveTime) < holdSeconds)
        let targetAlpha = shouldShow ? 1.0 : 0.0
        alpha += (targetAlpha - alpha) * (shouldShow ? 0.40 : 0.08)
        if alpha < 0.005 {
            alpha = 0.0
        }

        if isLive {
            let rawDt = lastStepTime > 0 ? (now - lastStepTime) : (1.0 / 60.0)
            let dt = max(0.001, min(0.1, rawDt))
            let sens = max(0.5, min(2.5, settings.tiltSensitivity))
            let tol = max(0.0, min(1.0, settings.hoverTiltTolerance))
            let hoverNorm = input.isTipDown ? 0.0 : max(0.0, min(1.0, input.hoverNormalized))

            var rawX = input.tiltXDegrees
            var rawY = input.tiltYDegrees
            if settings.flipTiltX { rawX = -rawX }
            if settings.flipTiltY { rawY = -rawY }

            let rawMag = hypot(rawX, rawY)
            // High hover on EMR tablets attenuates or drops raw tilt toward zero.
            // Compensate signal attenuation progressively while hovering, and hold the last
            // reliable angle if tilt drops near zero near the top of hover range.
            let holdStartHover = max(0.20, 0.88 - tol * 0.62)
            let rx: Double
            let ry: Double
            if rawMag >= 2.0 {
                let hoverGain = 1.0 + hoverNorm * tol * 0.85
                rx = max(-75.0, min(75.0, rawX * sens * hoverGain))
                ry = max(-75.0, min(75.0, rawY * sens * hoverGain))
                lastReliableTiltX = rx
                lastReliableTiltY = ry
                hasReliableTilt = true
            } else if !input.isTipDown && tol > 0.01 && hoverNorm >= holdStartHover && hasReliableTilt {
                rx = lastReliableTiltX
                ry = lastReliableTiltY
            } else {
                rx = max(-75.0, min(75.0, rawX * sens))
                ry = max(-75.0, min(75.0, rawY * sens))
                lastReliableTiltX = rx
                lastReliableTiltY = ry
                if rawMag > 0.1 {
                    hasReliableTilt = true
                }
            }

            let smooth = max(0.0, min(1.0, settings.smoothness))
            if !wasActive || smooth < 0.005 {
                tiltX = rx
                tiltY = ry
                dTiltX = 0.0
                dTiltY = 0.0
            } else {
                // Smoothness 1.0 -> 0.4 Hz minimum cutoff; approaching 0.0 -> 30 Hz (practically raw).
                let r = 1.0 - smooth
                let minCut = 0.4 * pow(75.0, r)
                let beta = 0.04 + 0.26 * r
                tiltX = Self.oneEuro(prev: tiltX, raw: rx, dPrev: &dTiltX, dt: dt, minCutoff: minCut, beta: beta)
                tiltY = Self.oneEuro(prev: tiltY, raw: ry, dPrev: &dTiltY, dt: dt, minCutoff: minCut, beta: beta)
            }

            let targetPressure = input.isTipDown ? max(0.0, min(1.0, input.pressure)) : 0.0
            pressure += (targetPressure - pressure) * 0.50
            rotation = input.rotationDegrees

            let effectiveHover = (input.hardwareSupportsHover && !input.isTipDown) ? hoverNorm : 0.0
            let targetLift = effectiveHover * max(0.0, min(40.0, settings.hoverLift))
            lift += (targetLift - lift) * 0.40
        } else {
            pressure += (0.0 - pressure) * 0.35
            if pressure < 0.002 { pressure = 0.0 }
            lift += (0.0 - lift) * 0.35
            if lift < 0.05 { lift = 0.0 }
            if alpha <= 0.0 {
                hasReliableTilt = false
            }
        }

        wasActive = isLive
        lastStepTime = now
        return alpha > 0.0
    }
}

/// Velocity-based cursor lead predictor to keep the composited overlay tip aligned with the hardware cursor.
public struct GhostPenCursorPredictor: Sendable {
    private var vx: Double = 0.0
    private var vy: Double = 0.0
    private var lastPoint: CGPoint = .zero
    private var lastTimestamp: TimeInterval = 0.0

    public init() {}

    public mutating func reset() {
        vx = 0.0
        vy = 0.0
        lastTimestamp = 0.0
    }

    public mutating func predict(point: CGPoint, predictionMs: Double, now: TimeInterval) -> CGPoint {
        let dt = now - lastTimestamp
        if lastTimestamp <= 0 || dt >= 0.1 || abs(point.x - lastPoint.x) + abs(point.y - lastPoint.y) > 400.0 {
            vx = 0.0
            vy = 0.0
        } else if dt > 0.001 {
            vx += ((Double(point.x - lastPoint.x) / dt) - vx) * 0.4
            vy += ((Double(point.y - lastPoint.y) / dt) - vy) * 0.4
        }
        if dt > 0.001 || lastTimestamp <= 0 {
            lastPoint = point
            lastTimestamp = now
        }
        let lead = max(0.0, min(10.0, predictionMs)) / 1000.0
        return CGPoint(x: point.x + CGFloat(vx * lead), y: point.y + CGFloat(vy * lead))
    }
}
