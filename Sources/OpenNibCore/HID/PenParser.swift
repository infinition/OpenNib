import Foundation

public struct PenSample: Sendable, Equatable {
    public let rawX: Int
    public let rawY: Int
    public let pressure: Int         // 0...2047
    public let tiltX: Double         // -1.0...1.0
    public let tiltY: Double         // -1.0...1.0
    public let distance: Int         // 0...63
    public let lowerButton: Bool
    public let upperButton: Bool
    public let rotation: Double      // degrees 0...360 (Art Pen)
    public let wheel: Double         // 0.0...1.0 (Airbrush)
    public let toolKind: StylusToolKind
    public let toolID: UInt32
    public let serial: UInt32
}

public enum PenPacketEvent: Sendable, Equatable {
    case proximityEnter(toolID: UInt32, serial: UInt32, toolKind: StylusToolKind)
    case proximityLeave(toolID: UInt32, serial: UInt32, toolKind: StylusToolKind)
    case inRange
    case sample(PenSample)
}

/// Stateful decoder for Wacom Intuos5 / Intuos Pro Gen 1 (PTH-451 / 0x0314) 10-byte Pen HID reports (Report ID 0x02).
public final class PenParser: @unchecked Sendable {
    public private(set) var inProximity: Bool = false
    public private(set) var currentToolID: UInt32 = 0x0823
    public private(set) var currentSerial: UInt32 = 0
    public private(set) var currentToolKind: StylusToolKind = .pen
    private var lastRotation: Double = 0.0
    private var lastWheel: Double = 0.0

    public init() {}

    public func reset() {
        inProximity = false
        lastRotation = 0.0
        lastWheel = 0.0
    }

    public func parse(_ data: UnsafeBufferPointer<UInt8>, pressureMax: Int = 2047) -> PenPacketEvent? {
        guard data.count >= 10, data[0] == 0x02 else { return nil }
        let b1 = data[1]

        // 1. Entering proximity: (data[1] & 0xfc) == 0xc0
        if (b1 & 0xFC) == 0xC0 {
            let toolID: UInt32 =
                (UInt32(data[2]) << 4) |
                (UInt32(data[3]) >> 4) |
                (UInt32(data[7] & 0x0F) << 16) |
                (UInt32(data[8] & 0xF0) << 8)
            let serial: UInt32 =
                (UInt32(data[3] & 0x0F) << 28) |
                (UInt32(data[4]) << 20) |
                (UInt32(data[5]) << 12) |
                (UInt32(data[6]) << 4) |
                (UInt32(data[7]) >> 4)
            let kind = StylusToolKind.fromWacomToolID(toolID)
            currentToolID = toolID
            currentSerial = serial
            currentToolKind = kind
            inProximity = true
            lastRotation = 0.0
            lastWheel = 0.0
            return .proximityEnter(toolID: toolID, serial: serial, toolKind: kind)
        }

        // 2. Leaving proximity: (data[1] & 0xfe) == 0x80
        if (b1 & 0xFE) == 0x80 {
            let prevID = currentToolID
            let prevSerial = currentSerial
            let prevKind = currentToolKind
            inProximity = false
            lastRotation = 0.0
            lastWheel = 0.0
            return .proximityLeave(toolID: prevID, serial: prevSerial, toolKind: prevKind)
        }

        // 3. In range / high hover without full coordinates: (data[1] & 0xfe) == 0x20
        if (b1 & 0xFE) == 0x20 {
            return .inRange
        }

        // Ensure proximity flag if a packet arrived while already hovering before driver start
        if !inProximity {
            inProximity = true
        }

        // Coordinates shared across pen packet subtypes (Intuos3/4/5/Pro encoding)
        let x = (Int(data[2]) << 9) | (Int(data[3]) << 1) | ((Int(data[9]) >> 1) & 0x01)
        let y = (Int(data[4]) << 9) | (Int(data[5]) << 1) | (Int(data[9]) & 0x01)
        let distance = (Int(data[9]) >> 2) & 0x3F
        let lowerButton = (b1 & 0x02) != 0
        let upperButton = (b1 & 0x04) != 0

        // 4. Secondary Art Pen / Airbrush packet (bit 4 set or subtype 0x06 / 0x02)
        // Per wacom_intuos_general:
        // Standard pen data has (data[1] & 0xb8) == 0xa0
        if (b1 & 0xB8) == 0xA0 {
            var pressure = (Int(data[6]) << 2) | ((Int(data[7]) >> 6) & 0x03)
            if pressureMax >= 2047 {
                pressure = (pressure << 1) | Int(b1 & 0x01)
            }
            let rawTiltX = (((Int(data[7]) << 1) & 0x7E) | (Int(data[8]) >> 7)) - 64
            let rawTiltY = (Int(data[8]) & 0x7F) - 64
            let tiltX = max(-1.0, min(1.0, Double(rawTiltX) / 64.0))
            let tiltY = max(-1.0, min(1.0, Double(rawTiltY) / 64.0))

            return .sample(PenSample(
                rawX: x,
                rawY: y,
                pressure: pressure,
                tiltX: tiltX,
                tiltY: tiltY,
                distance: distance,
                lowerButton: lowerButton,
                upperButton: upperButton,
                rotation: lastRotation,
                wheel: lastWheel,
                toolKind: currentToolKind,
                toolID: currentToolID,
                serial: currentSerial
            ))
        }

        // Art Pen rotation packet: (data[1] & 0x06) == 0x06 and (data[1] & 0xF0) == 0xE0 or 0xA0/0x20
        let packetType = (b1 >> 1) & 0x0F
        if packetType == 0x03 || (b1 & 0xF0) == 0xE0 {
            // Art Pen 10-bit rotation (-900...899 -> degrees)
            let rawRot = ((Int(data[6]) << 2) | ((Int(data[7]) >> 6) & 0x03))
            // Map Wacom 0...1799 or 0...1023 to 0...360 degrees
            let deg = (Double(rawRot) / 1024.0) * 360.0
            lastRotation = deg.truncatingRemainder(dividingBy: 360.0)
            return nil
        }

        if currentToolKind == .airbrush && ((b1 & 0xB8) == 0xA8 || packetType == 0x01) {
            let rawWheel = (Int(data[6]) << 2) | ((Int(data[7]) >> 6) & 0x03)
            lastWheel = max(0.0, min(1.0, Double(rawWheel) / 1023.0))
            return nil
        }

        return nil
    }
}
