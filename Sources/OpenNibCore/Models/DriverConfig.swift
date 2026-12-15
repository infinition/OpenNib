import Foundation
import Carbon.HIToolbox

public enum PressurePreset: String, Codable, CaseIterable, Sendable {
    case soft
    case normal
    case firm
    case custom
}

public enum EraserBehavior: String, Codable, CaseIterable, Sendable {
    case nativeEraser
    case rightClick
    case disabled
}

public enum LEDBrightness: Int, Codable, CaseIterable, Sendable {
    case off = 0
    case low = 1
    case medium = 2
    case high = 3

    /// Encoded luminance nibble for Intuos5 / Intuos Pro Feature Report 0x20.
    /// Per Linux wacom_sys.c: 0=Low, 1=Medium, 2=High, 3=Off.
    public var hardwareValue: UInt8 {
        switch self {
        case .low: return 0
        case .medium: return 1
        case .high: return 2
        case .off: return 3
        }
    }
}

public enum PinchZoomMode: String, Codable, CaseIterable, Sendable {
    case nativeMagnify
    case ctrlScroll
    case optionScroll
    case cmdPlusMinus
    case disabled
}

public enum DisplayTarget: Codable, Sendable, Equatable, Hashable {
    case main
    case all
    case displayID(UInt32)
}

public struct ActiveAreaRect: Codable, Sendable, Equatable {
    /// Normalized 0.0...1.0 coordinates inside tablet hardware area
    public var x: Double = 0.0
    public var y: Double = 0.0
    public var width: Double = 1.0
    public var height: Double = 1.0

    public static let full = ActiveAreaRect(x: 0, y: 0, width: 1, height: 1)

    public init(x: Double = 0, y: Double = 0, width: Double = 1, height: Double = 1) {
        self.x = max(0, min(0.95, x))
        self.y = max(0, min(0.95, y))
        self.width = max(0.05, min(1.0 - self.x, width))
        self.height = max(0.05, min(1.0 - self.y, height))
    }
}

public struct PressureSettings: Codable, Sendable, Equatable {
    public var preset: PressurePreset = .normal
    public var gamma: Double = 1.0          // < 1.0 softer, > 1.0 firmer
    public var threshold: Double = 0.008    // tip activation deadzone
    public var maxClamp: Double = 0.98      // full pressure reach

    public init(preset: PressurePreset = .normal, gamma: Double = 1.0, threshold: Double = 0.008, maxClamp: Double = 0.98) {
        self.preset = preset
        self.gamma = gamma
        self.threshold = threshold
        self.maxClamp = maxClamp
    }

    public mutating func applyPreset(_ preset: PressurePreset) {
        self.preset = preset
        switch preset {
        case .soft:
            self.gamma = 0.65
            self.threshold = 0.005
            self.maxClamp = 0.92
        case .normal:
            self.gamma = 1.0
            self.threshold = 0.008
            self.maxClamp = 0.98
        case .firm:
            self.gamma = 1.55
            self.threshold = 0.015
            self.maxClamp = 1.0
        case .custom:
            break
        }
    }
}

public enum PenTrackingMode: String, Codable, CaseIterable, Sendable {
    case absolute
    case relative
}

public struct PenSettings: Codable, Sendable, Equatable {
    public var trackingMode: PenTrackingMode = .absolute
    public var relativeSpeed: Double = 1.25
    public var displayTarget: DisplayTarget = .main
    public var forceProportions: Bool = true
    public var leftHanded: Bool = false
    public var activeArea: ActiveAreaRect = .full
    public var smoothing: Double = 0.15          // 0.0 = raw, 0.5 = smooth
    public var precisionScale: Double = 0.35     // precision mode slowdown
    public var pressure: PressureSettings = PressureSettings()
    public var lowerButton: DriverAction = .mouse(.middle)
    public var upperButton: DriverAction = .mouse(.right)
    public var hoverClick: Bool = true
    public var eraserBehavior: EraserBehavior = .nativeEraser
    public var emitTabletPointerEvents: Bool = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trackingMode = try c.decodeIfPresent(PenTrackingMode.self, forKey: .trackingMode) ?? .absolute
        relativeSpeed = try c.decodeIfPresent(Double.self, forKey: .relativeSpeed) ?? 1.25
        displayTarget = try c.decodeIfPresent(DisplayTarget.self, forKey: .displayTarget) ?? .main
        forceProportions = try c.decodeIfPresent(Bool.self, forKey: .forceProportions) ?? true
        leftHanded = try c.decodeIfPresent(Bool.self, forKey: .leftHanded) ?? false
        activeArea = try c.decodeIfPresent(ActiveAreaRect.self, forKey: .activeArea) ?? .full
        smoothing = try c.decodeIfPresent(Double.self, forKey: .smoothing) ?? 0.15
        precisionScale = try c.decodeIfPresent(Double.self, forKey: .precisionScale) ?? 0.35
        pressure = try c.decodeIfPresent(PressureSettings.self, forKey: .pressure) ?? PressureSettings()
        lowerButton = try c.decodeIfPresent(DriverAction.self, forKey: .lowerButton) ?? .mouse(.middle)
        upperButton = try c.decodeIfPresent(DriverAction.self, forKey: .upperButton) ?? .mouse(.right)
        hoverClick = try c.decodeIfPresent(Bool.self, forKey: .hoverClick) ?? true
        eraserBehavior = try c.decodeIfPresent(EraserBehavior.self, forKey: .eraserBehavior) ?? .nativeEraser
        emitTabletPointerEvents = try c.decodeIfPresent(Bool.self, forKey: .emitTabletPointerEvents) ?? true
    }
}

public struct RadialSliceConfig: Codable, Sendable, Equatable, Identifiable {
    public var id: Int
    public var customLabel: String?
    public var action: DriverAction

    public init(id: Int, customLabel: String? = nil, action: DriverAction) {
        self.id = id
        self.customLabel = customLabel
        self.action = action
    }

    @MainActor
    public func displayLabel(l10n: L10n = .shared) -> String {
        if let customLabel, !customLabel.isEmpty {
            return customLabel
        }
        return action.shortHUDLabel(l10n: l10n)
    }

    public static func defaultSlices() -> [RadialSliceConfig] {
        [
            RadialSliceConfig(id: 0, action: .keyCombo(keyCode: UInt16(kVK_ANSI_Z), modifiers: [.command])),
            RadialSliceConfig(id: 1, action: .keyCombo(keyCode: UInt16(kVK_ANSI_Z), modifiers: [.command, .shift])),
            RadialSliceConfig(id: 2, action: .keyCombo(keyCode: UInt16(kVK_ANSI_S), modifiers: [.command])),
            RadialSliceConfig(id: 3, action: .special(.toggleTouch)),
            RadialSliceConfig(id: 4, action: .special(.displayToggle)),
            RadialSliceConfig(id: 5, action: .keyCombo(keyCode: UInt16(kVK_Space), modifiers: [])),
            RadialSliceConfig(id: 6, action: .keyCombo(keyCode: UInt16(kVK_ANSI_C), modifiers: [.command])),
            RadialSliceConfig(id: 7, action: .keyCombo(keyCode: UInt16(kVK_ANSI_V), modifiers: [.command]))
        ]
    }
}

public struct RingModeConfig: Codable, Sendable, Equatable, Identifiable {
    public var id: Int
    public var nameKey: String
    public var customName: String?
    public var clockwise: DriverAction
    public var counterClockwise: DriverAction
    /// Number of raw ring ticks (out of 72 per revolution) per step trigger
    public var stepTicks: Int

    public init(id: Int, nameKey: String, customName: String? = nil, clockwise: DriverAction, counterClockwise: DriverAction, stepTicks: Int = 3) {
        self.id = id
        self.nameKey = nameKey
        self.customName = customName
        self.clockwise = clockwise
        self.counterClockwise = counterClockwise
        self.stepTicks = stepTicks
    }

    @MainActor
    public func displayName(l10n: L10n = .shared) -> String {
        if let customName, !customName.isEmpty {
            return customName
        }
        return l10n.t(nameKey)
    }
}

public struct PadSettings: Codable, Sendable, Equatable {
    /// ExpressKeys (6 on PTH-451/450 S, up to 8 on PTH-651/851 M/L)
    public var expressKeys: [DriverAction]
    public var capacitiveHUDEnabled: Bool = true
    public var capacitiveTouchToPress: Bool = false
    public var capacitiveTouchDelayMs: Int = 60
    public var ledBrightness: LEDBrightness = .medium
    public var cropLedBrightness: LEDBrightness = .low
    public var activeRingModeIndex: Int = 0
    public var ringModes: [RingModeConfig]
    public var radialMenu: [RadialSliceConfig]

    public init(
        expressKeys: [DriverAction],
        capacitiveHUDEnabled: Bool = true,
        capacitiveTouchToPress: Bool = false,
        capacitiveTouchDelayMs: Int = 60,
        ledBrightness: LEDBrightness = .medium,
        cropLedBrightness: LEDBrightness = .low,
        activeRingModeIndex: Int = 0,
        ringModes: [RingModeConfig],
        radialMenu: [RadialSliceConfig] = RadialSliceConfig.defaultSlices()
    ) {
        self.expressKeys = expressKeys
        self.capacitiveHUDEnabled = capacitiveHUDEnabled
        self.capacitiveTouchToPress = capacitiveTouchToPress
        self.capacitiveTouchDelayMs = capacitiveTouchDelayMs
        self.ledBrightness = ledBrightness
        self.cropLedBrightness = cropLedBrightness
        self.activeRingModeIndex = activeRingModeIndex
        self.ringModes = ringModes
        self.radialMenu = radialMenu
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        expressKeys = try c.decodeIfPresent([DriverAction].self, forKey: .expressKeys) ?? Array(repeating: .none, count: 8)
        capacitiveHUDEnabled = try c.decodeIfPresent(Bool.self, forKey: .capacitiveHUDEnabled) ?? true
        capacitiveTouchToPress = try c.decodeIfPresent(Bool.self, forKey: .capacitiveTouchToPress) ?? false
        capacitiveTouchDelayMs = try c.decodeIfPresent(Int.self, forKey: .capacitiveTouchDelayMs) ?? 60
        ledBrightness = try c.decodeIfPresent(LEDBrightness.self, forKey: .ledBrightness) ?? .medium
        cropLedBrightness = try c.decodeIfPresent(LEDBrightness.self, forKey: .cropLedBrightness) ?? .low
        activeRingModeIndex = try c.decodeIfPresent(Int.self, forKey: .activeRingModeIndex) ?? 0
        ringModes = try c.decodeIfPresent([RingModeConfig].self, forKey: .ringModes) ?? DriverConfig.defaultRingModes()
        radialMenu = try c.decodeIfPresent([RadialSliceConfig].self, forKey: .radialMenu) ?? RadialSliceConfig.defaultSlices()
    }

    public mutating func ensureExpressKeyCount(_ count: Int) {
        while expressKeys.count < count {
            expressKeys.append(.none)
        }
    }
}

public struct TouchSettings: Codable, Sendable, Equatable {
    public var enabled: Bool = true
    public var palmRejectionCooldownMs: Int = 300
    public var pointerSpeed: Double = 1.15
    public var naturalScrolling: Bool = true
    public var scrollSpeed: Double = 1.0
    public var scrollMomentum: Bool = true
    public var tapToClick: Bool = true
    public var doubleTapDrag: Bool = true
    public var twoFingerTapRightClick: Bool = true
    public var pinchZoomMode: PinchZoomMode = .nativeMagnify
    public var pinchSensitivity: Double = 1.0
    public var rotateEnabled: Bool = true
    public var rotateSensitivity: Double = 1.0
    public var threeFingerDrag: Bool = false
    public var threeFingerTap: DriverAction = .mouse(.middle)
    public var threeFingerSwipeUp: DriverAction = .special(.missionControl)
    public var threeFingerSwipeDown: DriverAction = .special(.appExpose)
    public var threeFingerSwipeLeft: DriverAction = .special(.spaceRight)
    public var threeFingerSwipeRight: DriverAction = .special(.spaceLeft)
    public var fourFingerTap: DriverAction = .keyCombo(keyCode: UInt16(kVK_ANSI_Z), modifiers: [.command])

    public init() {}
}

public struct AppProfile: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var nameKey: String?
    public var customName: String?
    public var bundleIdentifiers: [String]
    public var isDefault: Bool
    public var pen: PenSettings
    public var pad: PadSettings
    public var touch: TouchSettings

    public init(
        id: UUID = UUID(),
        nameKey: String? = nil,
        customName: String? = nil,
        bundleIdentifiers: [String] = [],
        isDefault: Bool = false,
        pen: PenSettings = PenSettings(),
        pad: PadSettings,
        touch: TouchSettings = TouchSettings()
    ) {
        self.id = id
        self.nameKey = nameKey
        self.customName = customName
        self.bundleIdentifiers = bundleIdentifiers
        self.isDefault = isDefault
        self.pen = pen
        self.pad = pad
        self.touch = touch
    }

    @MainActor
    public func displayName(l10n: L10n = .shared) -> String {
        if let customName, !customName.isEmpty {
            return customName
        }
        if let nameKey {
            return l10n.t(nameKey)
        }
        return l10n.t("profiles.default_name")
    }
}

public enum GhostPenStyle: String, Codable, CaseIterable, Sendable {
    case digital
    case sharp
    case flat
    case applePencil1
    case applePencil2
    case applePencilUSBC
    case applePencilPro

    public var isApplePencil: Bool {
        switch self {
        case .applePencil1, .applePencil2, .applePencilUSBC, .applePencilPro:
            return true
        case .digital, .sharp, .flat:
            return false
        }
    }

    public var supportsHardwarePressure: Bool {
        self != .applePencilUSBC
    }
}

/// Configuration for the optional Ghost Pen on-screen virtual stylus overlay.
/// Adapted from Ghost Pen by Ireh Choi (https://github.com/iretional/ghost-pen), MIT License.
public struct GhostPenSettings: Codable, Sendable, Equatable {
    public static let defaultFillHex = "#2D3036"
    public static let defaultStrokeHex = "#F5F5F5"
    public static let defaultFillOpacity = 1.0
    public static let defaultStrokeOpacity = 0.86

    public var enabled: Bool = false
    public var followSystemTablets: Bool = false    // observe macOS Sidecar / Apple Pencil & system tablets (read-only)
    public var style: GhostPenStyle = .digital
    public var opacity: Double = 0.93
    public var scale: Double = 1.2
    public var cameraElevation: Double = 65.0       // degrees (20...90)
    public var smoothness: Double = 0.55            // 0...1 (One-Euro tilt smoothing)
    public var tiltSensitivity: Double = 1.25       // 0.5...2.5 tilt angle gain for clearer intermediate angles
    public var hoverTiltTolerance: Double = 0.65    // 0...1 high-hover tilt hold and EMR distance compensation
    public var hoverLift: Double = 10.0             // points above cursor while hovering (0...40)
    public var holdMs: Double = 120.0               // ms to hold after proximity loss (50...500)
    public var predictionMs: Double = 3.0           // cursor lead time in ms (0...10)
    public var alwaysShow: Bool = false
    public var showShadow: Bool = true
    public var showPressureRing: Bool = true
    public var flipTiltX: Bool = false
    public var flipTiltY: Bool = false
    public var manualTilt: Bool = false
    public var manualTiltAngle: Double = 65.0       // degrees (0...360)
    public var autoFallbackWithoutTilt: Bool = true // automatically use manualTiltAngle when hardware/stylus lacks tilt
    public var fillHex: String = GhostPenSettings.defaultFillHex
    public var fillOpacity: Double = GhostPenSettings.defaultFillOpacity
    public var strokeHex: String = GhostPenSettings.defaultStrokeHex
    public var strokeOpacity: Double = GhostPenSettings.defaultStrokeOpacity

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        followSystemTablets = try c.decodeIfPresent(Bool.self, forKey: .followSystemTablets) ?? false
        style = try c.decodeIfPresent(GhostPenStyle.self, forKey: .style) ?? .digital
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 0.93
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1.2
        cameraElevation = try c.decodeIfPresent(Double.self, forKey: .cameraElevation) ?? 65.0
        smoothness = try c.decodeIfPresent(Double.self, forKey: .smoothness) ?? 0.55
        tiltSensitivity = try c.decodeIfPresent(Double.self, forKey: .tiltSensitivity) ?? 1.25
        hoverTiltTolerance = try c.decodeIfPresent(Double.self, forKey: .hoverTiltTolerance) ?? 0.65
        hoverLift = try c.decodeIfPresent(Double.self, forKey: .hoverLift) ?? 10.0
        holdMs = try c.decodeIfPresent(Double.self, forKey: .holdMs) ?? 120.0
        predictionMs = try c.decodeIfPresent(Double.self, forKey: .predictionMs) ?? 3.0
        alwaysShow = try c.decodeIfPresent(Bool.self, forKey: .alwaysShow) ?? false
        showShadow = try c.decodeIfPresent(Bool.self, forKey: .showShadow) ?? true
        showPressureRing = try c.decodeIfPresent(Bool.self, forKey: .showPressureRing) ?? true
        flipTiltX = try c.decodeIfPresent(Bool.self, forKey: .flipTiltX) ?? false
        flipTiltY = try c.decodeIfPresent(Bool.self, forKey: .flipTiltY) ?? false
        manualTilt = try c.decodeIfPresent(Bool.self, forKey: .manualTilt) ?? false
        manualTiltAngle = try c.decodeIfPresent(Double.self, forKey: .manualTiltAngle) ?? 65.0
        autoFallbackWithoutTilt = try c.decodeIfPresent(Bool.self, forKey: .autoFallbackWithoutTilt) ?? true
        fillHex = try c.decodeIfPresent(String.self, forKey: .fillHex) ?? Self.defaultFillHex
        fillOpacity = try c.decodeIfPresent(Double.self, forKey: .fillOpacity) ?? Self.defaultFillOpacity
        strokeHex = try c.decodeIfPresent(String.self, forKey: .strokeHex) ?? Self.defaultStrokeHex
        strokeOpacity = try c.decodeIfPresent(Double.self, forKey: .strokeOpacity) ?? Self.defaultStrokeOpacity
    }
}

public struct DriverConfig: Codable, Sendable, Equatable {
    public var language: AppLanguage = .system
    public var autoSwitchProfiles: Bool = true
    public var launchAtLogin: Bool = false
    public var lowBatteryAlertEnabled: Bool = true
    public var lowBatteryThresholdPercent: Int = 15
    public var ghostPen: GhostPenSettings = GhostPenSettings()
    public var profiles: [AppProfile]

    public init(
        language: AppLanguage = .system,
        autoSwitchProfiles: Bool = true,
        launchAtLogin: Bool = false,
        lowBatteryAlertEnabled: Bool = true,
        lowBatteryThresholdPercent: Int = 15,
        ghostPen: GhostPenSettings = GhostPenSettings(),
        profiles: [AppProfile] = DriverConfig.builtInProfiles()
    ) {
        self.language = language
        self.autoSwitchProfiles = autoSwitchProfiles
        self.launchAtLogin = launchAtLogin
        self.lowBatteryAlertEnabled = lowBatteryAlertEnabled
        self.lowBatteryThresholdPercent = lowBatteryThresholdPercent
        self.ghostPen = ghostPen
        self.profiles = profiles
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
        autoSwitchProfiles = try c.decodeIfPresent(Bool.self, forKey: .autoSwitchProfiles) ?? true
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        lowBatteryAlertEnabled = try c.decodeIfPresent(Bool.self, forKey: .lowBatteryAlertEnabled) ?? true
        lowBatteryThresholdPercent = try c.decodeIfPresent(Int.self, forKey: .lowBatteryThresholdPercent) ?? 15
        ghostPen = try c.decodeIfPresent(GhostPenSettings.self, forKey: .ghostPen) ?? GhostPenSettings()
        profiles = try c.decodeIfPresent([AppProfile].self, forKey: .profiles) ?? DriverConfig.builtInProfiles()
    }

    public static func defaultRingModes() -> [RingModeConfig] {
        [
            RingModeConfig(
                id: 0,
                nameKey: "ring.mode.brush_size",
                clockwise: .keyCombo(keyCode: UInt16(kVK_ANSI_RightBracket), modifiers: []),
                counterClockwise: .keyCombo(keyCode: UInt16(kVK_ANSI_LeftBracket), modifiers: []),
                stepTicks: 3
            ),
            RingModeConfig(
                id: 1,
                nameKey: "ring.mode.zoom",
                clockwise: .scrollZoom(.zoomIn),
                counterClockwise: .scrollZoom(.zoomOut),
                stepTicks: 3
            ),
            RingModeConfig(
                id: 2,
                nameKey: "ring.mode.scroll",
                clockwise: .scrollZoom(.scrollDown),
                counterClockwise: .scrollZoom(.scrollUp),
                stepTicks: 2
            ),
            RingModeConfig(
                id: 3,
                nameKey: "ring.mode.undo_redo",
                clockwise: .keyCombo(keyCode: UInt16(kVK_ANSI_Z), modifiers: [.command, .shift]),
                counterClockwise: .keyCombo(keyCode: UInt16(kVK_ANSI_Z), modifiers: [.command]),
                stepTicks: 5
            )
        ]
    }

    public static func builtInProfiles() -> [AppProfile] {
        // 1. Default macOS Profile
        let defaultPad = PadSettings(
            expressKeys: [
                .modifierHold(.shift),
                .modifierHold(.option),
                .modifierHold(.command),
                .keyCombo(keyCode: UInt16(kVK_ANSI_Z), modifiers: [.command]),
                .special(.precisionMode),
                .special(.toggleTouch)
            ],
            ringModes: defaultRingModes()
        )
        var defaultPen = PenSettings()
        defaultPen.lowerButton = .mouse(.middle)
        defaultPen.upperButton = .mouse(.right)

        let defaultProfile = AppProfile(
            nameKey: "profiles.default_name",
            bundleIdentifiers: [],
            isDefault: true,
            pen: defaultPen,
            pad: defaultPad,
            touch: TouchSettings()
        )

        // 2. 3DCoat / 3DCoatTextura Profile (tailored for sculpting & painting)
        var coatPen = PenSettings()
        coatPen.lowerButton = .mouse(.middle) // Pan / Orbit with Alt
        coatPen.upperButton = .mouse(.right)  // Brush radius/depth drag in 3DCoat
        coatPen.hoverClick = true
        coatPen.forceProportions = true

        let coatPad = PadSettings(
            expressKeys: [
                .modifierHold(.shift),                                                  // Key 1: Smooth brush
                .modifierHold(.option),                                                 // Key 2: Orbit / Camera
                .modifierHold(.control),                                                // Key 3: Invert brush / subtract
                .keyCombo(keyCode: UInt16(kVK_ANSI_Z), modifiers: [.command]),          // Key 4: Undo
                .keyCombo(keyCode: UInt16(kVK_Space), modifiers: []),                   // Key 5: Quick tool menu
                .special(.toggleTouch)                                                  // Key 6: Toggle Touch
            ],
            ringModes: [
                RingModeConfig(
                    id: 0,
                    nameKey: "ring.mode.brush_size",
                    clockwise: .keyCombo(keyCode: UInt16(kVK_ANSI_RightBracket), modifiers: []),
                    counterClockwise: .keyCombo(keyCode: UInt16(kVK_ANSI_LeftBracket), modifiers: []),
                    stepTicks: 2
                ),
                RingModeConfig(
                    id: 1,
                    nameKey: "ring.mode.zoom",
                    clockwise: .scrollZoom(.scrollUp),
                    counterClockwise: .scrollZoom(.scrollDown),
                    stepTicks: 2
                ),
                RingModeConfig(
                    id: 2,
                    nameKey: "ring.mode.depth",
                    clockwise: .keyCombo(keyCode: UInt16(kVK_ANSI_Period), modifiers: []),
                    counterClockwise: .keyCombo(keyCode: UInt16(kVK_ANSI_Comma), modifiers: []),
                    stepTicks: 3
                ),
                RingModeConfig(
                    id: 3,
                    nameKey: "ring.mode.undo_redo",
                    clockwise: .keyCombo(keyCode: UInt16(kVK_ANSI_Z), modifiers: [.command, .shift]),
                    counterClockwise: .keyCombo(keyCode: UInt16(kVK_ANSI_Z), modifiers: [.command]),
                    stepTicks: 5
                )
            ]
        )
        var coatTouch = TouchSettings()
        coatTouch.pinchZoomMode = .nativeMagnify
        coatTouch.palmRejectionCooldownMs = 350

        let coatProfile = AppProfile(
            nameKey: "profiles.3dcoat_name",
            bundleIdentifiers: ["com.Pilgway.-DCoat", "com.pilgway.3DCoat", "com.Pilgway.3DCoat"],
            isDefault: false,
            pen: coatPen,
            pad: coatPad,
            touch: coatTouch
        )

        // 3. Blender Profile
        var blenderPen = PenSettings()
        blenderPen.lowerButton = .mouse(.middle)
        blenderPen.upperButton = .mouse(.right)
        blenderPen.hoverClick = true

        let blenderPad = PadSettings(
            expressKeys: [
                .modifierHold(.shift),
                .modifierHold(.control),
                .modifierHold(.option),
                .keyCombo(keyCode: UInt16(kVK_ANSI_Z), modifiers: [.command]),
                .keyCombo(keyCode: UInt16(kVK_ANSI_F), modifiers: []),
                .special(.toggleTouch)
            ],
            ringModes: defaultRingModes()
        )
        let blenderProfile = AppProfile(
            nameKey: "profiles.blender_name",
            bundleIdentifiers: ["org.blenderfoundation.blender"],
            isDefault: false,
            pen: blenderPen,
            pad: blenderPad,
            touch: TouchSettings()
        )

        // 4. Adobe Photoshop Profile
        var psPen = PenSettings()
        psPen.lowerButton = .mouse(.right)
        psPen.upperButton = .keyCombo(keyCode: UInt16(kVK_Space), modifiers: [])
        psPen.hoverClick = true

        let psPad = PadSettings(
            expressKeys: [
                .modifierHold(.shift),
                .modifierHold(.option),
                .keyCombo(keyCode: UInt16(kVK_Space), modifiers: []),
                .keyCombo(keyCode: UInt16(kVK_ANSI_Z), modifiers: [.command]),
                .special(.precisionMode),
                .special(.toggleTouch)
            ],
            ringModes: defaultRingModes()
        )
        let psProfile = AppProfile(
            nameKey: "profiles.photoshop_name",
            bundleIdentifiers: ["com.adobe.Photoshop"],
            isDefault: false,
            pen: psPen,
            pad: psPad,
            touch: TouchSettings()
        )

        return [defaultProfile, coatProfile, blenderProfile, psProfile]
    }
}

public enum ConfigStore {
    public static var configURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("OpenNib", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("config.json")
    }

    public static func load() -> DriverConfig {
        let url = configURL
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(DriverConfig.self, from: data),
              !config.profiles.isEmpty else {
            let defaults = DriverConfig()
            save(defaults)
            return defaults
        }
        return config
    }

    public static func save(_ config: DriverConfig) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(config) {
            try? data.write(to: configURL, options: .atomic)
        }
    }

    public static func exportConfig(_ config: DriverConfig, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try data.write(to: url, options: .atomic)
    }

    public static func importConfig(from url: URL) throws -> DriverConfig {
        let data = try Data(contentsOf: url)
        let decoded = try JSONDecoder().decode(DriverConfig.self, from: data)
        guard !decoded.profiles.isEmpty else {
            throw NSError(domain: "OpenNib", code: 1)
        }
        return decoded
    }
}
