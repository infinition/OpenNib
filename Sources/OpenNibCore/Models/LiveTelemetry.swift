import Foundation
import Combine

public struct LiveTouchPoint: Sendable, Identifiable, Equatable {
    public let id: Int
    public let normalizedX: Double
    public let normalizedY: Double
    public let width: Int
    public let height: Int

    public init(id: Int, normalizedX: Double, normalizedY: Double, width: Int, height: Int) {
        self.id = id
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.width = width
        self.height = height
    }
}

public enum ConnectionTransport: String, Sendable, Equatable {
    case usb
    case wireless
}

public enum TiltCapabilityStatus: String, Sendable, Equatable {
    case active
    case waiting
    case unavailableHardware
    case unavailableSignal
    case manualOverride
}

@MainActor
public final class LiveTelemetry: ObservableObject {
    @Published public var isConnected: Bool = false
    @Published public var connectedSpec: TabletSpec = .intuosProSmall
    @Published public var transport: ConnectionTransport = .usb
    @Published public var batteryPercent: Int? = nil
    @Published public var isCharging: Bool = false
    @Published public var accessibilityGranted: Bool = false

    // Pen state
    @Published public var penInProximity: Bool = false
    @Published public var toolKind: StylusToolKind = .pen
    @Published public var toolID: UInt32 = 0x0823
    @Published public var toolSerial: UInt32 = 0
    @Published public var penNormalizedX: Double = 0.5
    @Published public var penNormalizedY: Double = 0.5
    @Published public var rawPressure: Int = 0
    @Published public var curvedPressure: Double = 0.0
    @Published public var tiltX: Double = 0.0
    @Published public var tiltY: Double = 0.0
    @Published public var rotation: Double = 0.0
    @Published public var distance: Int = 0
    @Published public var lowerButtonPressed: Bool = false
    @Published public var upperButtonPressed: Bool = false

    // Ghost Pen capability status
    @Published public var ghostPenTiltStatus: TiltCapabilityStatus = .waiting
    @Published public var ghostPenHoverDetected: Bool = false
    @Published public var ghostPenUsingFixedAngleFallback: Bool = false
    @Published public var systemTabletActive: Bool = false
    @Published public var systemTabletHasPressure: Bool = false

    // Pad & Ring state
    @Published public var expressKeysPressedMask: UInt8 = 0
    @Published public var expressKeysTouchedMask: UInt8 = 0
    @Published public var ringTouching: Bool = false
    @Published public var ringPosition: Int = 0
    @Published public var ringButtonPressed: Bool = false
    @Published public var activeRingModeIndex: Int = 0

    // Touch state
    @Published public var activeTouchPoints: [LiveTouchPoint] = []
    @Published public var touchTemporarilySuppressed: Bool = false

    // Driver runtime info
    @Published public var activeProfileID: UUID = UUID()
    @Published public var frontmostBundleID: String = ""
    @Published public var packetRateHz: Int = 0
    @Published public var precisionModeActive: Bool = false
    @Published public var configRevision: Int = 0

    public init() {}
}
