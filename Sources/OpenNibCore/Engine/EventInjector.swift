import Foundation
import CoreGraphics
import ApplicationServices
import Carbon.HIToolbox

public enum GesturePhase: Int64, Sendable {
    case none = 0
    case began = 1
    case changed = 2
    case ended = 4
    case cancelled = 8
}

/// Low-level macOS Quartz event synthesizer for Wacom stylus (proximity, 16-bit pressure, tilt, eraser, buttons),
/// smooth pixel scrolling, native macOS Magnify/Rotate multi-touch gestures, and keyboard/modifier injection.
public final class EventInjector: @unchecked Sendable {
    // Verified on macOS 27.0 via NSEvent(cgEvent:)
    private static let kCGEventGestureType = CGEventType(rawValue: 29)!
    private static let kCGFieldGestureHIDType = CGEventField(rawValue: 110)!
    private static let kCGFieldGestureValue = CGEventField(rawValue: 116)!
    private static let kCGFieldGesturePhase = CGEventField(rawValue: 132)!
    private static let kCGFieldScrollPhase = CGEventField(rawValue: 99)!
    private static let kCGFieldScrollMomentumPhase = CGEventField(rawValue: 123)!

    private static let kHIDGestureRotate: Int64 = 5
    private static let kHIDGestureMagnify: Int64 = 8

    /// Tag stamped into CGEvent.eventSourceUserData so read-only system tablet observers
    /// (e.g. Sidecar / Apple Pencil) ignore OpenNib's own synthetic Wacom events.
    public static let openNibEventSourceUserData: Int64 = 0x4F4E4942

    private let source: CGEventSource?
    private let lock = NSLock()

    // Track held synthetic modifiers from ExpressKeys / Pen buttons so both stylus strokes
    // AND physical keyboard / mouse input honor held modifiers (e.g. Hold: Shift + typing).
    private var heldSyntheticModifiers: KeyModifierMask = []
    private var modifierTapPort: CFMachPort?
    private var modifierTapRunLoop: CFRunLoop?
    private var modifierTapThread: Thread?
    private var lastMousePosition: CGPoint = .zero
    private var hasLastMousePosition: Bool = false

    // Click count tracking (double-click / triple-click)
    private var lastLeftDownTime: TimeInterval = 0
    private var lastLeftDownPoint: CGPoint = .zero
    private var currentClickCount: Int64 = 1

    public init() {
        self.source = CGEventSource(stateID: .hidSystemState)
    }

    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    public func currentCursorLocation() -> CGPoint {
        if let e = CGEvent(source: nil) {
            return e.location
        }
        return lastMousePosition
    }

    // MARK: - Combined Modifier Flags

    private func activeFlags(extra: CGEventFlags = []) -> CGEventFlags {
        var flags = CGEventSource.flagsState(.combinedSessionState)
        lock.lock()
        let synth = heldSyntheticModifiers
        lock.unlock()
        flags.formUnion(synth.cgEventFlags)
        flags.formUnion(extra)
        return flags
    }

    public func setSyntheticModifier(_ mask: KeyModifierMask, pressed: Bool) {
        lock.lock()
        if pressed {
            heldSyntheticModifiers.formUnion(mask)
        } else {
            heldSyntheticModifiers.subtract(mask)
        }
        let combined = heldSyntheticModifiers
        lock.unlock()

        updateModifierTapActiveState(shouldBeActive: !combined.isEmpty)

        let singleMods: [KeyModifierMask] = [.shift, .option, .control, .command]
        for mod in singleMods where mask.contains(mod) {
            if let vk = KeyCodeCatalog.modifierKeyCode(for: mod),
               let ev = CGEvent(keyboardEventSource: source, virtualKey: vk, keyDown: pressed) {
                ev.type = .flagsChanged
                var flags = CGEventSource.flagsState(.combinedSessionState)
                if pressed {
                    flags.formUnion(combined.cgEventFlags)
                } else {
                    flags.subtract(mod.cgEventFlags)
                    flags.formUnion(combined.cgEventFlags)
                }
                ev.flags = flags
                ev.setIntegerValueField(.eventSourceUserData, value: Self.openNibEventSourceUserData)
                ev.post(tap: .cghidEventTap)
            }
        }
    }

    public func releaseAllSyntheticModifiers() {
        lock.lock()
        let current = heldSyntheticModifiers
        lock.unlock()
        if !current.isEmpty {
            setSyntheticModifier(current, pressed: false)
        } else {
            updateModifierTapActiveState(shouldBeActive: false)
        }
    }

    public func shutdown() {
        releaseAllSyntheticModifiers()
        lock.lock()
        let port = modifierTapPort
        let rl = modifierTapRunLoop
        modifierTapPort = nil
        modifierTapRunLoop = nil
        modifierTapThread = nil
        lock.unlock()

        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let rl {
            CFRunLoopStop(rl)
        }
    }

    /// Lazily starts a lightweight CGEventTap enabled ONLY while a synthetic modifier (Shift/Opt/Cmd/Ctrl)
    /// is actively held via ExpressKey or stylus button, merging the modifier flags into physical keyboard
    /// and mouse events so e.g. Hold Shift + physical keyboard produces uppercase letters.
    private func updateModifierTapActiveState(shouldBeActive: Bool) {
        lock.lock()
        if let port = modifierTapPort {
            lock.unlock()
            CGEvent.tapEnable(tap: port, enable: shouldBeActive)
            return
        }
        guard shouldBeActive, modifierTapThread == nil else {
            lock.unlock()
            return
        }

        let thread = Thread { [weak self] in
            self?.runModifierTapLoop()
        }
        thread.name = "com.infinition.OpenNib.ModifierTap"
        thread.qualityOfService = .userInteractive
        modifierTapThread = thread
        lock.unlock()
        thread.start()
    }

    private func runModifierTapLoop() {
        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDragged.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<EventInjector>.fromOpaque(refcon).takeUnretainedValue()
            return me.handleModifierTapEvent(type: type, event: event)
        }
        guard let port = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: userInfo
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: userInfo
        ) else {
            lock.lock()
            modifierTapThread = nil
            lock.unlock()
            return
        }

        let rl = CFRunLoopGetCurrent()
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(rl, source, .commonModes)

        lock.lock()
        modifierTapPort = port
        modifierTapRunLoop = rl
        let activeNow = !heldSyntheticModifiers.isEmpty
        lock.unlock()

        CGEvent.tapEnable(tap: port, enable: activeNow)
        CFRunLoopRun()
    }

    private func handleModifierTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let port = modifierTapPort
            let active = !heldSyntheticModifiers.isEmpty
            lock.unlock()
            if let port, active {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // Do not alter our own synthetic events (already flagged accurately)
        if event.getIntegerValueField(.eventSourceUserData) == Self.openNibEventSourceUserData {
            return Unmanaged.passUnretained(event)
        }

        lock.lock()
        let held = heldSyntheticModifiers
        lock.unlock()

        if !held.isEmpty {
            var flags = event.flags
            flags.formUnion(held.cgEventFlags)
            event.flags = flags
        }
        return Unmanaged.passUnretained(event)
    }

    // MARK: - Tablet Proximity Event

    public func postTabletProximity(
        entering: Bool,
        spec: TabletSpec,
        toolKind: StylusToolKind,
        toolID: UInt32,
        serial: UInt32,
        deviceID: Int64 = 1
    ) {
        guard let ev = CGEvent(source: source) else { return }
        ev.type = .tabletProximity
        ev.setIntegerValueField(.tabletProximityEventVendorID, value: Int64(spec.vendorID))
        ev.setIntegerValueField(.tabletProximityEventTabletID, value: Int64(spec.productID))
        ev.setIntegerValueField(.tabletProximityEventPointerID, value: 1)
        ev.setIntegerValueField(.tabletProximityEventDeviceID, value: deviceID)
        ev.setIntegerValueField(.tabletProximityEventSystemTabletID, value: 1)
        ev.setIntegerValueField(.tabletProximityEventVendorPointerType, value: Int64(toolID))
        ev.setIntegerValueField(.tabletProximityEventVendorPointerSerialNumber, value: Int64(serial))
        ev.setIntegerValueField(.tabletProximityEventVendorUniqueID, value: Int64(serial))
        // Capability mask: X, Y, Z, Pressure, TiltX, TiltY, Buttons, Rotation
        ev.setIntegerValueField(.tabletProximityEventCapabilityMask, value: 0x0FFF)
        ev.setIntegerValueField(.tabletProximityEventPointerType, value: toolKind.macOSPointerType)
        ev.setIntegerValueField(.tabletProximityEventEnterProximity, value: entering ? 1 : 0)
        ev.setIntegerValueField(.eventSourceUserData, value: Self.openNibEventSourceUserData)
        ev.post(tap: .cghidEventTap)
    }

    // MARK: - Stylus Mouse + TabletPoint Events

    public func postPenMouseEvent(
        type: CGEventType,
        button: CGMouseButton,
        at point: CGPoint,
        sample: PenSample,
        pressure: Double,
        tiltX: Double,
        tiltY: Double,
        buttonMask: Int64,
        emitStandaloneTabletPointer: Bool = false,
        deviceID: Int64 = 1
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        var clickCount: Int64 = 1

        lock.lock()
        let dx: Int64 = hasLastMousePosition ? Int64((point.x - lastMousePosition.x).rounded()) : 0
        let dy: Int64 = hasLastMousePosition ? Int64((point.y - lastMousePosition.y).rounded()) : 0
        lastMousePosition = point
        hasLastMousePosition = true

        if type == .leftMouseDown {
            let dt = now - lastLeftDownTime
            let dist = hypot(point.x - lastLeftDownPoint.x, point.y - lastLeftDownPoint.y)
            if dt < 0.42 && dist < 8.0 {
                currentClickCount = min(3, currentClickCount + 1)
            } else {
                currentClickCount = 1
            }
            lastLeftDownTime = now
            lastLeftDownPoint = point
            clickCount = currentClickCount
        } else if type == .leftMouseUp || type == .leftMouseDragged {
            clickCount = currentClickCount
        }
        lock.unlock()

        guard let ev = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
            return
        }

        ev.flags = activeFlags()
        ev.setIntegerValueField(.mouseEventSubtype, value: Int64(CGEventMouseSubtype.tabletPoint.rawValue))
        ev.setIntegerValueField(.mouseEventDeltaX, value: dx)
        ev.setIntegerValueField(.mouseEventDeltaY, value: dy)
        if type == .leftMouseDown || type == .leftMouseUp || type == .leftMouseDragged ||
           type == .rightMouseDown || type == .rightMouseUp || type == .otherMouseDown || type == .otherMouseUp {
            ev.setIntegerValueField(.mouseEventClickState, value: clickCount)
        }

        // CRITICAL: Set BOTH mouseEventPressure (for Cocoa NSEvent.pressure) AND tabletEventPointPressure (16-bit full precision)
        ev.setDoubleValueField(.mouseEventPressure, value: pressure)
        ev.setDoubleValueField(.tabletEventPointPressure, value: pressure)
        ev.setDoubleValueField(.tabletEventTiltX, value: tiltX)
        ev.setDoubleValueField(.tabletEventTiltY, value: tiltY)
        ev.setDoubleValueField(.tabletEventRotation, value: sample.rotation)
        ev.setDoubleValueField(.tabletEventTangentialPressure, value: sample.wheel)
        ev.setIntegerValueField(.tabletEventPointX, value: Int64(sample.rawX))
        ev.setIntegerValueField(.tabletEventPointY, value: Int64(sample.rawY))
        ev.setIntegerValueField(.tabletEventPointZ, value: Int64(sample.distance))
        ev.setIntegerValueField(.tabletEventPointButtons, value: buttonMask)
        ev.setIntegerValueField(.tabletEventDeviceID, value: deviceID)
        ev.setIntegerValueField(.eventSourceUserData, value: Self.openNibEventSourceUserData)

        ev.post(tap: .cghidEventTap)

        if emitStandaloneTabletPointer && (type == .leftMouseDragged || type == .leftMouseDown) {
            if let tp = CGEvent(source: source) {
                tp.type = .tabletPointer
                tp.location = point
                tp.flags = ev.flags
                tp.setDoubleValueField(.tabletEventPointPressure, value: pressure)
                tp.setDoubleValueField(.tabletEventTiltX, value: tiltX)
                tp.setDoubleValueField(.tabletEventTiltY, value: tiltY)
                tp.setDoubleValueField(.tabletEventRotation, value: sample.rotation)
                tp.setDoubleValueField(.tabletEventTangentialPressure, value: sample.wheel)
                tp.setIntegerValueField(.tabletEventPointX, value: Int64(sample.rawX))
                tp.setIntegerValueField(.tabletEventPointY, value: Int64(sample.rawY))
                tp.setIntegerValueField(.tabletEventPointZ, value: Int64(sample.distance))
                tp.setIntegerValueField(.tabletEventPointButtons, value: buttonMask)
                tp.setIntegerValueField(.tabletEventDeviceID, value: deviceID)
                tp.setIntegerValueField(.eventSourceUserData, value: Self.openNibEventSourceUserData)
                tp.post(tap: .cghidEventTap)
            }
        }
    }

    // MARK: - Relative Mouse / Trackpad Events

    public func postRelativeMouseMove(dx: Double, dy: Double, draggingLeft: Bool = false) {
        let current = currentCursorLocation()
        let allBounds = CoordinateMapper.targetBounds(for: .all)
        let newX = max(Double(allBounds.minX), min(Double(allBounds.maxX - 1), Double(current.x) + dx))
        let newY = max(Double(allBounds.minY), min(Double(allBounds.maxY - 1), Double(current.y) + dy))
        let target = CGPoint(x: newX, y: newY)

        lock.lock()
        lastMousePosition = target
        hasLastMousePosition = true
        lock.unlock()

        let type: CGEventType = draggingLeft ? .leftMouseDragged : .mouseMoved
        guard let ev = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: target, mouseButton: .left) else {
            return
        }
        ev.flags = activeFlags()
        ev.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded()))
        ev.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded()))
        ev.setIntegerValueField(.eventSourceUserData, value: Self.openNibEventSourceUserData)
        ev.post(tap: .cghidEventTap)
    }

    public func postMouseButton(_ button: MouseButtonAction, pressed: Bool, at customPoint: CGPoint? = nil) {
        let pt = customPoint ?? currentCursorLocation()
        switch button {
        case .left:
            let type: CGEventType = pressed ? .leftMouseDown : .leftMouseUp
            postSimpleMouse(type: type, button: .left, at: pt, clickCount: 1)
        case .right:
            let type: CGEventType = pressed ? .rightMouseDown : .rightMouseUp
            postSimpleMouse(type: type, button: .right, at: pt, clickCount: 1)
        case .middle:
            let type: CGEventType = pressed ? .otherMouseDown : .otherMouseUp
            postSimpleMouse(type: type, button: .center, at: pt, clickCount: 1)
        case .doubleLeft:
            guard pressed else { return }
            postSimpleMouse(type: .leftMouseDown, button: .left, at: pt, clickCount: 1)
            postSimpleMouse(type: .leftMouseUp, button: .left, at: pt, clickCount: 1)
            postSimpleMouse(type: .leftMouseDown, button: .left, at: pt, clickCount: 2)
            postSimpleMouse(type: .leftMouseUp, button: .left, at: pt, clickCount: 2)
        }
    }

    public func postSimpleClick(_ button: MouseButtonAction, clickCount: Int64 = 1) {
        let pt = currentCursorLocation()
        switch button {
        case .left:
            postSimpleMouse(type: .leftMouseDown, button: .left, at: pt, clickCount: clickCount)
            postSimpleMouse(type: .leftMouseUp, button: .left, at: pt, clickCount: clickCount)
        case .right:
            postSimpleMouse(type: .rightMouseDown, button: .right, at: pt, clickCount: 1)
            postSimpleMouse(type: .rightMouseUp, button: .right, at: pt, clickCount: 1)
        case .middle:
            postSimpleMouse(type: .otherMouseDown, button: .center, at: pt, clickCount: 1)
            postSimpleMouse(type: .otherMouseUp, button: .center, at: pt, clickCount: 1)
        case .doubleLeft:
            postMouseButton(.doubleLeft, pressed: true, at: pt)
        }
    }

    private func postSimpleMouse(type: CGEventType, button: CGMouseButton, at pt: CGPoint, clickCount: Int64) {
        guard let ev = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: pt, mouseButton: button) else {
            return
        }
        ev.flags = activeFlags()
        ev.setIntegerValueField(.mouseEventClickState, value: clickCount)
        ev.setIntegerValueField(.eventSourceUserData, value: Self.openNibEventSourceUserData)
        ev.post(tap: .cghidEventTap)
    }

    // MARK: - Continuous Pixel Scroll & Line Scroll

    public func postSmoothScroll(
        dx: Double,
        dy: Double,
        phase: GesturePhase = .changed,
        momentumPhase: GesturePhase = .none,
        extraModifiers: CGEventFlags = []
    ) {
        let wy = Int32(dy.rounded())
        let wx = Int32(dx.rounded())
        guard let ev = CGEvent(
            scrollWheelEvent2Source: source,
            units: .pixel,
            wheelCount: 2,
            wheel1: wy,
            wheel2: wx,
            wheel3: 0
        ) else { return }

        ev.flags = activeFlags(extra: extraModifiers)
        ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        ev.setIntegerValueField(Self.kCGFieldScrollPhase, value: phase.rawValue)
        ev.setIntegerValueField(Self.kCGFieldScrollMomentumPhase, value: momentumPhase.rawValue)
        ev.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: dy)
        ev.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: dx)
        ev.post(tap: .cghidEventTap)
    }

    public func postLineScroll(linesY: Int32, extraModifiers: CGEventFlags = []) {
        guard let ev = CGEvent(
            scrollWheelEvent2Source: source,
            units: .line,
            wheelCount: 1,
            wheel1: linesY,
            wheel2: 0,
            wheel3: 0
        ) else { return }
        ev.flags = activeFlags(extra: extraModifiers)
        ev.post(tap: .cghidEventTap)
    }

    // MARK: - Native macOS Multi-Touch Gestures (Magnify & Rotate)

    public func postMagnifyGesture(delta: Double, phase: GesturePhase) {
        guard let ev = CGEvent(source: source) else { return }
        ev.type = Self.kCGEventGestureType
        ev.location = currentCursorLocation()
        ev.setIntegerValueField(Self.kCGFieldGestureHIDType, value: Self.kHIDGestureMagnify)
        ev.setIntegerValueField(Self.kCGFieldGesturePhase, value: phase.rawValue)
        ev.setDoubleValueField(Self.kCGFieldGestureValue, value: delta)
        ev.post(tap: .cghidEventTap)
    }

    public func postRotateGesture(degreesDelta: Double, phase: GesturePhase) {
        guard let ev = CGEvent(source: source) else { return }
        ev.type = Self.kCGEventGestureType
        ev.location = currentCursorLocation()
        ev.setIntegerValueField(Self.kCGFieldGestureHIDType, value: Self.kHIDGestureRotate)
        ev.setIntegerValueField(Self.kCGFieldGesturePhase, value: phase.rawValue)
        ev.setDoubleValueField(Self.kCGFieldGestureValue, value: degreesDelta)
        ev.post(tap: .cghidEventTap)
    }

    // MARK: - Keyboard Shortcuts

    public func postKeyCombo(keyCode: UInt16, modifiers: KeyModifierMask, keyDown: Bool) {
        guard let ev = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: keyDown) else { return }
        ev.flags = modifiers.cgEventFlags
        ev.setIntegerValueField(.eventSourceUserData, value: Self.openNibEventSourceUserData)
        ev.post(tap: .cghidEventTap)
    }

    public func tapKeyCombo(keyCode: UInt16, modifiers: KeyModifierMask) {
        postKeyCombo(keyCode: keyCode, modifiers: modifiers, keyDown: true)
        postKeyCombo(keyCode: keyCode, modifiers: modifiers, keyDown: false)
    }

    public func triggerSystemGestureAction(_ action: DriverSpecialAction) {
        switch action {
        case .missionControl:
            tapKeyCombo(keyCode: UInt16(kVK_UpArrow), modifiers: [.control])
        case .appExpose:
            tapKeyCombo(keyCode: UInt16(kVK_DownArrow), modifiers: [.control])
        case .spaceLeft:
            tapKeyCombo(keyCode: UInt16(kVK_LeftArrow), modifiers: [.control])
        case .spaceRight:
            tapKeyCombo(keyCode: UInt16(kVK_RightArrow), modifiers: [.control])
        default:
            break
        }
    }
}
