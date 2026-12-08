import Foundation

public struct TabletSpec: Sendable, Equatable {
    public let vendorID: Int
    public let productID: Int
    public let modelName: String
    public let xMax: Int
    public let yMax: Int
    public let pressureMax: Int
    public let touchXMax: Int
    public let touchYMax: Int
    public let touchMaxContacts: Int
    public let expressKeyCount: Int
    public let hasTouchRing: Bool
    public let hasTouch: Bool

    public static let wacomVendorID: Int = 0x056a
    public static let wirelessReceiverPID: Int = 0x0084

    public static let supportedTablets: [Int: TabletSpec] = [
        // Wacom Intuos Pro Small (PTH-451)
        0x0314: TabletSpec(
            vendorID: 0x056a,
            productID: 0x0314,
            modelName: "Wacom Intuos Pro S (PTH-451)",
            xMax: 31496,
            yMax: 19685,
            pressureMax: 2047,
            touchXMax: 4096,
            touchYMax: 4096,
            touchMaxContacts: 16,
            expressKeyCount: 6,
            hasTouchRing: true,
            hasTouch: true
        ),
        // Wacom Intuos Pro Medium (PTH-651)
        0x0315: TabletSpec(
            vendorID: 0x056a,
            productID: 0x0315,
            modelName: "Wacom Intuos Pro M (PTH-651)",
            xMax: 44704,
            yMax: 27940,
            pressureMax: 2047,
            touchXMax: 4096,
            touchYMax: 4096,
            touchMaxContacts: 16,
            expressKeyCount: 8,
            hasTouchRing: true,
            hasTouch: true
        ),
        // Wacom Intuos Pro Large (PTH-851)
        0x0317: TabletSpec(
            vendorID: 0x056a,
            productID: 0x0317,
            modelName: "Wacom Intuos Pro L (PTH-851)",
            xMax: 65024,
            yMax: 40640,
            pressureMax: 2047,
            touchXMax: 4096,
            touchYMax: 4096,
            touchMaxContacts: 16,
            expressKeyCount: 8,
            hasTouchRing: true,
            hasTouch: true
        ),
        // Wacom Intuos5 Touch S (PTH-450)
        0x0026: TabletSpec(
            vendorID: 0x056a,
            productID: 0x0026,
            modelName: "Wacom Intuos5 Touch S (PTH-450)",
            xMax: 31496,
            yMax: 19685,
            pressureMax: 2047,
            touchXMax: 4096,
            touchYMax: 4096,
            touchMaxContacts: 16,
            expressKeyCount: 6,
            hasTouchRing: true,
            hasTouch: true
        ),
        // Wacom Intuos5 Touch M (PTH-650)
        0x0027: TabletSpec(
            vendorID: 0x056a,
            productID: 0x0027,
            modelName: "Wacom Intuos5 Touch M (PTH-650)",
            xMax: 44704,
            yMax: 27940,
            pressureMax: 2047,
            touchXMax: 4096,
            touchYMax: 4096,
            touchMaxContacts: 16,
            expressKeyCount: 8,
            hasTouchRing: true,
            hasTouch: true
        ),
        // Wacom Intuos5 Touch L (PTH-850)
        0x0028: TabletSpec(
            vendorID: 0x056a,
            productID: 0x0028,
            modelName: "Wacom Intuos5 Touch L (PTH-850)",
            xMax: 65024,
            yMax: 40640,
            pressureMax: 2047,
            touchXMax: 4096,
            touchYMax: 4096,
            touchMaxContacts: 16,
            expressKeyCount: 8,
            hasTouchRing: true,
            hasTouch: true
        )
    ]

    public static let intuosProSmall = supportedTablets[0x0314]!

    public static func spec(forProductID pid: Int) -> TabletSpec? {
        supportedTablets[pid]
    }
}

public enum StylusToolKind: String, Sendable, Equatable {
    case pen
    case eraser
    case airbrush
    case artPen
    case unknown

    public var macOSPointerType: Int64 {
        switch self {
        case .eraser:
            return 3 // NX_TABLET_POINTER_ERASER
        case .pen, .airbrush, .artPen, .unknown:
            return 1 // NX_TABLET_POINTER_PEN
        }
    }

    public var l10nKey: String {
        switch self {
        case .pen: return "tool.pen"
        case .eraser: return "tool.eraser"
        case .airbrush: return "tool.airbrush"
        case .artPen: return "tool.art_pen"
        case .unknown: return "tool.unknown"
        }
    }

    /// Maps Wacom Intuos4/5/Pro hardware tool IDs (from Linux wacom_intuos_get_tool_type)
    public static func fromWacomToolID(_ toolID: UInt32) -> StylusToolKind {
        let baseID = toolID & 0x0FFF
        switch baseID {
        // Erasers (Grip Pen, Pro Pen, Classic Pen, Airbrush, Art Pen, Inking, Stroke)
        case 0x002A, 0x00FA, 0x080A, 0x081A, 0x082A, 0x083A, 0x084A, 0x085A, 0x08FA, 0x090A, 0x091A, 0x009A:
            return .eraser
        // Airbrush pens
        case 0x0112, 0x0912, 0x0913, 0x0D12:
            return .airbrush
        // Art / Marker pens (barrel rotation)
        case 0x0804, 0x0885, 0x0805, 0x0004:
            return .artPen
        // Standard pens (Grip Pen 0x823, Pro Pen 0x842, Classic 0x802, etc.)
        case 0x0022, 0x0023, 0x0802, 0x0812, 0x0822, 0x0823, 0x0832, 0x0842, 0x0852, 0x0862, 0x08E2, 0x00F2:
            return .pen
        default:
            // Fallback heuristic: Wacom Intuos eraser tool IDs consistently have low nibble 0xA
            if (baseID & 0x000F) == 0x000A {
                return .eraser
            }
            return .pen
        }
    }
}
