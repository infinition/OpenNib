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
