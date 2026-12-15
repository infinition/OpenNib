import Foundation

public struct PadState: Sendable, Equatable {
    public let expressKeysPressedMask: UInt8   // bits 0..5 (6 ExpressKeys on PTH-451)
    public let expressKeysTouchedMask: UInt8   // bits 0..5 capacitive hover
    public let ringButtonPressed: Bool
    public let ringTouching: Bool
    public let ringPosition: Int               // 0...71
}

public enum PadEvent: Sendable, Equatable {
    case expressKeyChanged(index: Int, pressed: Bool)
    case capacitiveHoverChanged(mask: UInt8)
    case ringButtonChanged(pressed: Bool)
    case ringStep(clockwise: Bool, steps: Int)
    case stateUpdated(PadState)
}

/// Stateful decoder for Wacom Intuos5 / Intuos Pro Gen 1 (PTH-451 / 0x0314) 10-byte Pad HID reports (Report ID 0x03).
public final class PadParser: @unchecked Sendable {
    public static let ringPositionsCount = 72

    private var prevPressedMask: UInt8 = 0
    private var prevTouchedMask: UInt8 = 0
    private var prevRingButton: Bool = false
    private var prevRingTouching: Bool = false
    private var prevRingPos: Int = 0
    private var ringAccumulator: Int = 0

    public init() {}

    public func reset() {
        prevPressedMask = 0
        prevTouchedMask = 0
        prevRingButton = false
        prevRingTouching = false
        prevRingPos = 0
        ringAccumulator = 0
    }

    public func parse(
        _ data: UnsafeBufferPointer<UInt8>,
        expressKeyCount: Int = 6,
        stepTicks: Int = 3,
        leftHanded: Bool = false
    ) -> [PadEvent] {
        guard data.count >= 6, data[0] == 0x03 else { return [] }

        var events: [PadEvent] = []

        // Per Linux wacom_intuos_pad for INTUOS5S..INTUOSPL:
        // data[2]: Touch Ring (bit 7 = touching, bits 0..6 = position 0..71)
        // data[3]: bit 0 = Touch Ring center mode button
        // data[4]: ExpressKeys mechanical switches (bits 0..5 on PTH-451)
        // data[5]: ExpressKeys capacitive touch sensors (bits 0..5 on PTH-451)
        let ringRaw = data[2]
        let ringTouching = (ringRaw & 0x80) != 0
        let ringPos = Int(ringRaw & 0x7F)
        let ringButton = (data[3] & 0x01) != 0

        let validMask: UInt8 = expressKeyCount >= 8 ? 0xFF : UInt8((1 << expressKeyCount) - 1)
        let rawPressed = data[4] & validMask
        let rawTouched = data[5] & validMask

        // Remap bit order when tablet is rotated 180 degrees (left-handed)
        let pressedMask = leftHanded ? reverseBits(rawPressed, count: expressKeyCount) : rawPressed
        let touchedMask = leftHanded ? reverseBits(rawTouched, count: expressKeyCount) : rawTouched

        // 1. ExpressKey press/release edges
        let diffPressed = pressedMask ^ prevPressedMask
        if diffPressed != 0 {
            for i in 0..<expressKeyCount {
                let bit = UInt8(1 << i)
                if (diffPressed & bit) != 0 {
                    let isDown = (pressedMask & bit) != 0
                    events.append(.expressKeyChanged(index: i, pressed: isDown))
                }
            }
            prevPressedMask = pressedMask
        }

        // 2. Capacitive touch hover changes
        if touchedMask != prevTouchedMask {
            prevTouchedMask = touchedMask
            events.append(.capacitiveHoverChanged(mask: touchedMask))
        }

        // 3. Touch Ring Center Button
        if ringButton != prevRingButton {
            prevRingButton = ringButton
            events.append(.ringButtonChanged(pressed: ringButton))
        }

        // 4. Touch Ring rotation delta with wrap-around across 0 <-> 71
        if ringTouching {
            if prevRingTouching {
                var delta = ringPos - prevRingPos
                let half = Self.ringPositionsCount / 2
                if delta > half {
                    delta -= Self.ringPositionsCount
                } else if delta < -half {
                    delta += Self.ringPositionsCount
                }
                // Guard against noisy giant jumps
                if abs(delta) <= 20 {
                    // On Intuos5/Pro, increasing position index runs clockwise; 180 deg rotation keeps CW = CW
                    ringAccumulator += delta
                    let threshold = max(1, stepTicks)
                    if abs(ringAccumulator) >= threshold {
                        let steps = abs(ringAccumulator) / threshold
                        let clockwise = ringAccumulator > 0
                        ringAccumulator %= threshold
                        events.append(.ringStep(clockwise: clockwise, steps: steps))
                    }
                }
            } else {
                ringAccumulator = 0
            }
            prevRingPos = ringPos
        } else {
            ringAccumulator = 0
        }
        prevRingTouching = ringTouching

        events.append(.stateUpdated(PadState(
            expressKeysPressedMask: pressedMask,
            expressKeysTouchedMask: touchedMask,
            ringButtonPressed: ringButton,
            ringTouching: ringTouching,
            ringPosition: ringPos
        )))

        return events
    }

    private func reverseBits(_ value: UInt8, count: Int) -> UInt8 {
        var out: UInt8 = 0
        for i in 0..<count {
            if (value & UInt8(1 << i)) != 0 {
                out |= UInt8(1 << (count - 1 - i))
            }
        }
        return out
    }
}

/// Pure state machine combining mechanical ExpressKey switches with optional capacitive touch-to-press
/// (for compatible tablets such as Intuos5 / Intuos Pro Gen 1). Guarantees zero double-triggers when
/// both touching and clicking the same key, debounces accidental brushes, and cleanly releases keys.
public struct CapacitiveExpressKeyCoordinator: Sendable {
    public private(set) var physicalMask: UInt8 = 0
    public private(set) var touchedMask: UInt8 = 0
    public private(set) var capacitiveActivatedMask: UInt8 = 0
    public private(set) var effectiveMask: UInt8 = 0
    private var touchStartTimes: [Int: TimeInterval] = [:]

    public init() {}

    public mutating func reset(keyCount: Int = 8) -> [(index: Int, pressed: Bool)] {
        let prev = effectiveMask
        physicalMask = 0
        touchedMask = 0
        capacitiveActivatedMask = 0
        effectiveMask = 0
        touchStartTimes.removeAll()

        var releases: [(Int, Bool)] = []
        for i in 0..<min(8, keyCount) {
            if (prev & UInt8(1 << i)) != 0 {
                releases.append((i, false))
            }
        }
        return releases
    }

    public mutating func updatePhysical(
        mask: UInt8,
        keyCount: Int,
        capacitiveEnabled: Bool,
        hardwareSupported: Bool
    ) -> [(index: Int, pressed: Bool)] {
        physicalMask = mask
        for i in 0..<min(8, keyCount) {
            if (mask & UInt8(1 << i)) != 0 {
                touchStartTimes.removeValue(forKey: i)
            }
        }
        return reconcile(keyCount: keyCount, capacitiveEnabled: capacitiveEnabled, hardwareSupported: hardwareSupported)
    }

    public mutating func updateCapacitiveTouch(
        mask: UInt8,
        keyCount: Int,
        enabled: Bool,
        hardwareSupported: Bool,
        delayMs: Int,
        now: TimeInterval
    ) -> (transitions: [(index: Int, pressed: Bool)], newlyPendingIndices: [Int]) {
        guard hardwareSupported && enabled else {
            touchedMask = 0
            capacitiveActivatedMask = 0
            touchStartTimes.removeAll()
            let transitions = reconcile(keyCount: keyCount, capacitiveEnabled: false, hardwareSupported: hardwareSupported)
            return (transitions, [])
        }

        let prevTouched = touchedMask
        touchedMask = mask

        var newlyPending: [Int] = []
        let clampedDelay = max(0, min(500, delayMs))

        for i in 0..<min(8, keyCount) {
            let bit = UInt8(1 << i)
            let isTouched = (mask & bit) != 0
            let wasTouched = (prevTouched & bit) != 0

            if isTouched && !wasTouched {
                if clampedDelay == 0 {
                    capacitiveActivatedMask |= bit
                    touchStartTimes.removeValue(forKey: i)
                } else if (capacitiveActivatedMask & bit) == 0 && (physicalMask & bit) == 0 {
                    touchStartTimes[i] = now
                    newlyPending.append(i)
                }
            } else if !isTouched {
                touchStartTimes.removeValue(forKey: i)
                capacitiveActivatedMask &= ~bit
            }
        }

        let transitions = reconcile(keyCount: keyCount, capacitiveEnabled: true, hardwareSupported: true)
        return (transitions, newlyPending)
    }

    public mutating func evaluatePending(
        keyCount: Int,
        enabled: Bool,
        hardwareSupported: Bool,
        delayMs: Int,
        now: TimeInterval
    ) -> [(index: Int, pressed: Bool)] {
        guard hardwareSupported && enabled else {
            capacitiveActivatedMask = 0
            touchStartTimes.removeAll()
            return reconcile(keyCount: keyCount, capacitiveEnabled: false, hardwareSupported: hardwareSupported)
        }

        let delaySec = Double(max(0, min(500, delayMs))) / 1000.0
        for (idx, startTime) in touchStartTimes {
            guard idx >= 0 && idx < min(8, keyCount) else {
                touchStartTimes.removeValue(forKey: idx)
                continue
            }
            let bit = UInt8(1 << idx)
            if (touchedMask & bit) == 0 {
                touchStartTimes.removeValue(forKey: idx)
            } else if (now - startTime) >= delaySec - 0.001 {
                capacitiveActivatedMask |= bit
                touchStartTimes.removeValue(forKey: idx)
            }
        }

        return reconcile(keyCount: keyCount, capacitiveEnabled: true, hardwareSupported: true)
    }

    public mutating func setCapacitiveEnabled(
        _ enabled: Bool,
        hardwareSupported: Bool,
        keyCount: Int
    ) -> [(index: Int, pressed: Bool)] {
        if !enabled || !hardwareSupported {
            capacitiveActivatedMask = 0
            touchStartTimes.removeAll()
        }
        return reconcile(keyCount: keyCount, capacitiveEnabled: enabled, hardwareSupported: hardwareSupported)
    }

    private mutating func reconcile(
        keyCount: Int,
        capacitiveEnabled: Bool,
        hardwareSupported: Bool
    ) -> [(index: Int, pressed: Bool)] {
        let capMask: UInt8 = (capacitiveEnabled && hardwareSupported) ? capacitiveActivatedMask : 0
        let newEffective = physicalMask | capMask
        let diff = newEffective ^ effectiveMask
        guard diff != 0 else { return [] }

        effectiveMask = newEffective
        var transitions: [(Int, Bool)] = []
        for i in 0..<min(8, keyCount) {
            let bit = UInt8(1 << i)
            if (diff & bit) != 0 {
                transitions.append((i, (newEffective & bit) != 0))
            }
        }
        return transitions
    }
}
