// Read-only macOS tablet observer for Apple Pencil (via Sidecar) and third-party system tablets.

import Foundation
import AppKit
import CoreGraphics

/// Normalized event emitted by SystemTabletObserver from macOS Sidecar / Apple Pencil or system tablets.
public struct SystemTabletSample: Sendable, Equatable {
    public let inProximity: Bool
    public let screenPointQuartz: CGPoint
    public let hasScreenPoint: Bool
    public let tiltXDegrees: Double
    public let tiltYDegrees: Double
    public let rotationDegrees: Double
    public let pressure: Double
    public let isTipDown: Bool
    public let isEraser: Bool
    public let hoverNormalized: Double
    public let hasAnalogPressure: Bool
    public let timestamp: TimeInterval

    /// Converts AppKit NSEvent tablet fields (Cocoa bottom-left Y-up coordinates and tilt)
    /// into GhostPen's unified Quartz top-left Y-down coordinate and tilt convention.
    public static func make(
        inProximity: Bool,
        cocoaLocation: CGPoint,
        primaryDisplayHeight: CGFloat,
        cocoaTiltX: Double,
        cocoaTiltY: Double,
        rotationDegrees: Double,
        pressure: Double,
        isTipDown: Bool,
        isEraser: Bool,
        styleSupportsPressure: Bool,
        timestamp: TimeInterval
    ) -> SystemTabletSample {
        let quartzPt = CGPoint(x: cocoaLocation.x, y: primaryDisplayHeight - cocoaLocation.y)
        return makeQuartz(
            inProximity: inProximity,
            quartzLocation: quartzPt,
            cocoaTiltX: cocoaTiltX,
            cocoaTiltY: cocoaTiltY,
            rotationDegrees: rotationDegrees,
            pressure: pressure,
            isTipDown: isTipDown,
            isEraser: isEraser,
            styleSupportsPressure: styleSupportsPressure,
            timestamp: timestamp
        )
    }

    /// Creates a sample directly from Quartz top-left Y-down coordinates (as provided by CGEvent.location).
    public static func makeQuartz(
        inProximity: Bool,
        quartzLocation: CGPoint,
        cocoaTiltX: Double,
        cocoaTiltY: Double,
        rotationDegrees: Double,
        pressure: Double,
        isTipDown: Bool,
        isEraser: Bool,
        styleSupportsPressure: Bool,
        timestamp: TimeInterval
    ) -> SystemTabletSample {
        let clampedP = max(0.0, min(1.0, pressure))
        let effectivePressure = styleSupportsPressure ? clampedP : 0.0
        let analogPressure = styleSupportsPressure && clampedP > 0.01 && clampedP < 0.995
        return SystemTabletSample(
            inProximity: inProximity,
            screenPointQuartz: quartzLocation,
            hasScreenPoint: true,
            tiltXDegrees: max(-60.0, min(60.0, cocoaTiltX * 60.0)),
            tiltYDegrees: max(-60.0, min(60.0, -cocoaTiltY * 60.0)),
            rotationDegrees: rotationDegrees,
            pressure: effectivePressure,
            isTipDown: isTipDown,
            isEraser: isEraser,
            hoverNormalized: isTipDown ? 0.0 : 0.35,
            hasAnalogPressure: analogPressure,
            timestamp: timestamp
        )
    }
}

/// Passively observes macOS global and local NSEvent tablet streams (Apple Pencil via Sidecar,
/// or other macOS tablet drivers) without consuming or modifying events.
/// Carefully guards NSEvent type-specific selectors (e.g. .subtype on non-mouse events throws in AppKit)
/// and reads underlying CGEvent fields when present so Sidecar strokes are never dropped.
/// Monitors are installed ONLY while enabled; zero overhead when disabled.
@MainActor
public final class SystemTabletObserver {
    public var onSample: ((SystemTabletSample) -> Void)?

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var isRunning: Bool = false
    private var currentEraser: Bool = false
    private var currentInProximity: Bool = false
    private var styleSupportsPressure: Bool = true
    private var lastCocoaTiltX: Double = 0.0
    private var lastCocoaTiltY: Double = 0.0
    private var lastRotation: Double = 0.0
    private var lastTabletEventUptime: TimeInterval = 0.0

    public init() {}

    public func setEnabled(_ enabled: Bool, styleSupportsPressure: Bool) {
        self.styleSupportsPressure = styleSupportsPressure
        if enabled {
            startIfNeeded()
        } else {
            stop()
        }
    }

    public func stop() {
        if let g = globalMonitor {
            NSEvent.removeMonitor(g)
            globalMonitor = nil
        }
        if let l = localMonitor {
            NSEvent.removeMonitor(l)
            localMonitor = nil
        }
        isRunning = false
        currentInProximity = false
        currentEraser = false
        lastCocoaTiltX = 0.0
        lastCocoaTiltY = 0.0
        lastRotation = 0.0
        lastTabletEventUptime = 0.0
    }

    private func startIfNeeded() {
        guard !isRunning else { return }
        isRunning = true

        let mask: NSEvent.EventTypeMask = [
            .mouseMoved,
            .leftMouseDown,
            .leftMouseDragged,
            .leftMouseUp,
            .rightMouseDown,
            .rightMouseDragged,
            .rightMouseUp,
            .otherMouseDown,
            .otherMouseDragged,
            .otherMouseUp,
            .tabletPoint,
            .tabletProximity
        ]

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.processEvent(event)
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.processEvent(event)
            return event
        }
    }

    private static func isMouseEventType(_ type: NSEvent.EventType) -> Bool {
        switch type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged,
             .rightMouseDown, .rightMouseUp, .rightMouseDragged,
             .otherMouseDown, .otherMouseUp, .otherMouseDragged,
             .mouseMoved:
            return true
        default:
            return false
        }
    }

    private func processEvent(_ event: NSEvent) {
        // Ignore OpenNib's own synthetic Wacom events so there is zero feedback loop
        let cg = event.cgEvent
        if let cg, cg.getIntegerValueField(.eventSourceUserData) == EventInjector.openNibEventSourceUserData {
            return
        }

        let type = event.type
        let isMouse = Self.isMouseEventType(type)
        // CRITICAL: Never query event.subtype on non-mouse events (.tabletPoint / .tabletProximity),
        // because AppKit raises an NSInternalInconsistencyException.
        let mouseSubtype: NSEvent.EventSubtype? = isMouse ? event.subtype : nil

        let now = ProcessInfo.processInfo.systemUptime
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let quartzLoc: CGPoint = {
            if let cg {
                return cg.location
            }
            let loc = NSEvent.mouseLocation
            return CGPoint(x: loc.x, y: primaryHeight - loc.y)
        }()

        // 1. Proximity event (standalone .tabletProximity or mouse event with .tabletProximity subtype)
        if type == .tabletProximity || mouseSubtype == .tabletProximity {
            let entering = event.isEnteringProximity
            currentInProximity = entering
            if entering {
                currentEraser = (event.pointingDeviceType == .eraser)
                lastTabletEventUptime = now
            }
            let sample = SystemTabletSample.makeQuartz(
                inProximity: entering,
                quartzLocation: quartzLoc,
                cocoaTiltX: lastCocoaTiltX,
                cocoaTiltY: lastCocoaTiltY,
                rotationDegrees: lastRotation,
                pressure: 0,
                isTipDown: false,
                isEraser: currentEraser,
                styleSupportsPressure: styleSupportsPressure,
                timestamp: now
            )
            onSample?(sample)
            return
        }

        // 2. Tablet point event (standalone .tabletPoint or mouse event carrying tablet data)
        let isExplicitTabletPoint = (type == .tabletPoint || mouseSubtype == .tabletPoint)

        // Read tablet fields safely from CGEvent first (never throws), falling back to NSEvent for explicit tablet points
        var rawPressure: Double = 0.0
        var cocoaTiltX: Double = lastCocoaTiltX
        var cocoaTiltY: Double = lastCocoaTiltY
        var rotationDeg: Double = lastRotation
        var hasDirectTabletData = isExplicitTabletPoint

        if let cg {
            let cgP = max(cg.getDoubleValueField(.tabletEventPointPressure), cg.getDoubleValueField(.mouseEventPressure))
            let cgTX = cg.getDoubleValueField(.tabletEventTiltX)
            let cgTY = cg.getDoubleValueField(.tabletEventTiltY)
            let cgRot = cg.getDoubleValueField(.tabletEventRotation)
            let cgSub = cg.getIntegerValueField(.mouseEventSubtype)
            if cgSub == Int64(CGEventMouseSubtype.tabletPoint.rawValue) || abs(cgTX) > 0.0005 || abs(cgTY) > 0.0005 || (cgP > 0.001 && cgP < 0.999) {
                hasDirectTabletData = true
            }
            if hasDirectTabletData {
                rawPressure = cgP
                // Note: CGEvent tabletEventTiltY uses same sign as NSEvent.tilt.y on Sidecar (+Y up/away or -Y toward)
                if abs(cgTX) > 0.0001 || abs(cgTY) > 0.0001 || isExplicitTabletPoint {
                    cocoaTiltX = cgTX
                    cocoaTiltY = cgTY
                }
                rotationDeg = cgRot
            }
        }

        if isExplicitTabletPoint {
            let nsP = Double(event.pressure)
            if nsP > rawPressure { rawPressure = nsP }
            let nsTilt = event.tilt
            if abs(Double(nsTilt.x)) > 0.0001 || abs(Double(nsTilt.y)) > 0.0001 || (cocoaTiltX == 0 && cocoaTiltY == 0) {
                cocoaTiltX = Double(nsTilt.x)
                cocoaTiltY = Double(nsTilt.y)
            }
            let nsRot = Double(event.rotation)
            if abs(nsRot) > 0.0001 {
                rotationDeg = nsRot
            }
        }

        // On Sidecar, mouse down/drag/up events during an active pencil session can occasionally arrive
        // with subtype == .mouseEvent; keep tracking the pencil seamlessly while inProximity is true.
        let isDraggingOrClicking = (type == .leftMouseDown || type == .leftMouseDragged || type == .leftMouseUp)
        let recentlySawTablet = (now - lastTabletEventUptime) < 1.0
        guard hasDirectTabletData || (currentInProximity && (isDraggingOrClicking || recentlySawTablet)) else {
            return
        }

        if hasDirectTabletData {
            lastTabletEventUptime = now
            lastCocoaTiltX = cocoaTiltX
            lastCocoaTiltY = cocoaTiltY
            lastRotation = rotationDeg
        }

        currentInProximity = true
        let isTipDown: Bool
        switch type {
        case .leftMouseDown, .leftMouseDragged:
            isTipDown = true
        case .leftMouseUp:
            isTipDown = false
            rawPressure = 0.0
        default:
            isTipDown = rawPressure > 0.005
        }

        let sample = SystemTabletSample.makeQuartz(
            inProximity: true,
            quartzLocation: quartzLoc,
            cocoaTiltX: cocoaTiltX,
            cocoaTiltY: cocoaTiltY,
            rotationDegrees: rotationDeg,
            pressure: rawPressure,
            isTipDown: isTipDown,
            isEraser: currentEraser,
            styleSupportsPressure: styleSupportsPressure,
            timestamp: now
        )
        onSample?(sample)
    }
}
