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
        let clampedP = max(0.0, min(1.0, pressure))
        let effectivePressure = styleSupportsPressure ? clampedP : 0.0
        let analogPressure = styleSupportsPressure && clampedP > 0.01 && clampedP < 0.995
        let quartzPt = CGPoint(x: cocoaLocation.x, y: primaryDisplayHeight - cocoaLocation.y)
        return SystemTabletSample(
            inProximity: inProximity,
            screenPointQuartz: quartzPt,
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
    private var observedAnalogPressure: Bool = false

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
        observedAnalogPressure = false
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

    private func processEvent(_ event: NSEvent) {
        // Ignore OpenNib's own synthetic Wacom events so there is zero feedback loop
        if let cg = event.cgEvent,
           cg.getIntegerValueField(.eventSourceUserData) == EventInjector.openNibEventSourceUserData {
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let loc = NSEvent.mouseLocation

        if event.type == .tabletProximity || event.subtype == .tabletProximity {
            currentInProximity = event.isEnteringProximity
            if currentInProximity {
                currentEraser = (event.pointingDeviceType == .eraser)
            }
            let sample = SystemTabletSample.make(
                inProximity: currentInProximity,
                cocoaLocation: loc,
                primaryDisplayHeight: primaryHeight,
                cocoaTiltX: 0,
                cocoaTiltY: 0,
                rotationDegrees: 0,
                pressure: 0,
                isTipDown: false,
                isEraser: currentEraser,
                styleSupportsPressure: styleSupportsPressure,
                timestamp: now
            )
            onSample?(sample)
            return
        }

        let isTabletPoint = (event.type == .tabletPoint || event.subtype == .tabletPoint)
        guard isTabletPoint else { return }

        currentInProximity = true
        let rawP = Double(event.pressure)
        if styleSupportsPressure && rawP > 0.01 && rawP < 0.995 {
            observedAnalogPressure = true
        }
        let isTipDown = (event.type == .leftMouseDown || event.type == .leftMouseDragged || rawP > 0.005)
        let sample = SystemTabletSample.make(
            inProximity: true,
            cocoaLocation: loc,
            primaryDisplayHeight: primaryHeight,
            cocoaTiltX: Double(event.tilt.x),
            cocoaTiltY: Double(event.tilt.y),
            rotationDegrees: Double(event.rotation),
            pressure: rawP,
            isTipDown: isTipDown,
            isEraser: currentEraser,
            styleSupportsPressure: styleSupportsPressure,
            timestamp: now
        )
        onSample?(sample)
    }
}
