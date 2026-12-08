import Foundation

public struct TouchContact: Sendable, Equatable {
    public let id: Int
    public let rawX: Int        // 0...4095
    public let rawY: Int        // 0...4095
    public let normalizedX: Double
    public let normalizedY: Double
    public let width: Int
    public let height: Int
    public let timestamp: TimeInterval

    public init(id: Int, rawX: Int, rawY: Int, xMax: Int, yMax: Int, width: Int, height: Int, timestamp: TimeInterval) {
        self.id = id
        self.rawX = rawX
        self.rawY = rawY
        self.normalizedX = max(0.0, min(1.0, Double(rawX) / Double(max(1, xMax))))
        self.normalizedY = max(0.0, min(1.0, Double(rawY) / Double(max(1, yMax))))
        self.width = width
        self.height = height
        self.timestamp = timestamp
    }
}

public struct TouchFrame: Sendable, Equatable {
    public let contacts: [TouchContact]
    public let timestamp: TimeInterval
}

/// Stateful decoder for Wacom Intuos5 / Intuos Pro Gen 1 (wacom_bpt3_touch) 64-byte multi-touch reports (Interface 0xFF00, Report ID 0x02).
public final class TouchParser: @unchecked Sendable {
    private var activeContacts: [Int: TouchContact] = [:]

    public init() {}

    public func reset() {
        activeContacts.removeAll()
    }

    public func parse(
        _ data: UnsafeBufferPointer<UInt8>,
        xMax: Int = 4096,
        yMax: Int = 4096,
        leftHanded: Bool = false,
        timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> TouchFrame? {
        guard data.count >= 10, data[0] == 0x02 else { return nil }

        // Per Linux wacom_bpt3_touch:
        // data[1] & 0x07 = count of 8-byte sub-messages starting at offset 2 (up to 7)
        let count = Int(data[1] & 0x07)
        var changed = false

        for i in 0..<count {
            let offset = 2 + (8 * i)
            guard offset + 7 < data.count else { break }
            let msgID = Int(data[offset])

            if msgID >= 2 && msgID <= 17 {
                // Finger contact slot
                let isTouching = (data[offset + 1] & 0x80) != 0
                if isTouching {
                    var x = (Int(data[offset + 2]) << 4) | (Int(data[offset + 4]) >> 4)
                    var y = (Int(data[offset + 3]) << 4) | (Int(data[offset + 4]) & 0x0F)
                    if leftHanded {
                        x = max(0, xMax - x)
                        y = max(0, yMax - y)
                    }
                    let w = Int(data[offset + 5])
                    let h = Int(data[offset + 6])
                    activeContacts[msgID] = TouchContact(
                        id: msgID,
                        rawX: x,
                        rawY: y,
                        xMax: xMax,
                        yMax: yMax,
                        width: w,
                        height: h,
                        timestamp: timestamp
                    )
                } else {
                    activeContacts.removeValue(forKey: msgID)
                }
                changed = true
            } else if msgID == 0x80 {
                // Hardware button / touch switch status sub-message; ignored for finger slots
                continue
            }
        }

        // Safety prune: drop contacts that have not updated in > 2.0s (avoids dropping a stationary finger while preventing stuck contacts)
        let staleCutoff = timestamp - 2.0
        let beforePrune = activeContacts.count
        activeContacts = activeContacts.filter { $0.value.timestamp >= staleCutoff }
        if activeContacts.count != beforePrune {
            changed = true
        }

        // If count == 0 and no contacts active, still emit clear frame if anything was active
        if count == 0 && !activeContacts.isEmpty {
            activeContacts.removeAll()
            changed = true
        }

        guard changed else { return nil }
        let sorted = activeContacts.values.sorted { $0.id < $1.id }
        return TouchFrame(contacts: sorted, timestamp: timestamp)
    }
}
