import Foundation
import CoreGraphics
import Carbon.HIToolbox

public protocol GestureActionSink: AnyObject, Sendable {
    func gestureMoveCursor(dx: Double, dy: Double, draggingLeft: Bool)
    func gestureMouseButton(_ button: MouseButtonAction, pressed: Bool)
    func gestureClick(_ button: MouseButtonAction, clickCount: Int64)
    func gestureScroll(dx: Double, dy: Double, phase: GesturePhase, momentumPhase: GesturePhase)
    func gestureMagnify(delta: Double, phase: GesturePhase, mode: PinchZoomMode)
    func gestureRotate(degreesDelta: Double, phase: GesturePhase)
    func gestureTriggerAction(_ action: DriverAction)
}

/// Full multi-touch gesture recognizer for Wacom Intuos Pro capacitive touch surface (4096x4096).
/// Supports palm rejection, isotropic 1-finger trackpad with acceleration, tap/double-tap-drag,
/// 2-finger smooth scroll with momentum, 2-finger right-click tap, native pinch-to-zoom,
/// native 2-finger rotate, 3-finger drag/tap/swipes, and 4-finger tap.
public final class GestureEngine: @unchecked Sendable {
    // Physical PTH-451 active area is ~157.5mm x 98.4mm (aspect ~1.6:1) while raw touch is 4096x4096.
    private static let aspectX: Double = 1.6

    private enum ActiveGesture {
        case idle
        case oneFingerCandidate
        case oneFingerMove
        case oneFingerTapDrag
        case twoFingerCandidate
        case twoFingerScroll
        case twoFingerPinch
        case twoFingerRotate
        case threeFingerCandidate
        case threeFingerDrag
        case threeFingerSwiped
        case fourFingerCandidate
        case suppressed
    }

    public weak var sink: GestureActionSink?

    private var state: ActiveGesture = .idle
    private var peakFingerCount: Int = 0
    private var gestureStartTime: TimeInterval = 0
    private var startCentroid: CGPoint = .zero
    private var lastCentroid: CGPoint = .zero
    private var lastTimestamp: TimeInterval = 0
    private var totalTravel: Double = 0

    // Double-tap / tap-and-drag state
    private var lastSingleTapEndTime: TimeInterval = 0
    private var isDraggingLeft: Bool = false

    // Two-finger pinch & rotate anchors
    private var initialPinchDist: Double = 0
    private var lastPinchDist: Double = 0
    private var initialAngle: Double = 0
    private var lastAngle: Double = 0
    private var pinchCmdAccumulator: Double = 0

    // Scroll momentum state
    private var scrollVelX: Double = 0
    private var scrollVelY: Double = 0
    private var momentumTimer: DispatchSourceTimer?
    private let momentumQueue = DispatchQueue(label: "com.infinition.IntuosProDriver.Momentum", qos: .userInteractive)

    // Palm rejection
    private var penInProximity: Bool = false
    private var lastPenExitTime: TimeInterval = 0

    public init() {}

    public func notifyPenProximity(inProximity: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        penInProximity = inProximity
        if inProximity {
            cancelActiveGesture()
        } else {
            lastPenExitTime = now
        }
    }

    public func isPalmRejected(settings: TouchSettings, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if penInProximity { return true }
        let cooldown = Double(max(0, settings.palmRejectionCooldownMs)) / 1000.0
        return (now - lastPenExitTime) < cooldown
    }

    public func cancelActiveGesture() {
        stopMomentum()
        if isDraggingLeft {
            isDraggingLeft = false
            sink?.gestureMouseButton(.left, pressed: false)
        }
        switch state {
        case .twoFingerScroll:
            sink?.gestureScroll(dx: 0, dy: 0, phase: .ended, momentumPhase: .none)
        case .twoFingerPinch:
            sink?.gestureMagnify(delta: 0, phase: .ended, mode: .nativeMagnify)
        case .twoFingerRotate:
            sink?.gestureRotate(degreesDelta: 0, phase: .ended)
        default:
            break
        }
        state = .idle
        peakFingerCount = 0
    }

    public func processFrame(_ frame: TouchFrame, settings: TouchSettings) {
        let now = frame.timestamp
        guard settings.enabled else {
            if state != .idle { cancelActiveGesture() }
            return
        }

        if isPalmRejected(settings: settings, now: now) {
            if state != .idle && state != .suppressed {
                cancelActiveGesture()
            }
            state = .suppressed
            return
        }

        let contacts = frame.contacts
        let count = contacts.count

        // All fingers lifted
        if count == 0 {
            handleAllFingersUp(now: now, settings: settings)
            return
        }

        // Stop any running scroll momentum as soon as a finger touches down
        if state == .idle || state == .suppressed {
            stopMomentum()
        }

        let centroid = computeCentroid(contacts)

        if state == .idle || state == .suppressed {
            beginGesture(count: count, centroid: centroid, contacts: contacts, now: now, settings: settings)
            return
        }

        // Finger count escalated during the initial touch settle window (e.g. 1 -> 2 -> 3 fingers landing slightly staggered)
        if count > peakFingerCount {
            let elapsed = now - gestureStartTime
            if elapsed < 0.14 || state == .oneFingerCandidate || state == .twoFingerCandidate || state == .threeFingerCandidate {
                if isDraggingLeft {
                    isDraggingLeft = false
                    sink?.gestureMouseButton(.left, pressed: false)
                }
                beginGesture(count: count, centroid: centroid, contacts: contacts, now: now, settings: settings)
                return
            }
        }

        let dt = max(0.002, min(0.1, now - lastTimestamp))
        let dxNorm = (centroid.x - lastCentroid.x) * Self.aspectX
        let dyNorm = (centroid.y - lastCentroid.y)
        let stepDist = hypot(dxNorm, dyNorm)
        totalTravel += stepDist

        switch state {
        case .oneFingerCandidate:
            if count == 1 {
                if totalTravel > 0.014 {
                    // Check for double-tap-and-drag
                    if settings.doubleTapDrag && (now - lastSingleTapEndTime) < 0.25 {
                        state = .oneFingerTapDrag
                        isDraggingLeft = true
                        sink?.gestureMouseButton(.left, pressed: true)
                    } else {
                        state = .oneFingerMove
                    }
                    emitOneFingerMove(dxNorm: dxNorm, dyNorm: dyNorm, dt: dt, settings: settings)
                }
            }

        case .oneFingerMove, .oneFingerTapDrag:
            if count == 1 {
                emitOneFingerMove(dxNorm: dxNorm, dyNorm: dyNorm, dt: dt, settings: settings)
            }

        case .twoFingerCandidate:
            if count == 2 {
                let dist = fingerDistance(contacts[0], contacts[1])
                let angle = fingerAngleDegrees(contacts[0], contacts[1])
                let distDelta = abs(dist - initialPinchDist)
                let angleDelta = abs(shortestAngleDelta(from: initialAngle, to: angle))
                let moveFromStart = hypot(
                    (centroid.x - startCentroid.x) * Self.aspectX,
                    centroid.y - startCentroid.y
                )

                // Decide between Pinch, Rotate, and Scroll
                if settings.pinchZoomMode != .disabled && distDelta > 0.048 && distDelta > moveFromStart * 0.85 {
                    state = .twoFingerPinch
                    lastPinchDist = dist
                    pinchCmdAccumulator = 0
                    sink?.gestureMagnify(delta: 0, phase: .began, mode: settings.pinchZoomMode)
                } else if settings.rotateEnabled && angleDelta > 12.0 && dist > 0.10 {
                    state = .twoFingerRotate
                    lastAngle = angle
                    sink?.gestureRotate(degreesDelta: 0, phase: .began)
                } else if moveFromStart > 0.018 {
                    state = .twoFingerScroll
                    scrollVelX = 0
                    scrollVelY = 0
                    sink?.gestureScroll(dx: 0, dy: 0, phase: .began, momentumPhase: .none)
                    emitTwoFingerScroll(dxNorm: dxNorm, dyNorm: dyNorm, dt: dt, settings: settings)
                }
            }

        case .twoFingerScroll:
            if count >= 2 {
                emitTwoFingerScroll(dxNorm: dxNorm, dyNorm: dyNorm, dt: dt, settings: settings)
            }

        case .twoFingerPinch:
            if count == 2 {
                let dist = fingerDistance(contacts[0], contacts[1])
                let rawDelta = (dist - lastPinchDist) * 2.2 * settings.pinchSensitivity
                lastPinchDist = dist
                if abs(rawDelta) > 0.0005 {
                    if settings.pinchZoomMode == .cmdPlusMinus {
                        pinchCmdAccumulator += rawDelta
                        let step = 0.08
                        if pinchCmdAccumulator >= step {
                            pinchCmdAccumulator -= step
                            sink?.gestureMagnify(delta: 1.0, phase: .changed, mode: .cmdPlusMinus)
                        } else if pinchCmdAccumulator <= -step {
                            pinchCmdAccumulator += step
                            sink?.gestureMagnify(delta: -1.0, phase: .changed, mode: .cmdPlusMinus)
                        }
                    } else {
                        sink?.gestureMagnify(delta: rawDelta, phase: .changed, mode: settings.pinchZoomMode)
                    }
                }
            }

        case .twoFingerRotate:
            if count == 2 {
                let angle = fingerAngleDegrees(contacts[0], contacts[1])
                let dAngle = shortestAngleDelta(from: lastAngle, to: angle) * settings.rotateSensitivity
                lastAngle = angle
                if abs(dAngle) > 0.05 && abs(dAngle) < 35.0 {
                    // macOS NSEvent.rotation uses counter-clockwise positive degrees
                    sink?.gestureRotate(degreesDelta: -dAngle, phase: .changed)
                }
            }

        case .threeFingerCandidate:
            if count == 3 {
                let totalDX = (centroid.x - startCentroid.x) * Self.aspectX
                let totalDY = (centroid.y - startCentroid.y)
                let move = hypot(totalDX, totalDY)

                if settings.threeFingerDrag && move > 0.018 {
                    state = .threeFingerDrag
                    isDraggingLeft = true
                    sink?.gestureMouseButton(.left, pressed: true)
                    emitOneFingerMove(dxNorm: dxNorm, dyNorm: dyNorm, dt: dt, settings: settings)
                } else if !settings.threeFingerDrag && move > 0.11 {
                    state = .threeFingerSwiped
                    if abs(totalDX) > abs(totalDY) {
                        if totalDX > 0 {
                            sink?.gestureTriggerAction(settings.threeFingerSwipeRight)
                        } else {
                            sink?.gestureTriggerAction(settings.threeFingerSwipeLeft)
                        }
                    } else {
                        if totalDY < 0 {
                            sink?.gestureTriggerAction(settings.threeFingerSwipeUp)
                        } else {
                            sink?.gestureTriggerAction(settings.threeFingerSwipeDown)
                        }
                    }
                }
            }

        case .threeFingerDrag:
            if count >= 2 {
                emitOneFingerMove(dxNorm: dxNorm, dyNorm: dyNorm, dt: dt, settings: settings)
            }

        case .threeFingerSwiped, .fourFingerCandidate, .idle, .suppressed:
            break
        }

        lastCentroid = centroid
        lastTimestamp = now
    }

    // MARK: - Helpers

    private func beginGesture(count: Int, centroid: CGPoint, contacts: [TouchContact], now: TimeInterval, settings: TouchSettings) {
        peakFingerCount = count
        gestureStartTime = now
        startCentroid = centroid
        lastCentroid = centroid
        lastTimestamp = now
        totalTravel = 0

        switch count {
        case 1:
            state = .oneFingerCandidate
        case 2:
            state = .twoFingerCandidate
            initialPinchDist = fingerDistance(contacts[0], contacts[1])
            lastPinchDist = initialPinchDist
            initialAngle = fingerAngleDegrees(contacts[0], contacts[1])
            lastAngle = initialAngle
        case 3:
            state = .threeFingerCandidate
        default:
            state = .fourFingerCandidate
        }
    }

    private func handleAllFingersUp(now: TimeInterval, settings: TouchSettings) {
        let elapsed = now - gestureStartTime

        switch state {
        case .oneFingerCandidate:
            if settings.tapToClick && elapsed < 0.24 && totalTravel < 0.03 {
                let isDouble = (now - lastSingleTapEndTime) < 0.30
                let clickCount: Int64 = isDouble ? 2 : 1
                sink?.gestureClick(.left, clickCount: clickCount)
                lastSingleTapEndTime = now
            }

        case .oneFingerTapDrag, .threeFingerDrag:
            if isDraggingLeft {
                isDraggingLeft = false
                sink?.gestureMouseButton(.left, pressed: false)
            }

        case .twoFingerCandidate:
            if settings.twoFingerTapRightClick && elapsed < 0.26 && totalTravel < 0.045 {
                sink?.gestureClick(.right, clickCount: 1)
            }

        case .twoFingerScroll:
            sink?.gestureScroll(dx: 0, dy: 0, phase: .ended, momentumPhase: .none)
            if settings.scrollMomentum && hypot(scrollVelX, scrollVelY) > 2.5 {
                startScrollMomentum()
            }

        case .twoFingerPinch:
            sink?.gestureMagnify(delta: 0, phase: .ended, mode: settings.pinchZoomMode)

        case .twoFingerRotate:
            sink?.gestureRotate(degreesDelta: 0, phase: .ended)

        case .threeFingerCandidate:
            if elapsed < 0.28 && totalTravel < 0.06 {
                sink?.gestureTriggerAction(settings.threeFingerTap)
            }

        case .fourFingerCandidate:
            if elapsed < 0.32 && totalTravel < 0.08 {
                sink?.gestureTriggerAction(settings.fourFingerTap)
            }

        case .idle, .oneFingerMove, .threeFingerSwiped, .suppressed:
            break
        }

        state = .idle
        peakFingerCount = 0
    }

    private func emitOneFingerMove(dxNorm: Double, dyNorm: Double, dt: TimeInterval, settings: TouchSettings) {
        // Guard against single-frame finger swap jumps
        guard abs(dxNorm) < 0.25 && abs(dyNorm) < 0.25 else { return }
        let speed = hypot(dxNorm, dyNorm) / dt
        // Smooth trackpad acceleration curve (Apple-like)
        let accel = 1.0 + min(2.4, pow(speed * 1.1, 1.25))
        let baseGain = 900.0 * settings.pointerSpeed
        let pxX = dxNorm * baseGain * accel
        let pxY = dyNorm * baseGain * accel
        guard abs(pxX) > 0.05 || abs(pxY) > 0.05 else { return }
        sink?.gestureMoveCursor(dx: pxX, dy: pxY, draggingLeft: isDraggingLeft)
    }

    private func emitTwoFingerScroll(dxNorm: Double, dyNorm: Double, dt: TimeInterval, settings: TouchSettings) {
        guard abs(dxNorm) < 0.25 && abs(dyNorm) < 0.25 else { return }
        let direction = settings.naturalScrolling ? 1.0 : -1.0
        let gain = 720.0 * settings.scrollSpeed * direction
        let sx = dxNorm * gain
        let sy = dyNorm * gain
        guard abs(sx) > 0.05 || abs(sy) > 0.05 else { return }

        // Exponential moving average of velocity for smooth momentum release
        scrollVelX = scrollVelX * 0.55 + sx * 0.45
        scrollVelY = scrollVelY * 0.55 + sy * 0.45
        sink?.gestureScroll(dx: sx, dy: sy, phase: .changed, momentumPhase: .none)
    }

    private func startScrollMomentum() {
        stopMomentum()
        var vx = scrollVelX
        var vy = scrollVelY
        var firstTick = true

        let timer = DispatchSource.makeTimerSource(queue: momentumQueue)
        timer.schedule(deadline: .now() + .milliseconds(16), repeating: .milliseconds(16))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            vx *= 0.90
            vy *= 0.90
            if hypot(vx, vy) < 0.35 {
                self.sink?.gestureScroll(dx: 0, dy: 0, phase: .none, momentumPhase: .ended)
                self.stopMomentum()
                return
            }
            let mPhase: GesturePhase = firstTick ? .began : .changed
            firstTick = false
            self.sink?.gestureScroll(dx: vx, dy: vy, phase: .none, momentumPhase: mPhase)
        }
        momentumTimer = timer
        timer.resume()
    }

    private func stopMomentum() {
        momentumTimer?.cancel()
        momentumTimer = nil
        scrollVelX = 0
        scrollVelY = 0
    }

    private func computeCentroid(_ contacts: [TouchContact]) -> CGPoint {
        var sx = 0.0
        var sy = 0.0
        for c in contacts {
            sx += c.normalizedX
            sy += c.normalizedY
        }
        let n = Double(max(1, contacts.count))
        return CGPoint(x: sx / n, y: sy / n)
    }

    private func fingerDistance(_ a: TouchContact, _ b: TouchContact) -> Double {
        hypot((a.normalizedX - b.normalizedX) * Self.aspectX, a.normalizedY - b.normalizedY)
    }

    private func fingerAngleDegrees(_ a: TouchContact, _ b: TouchContact) -> Double {
        let dx = (b.normalizedX - a.normalizedX) * Self.aspectX
        let dy = b.normalizedY - a.normalizedY
        return atan2(dy, dx) * 180.0 / .pi
    }

    private func shortestAngleDelta(from a: Double, to b: Double) -> Double {
        var d = b - a
        while d > 180.0 { d -= 360.0 }
        while d < -180.0 { d += 360.0 }
        return d
    }
}
