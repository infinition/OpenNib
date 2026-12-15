import XCTest
import CoreGraphics
@testable import OpenNibCore

final class MockGestureSink: GestureActionSink, @unchecked Sendable {
    var cursorMoves: [(Double, Double, Bool)] = []
    var clicks: [(MouseButtonAction, Int64)] = []
    var buttonChanges: [(MouseButtonAction, Bool)] = []
    var scrolls: [(Double, Double, GesturePhase, GesturePhase)] = []
    var magnifies: [(Double, GesturePhase, PinchZoomMode)] = []
    var rotates: [(Double, GesturePhase)] = []
    var triggeredActions: [DriverAction] = []

    func gestureMoveCursor(dx: Double, dy: Double, draggingLeft: Bool) {
        cursorMoves.append((dx, dy, draggingLeft))
    }
    func gestureMouseButton(_ button: MouseButtonAction, pressed: Bool) {
        buttonChanges.append((button, pressed))
    }
    func gestureClick(_ button: MouseButtonAction, clickCount: Int64) {
        clicks.append((button, clickCount))
    }
    func gestureScroll(dx: Double, dy: Double, phase: GesturePhase, momentumPhase: GesturePhase) {
        scrolls.append((dx, dy, phase, momentumPhase))
    }
    func gestureMagnify(delta: Double, phase: GesturePhase, mode: PinchZoomMode) {
        magnifies.append((delta, phase, mode))
    }
    func gestureRotate(degreesDelta: Double, phase: GesturePhase) {
        rotates.append((degreesDelta, phase))
    }
    func gestureTriggerAction(_ action: DriverAction) {
        triggeredActions.append(action)
    }
}

final class ProtocolParserTests: XCTestCase {

    // MARK: - PenParser Tests

    func testPenProximityEnterPenAndEraser() {
        let parser = PenParser()

        // Tool ID 0x0823 (Intuos Grip Pen): data[2] = 0x82, data[3] high nibble = 0x3
        let penEnter: [UInt8] = [0x02, 0xC2, 0x82, 0x30, 0x12, 0x34, 0x56, 0x70, 0x00, 0x00]
        let ev1 = penEnter.withUnsafeBufferPointer { parser.parse($0) }
        guard case .proximityEnter(let toolID, _, let kind) = ev1 else {
            return XCTFail("Expected proximityEnter")
        }
        XCTAssertEqual(toolID & 0x0FFF, 0x0823)
        XCTAssertEqual(kind, .pen)

        // Tool ID 0x082A (Intuos Grip Pen Eraser)
        let eraserEnter: [UInt8] = [0x02, 0xC2, 0x82, 0xA0, 0x12, 0x34, 0x56, 0x70, 0x00, 0x00]
        let ev2 = eraserEnter.withUnsafeBufferPointer { parser.parse($0) }
        guard case .proximityEnter(let eraserID, _, let eraserKind) = ev2 else {
            return XCTFail("Expected eraser proximityEnter")
        }
        XCTAssertEqual(eraserID & 0x0FFF, 0x082A)
        XCTAssertEqual(eraserKind, .eraser)

        // Leave proximity
        let leave: [UInt8] = [0x02, 0x80, 0, 0, 0, 0, 0, 0, 0, 0]
        let ev3 = leave.withUnsafeBufferPointer { parser.parse($0) }
        guard case .proximityLeave = ev3 else {
            return XCTFail("Expected proximityLeave")
        }
        XCTAssertFalse(parser.inProximity)
    }

    func testPenCoordinatesPressureTiltButtons() {
        let parser = PenParser()

        // Encode X = 15748 (0x3D84), Y = 9842 (0x2672), Pressure = 1025 (0b10000000001 -> high10=512, lsb=1)
        // TiltX = +32 (raw 96 = 0b1100000), TiltY = -32 (raw 32 = 0b0100000)
        // Distance = 12 (0b001100), Lower button ON (bit 1), Upper button OFF
        let x = 15749 // odd -> bit 0 goes to data[9] bit 1
        let y = 9843  // odd -> bit 0 goes to data[9] bit 0
        let pressure = 1025 // lsb = 1 -> data[1] bit 0
        let pHigh10 = pressure >> 1 // 512 = 0b1000000000
        let tiltXRaw = 64 + 32 // 96 = 0b1100000
        let tiltYRaw = 64 - 32 // 32 = 0b0100000
        let distance = 12

        let b1: UInt8 = 0xA0 | 0x02 | UInt8(pressure & 1) // standard pen + lower button + pressure LSB
        let b2: UInt8 = UInt8((x >> 9) & 0xFF)
        let b3: UInt8 = UInt8((x >> 1) & 0xFF)
        let b4: UInt8 = UInt8((y >> 9) & 0xFF)
        let b5: UInt8 = UInt8((y >> 1) & 0xFF)
        let b6: UInt8 = UInt8((pHigh10 >> 2) & 0xFF)
        let b7: UInt8 = UInt8(((pHigh10 & 0x03) << 6) | ((tiltXRaw >> 1) & 0x3F))
        let b8: UInt8 = UInt8(((tiltXRaw & 0x01) << 7) | (tiltYRaw & 0x7F))
        let b9: UInt8 = UInt8((distance << 2) | ((x & 1) << 1) | (y & 1))

        let pkt: [UInt8] = [0x02, b1, b2, b3, b4, b5, b6, b7, b8, b9]
        let ev = pkt.withUnsafeBufferPointer { parser.parse($0, pressureMax: 2047) }
        guard case .sample(let s) = ev else {
            return XCTFail("Expected pen sample")
        }
        XCTAssertEqual(s.rawX, x)
        XCTAssertEqual(s.rawY, y)
        XCTAssertEqual(s.pressure, pressure)
        XCTAssertEqual(s.tiltX, 0.5, accuracy: 0.01)
        XCTAssertEqual(s.tiltY, -0.5, accuracy: 0.01)
        XCTAssertEqual(s.distance, distance)
        XCTAssertTrue(s.lowerButton)
        XCTAssertFalse(s.upperButton)
    }

    // MARK: - PadParser Tests

    func testPadExpressKeysAndRingWrapAround() {
        let parser = PadParser()

        // Press ExpressKey 1 (bit 0) and capacitive hover on Key 2 (bit 1), ring touch at pos 70
        let p1: [UInt8] = [0x03, 0x00, 0x80 | 70, 0x00, 0x01, 0x02, 0, 0, 0, 0]
        let ev1 = p1.withUnsafeBufferPointer { parser.parse($0, expressKeyCount: 6, stepTicks: 2) }
        XCTAssertTrue(ev1.contains(.expressKeyChanged(index: 0, pressed: true)))
        XCTAssertTrue(ev1.contains(.capacitiveHoverChanged(mask: 0x02)))

        // Spin clockwise across wrap-around: 70 -> 1 (delta = +3, stepTicks = 2 -> 1 CW step)
        let p2: [UInt8] = [0x03, 0x00, 0x80 | 1, 0x00, 0x01, 0x02, 0, 0, 0, 0]
        let ev2 = p2.withUnsafeBufferPointer { parser.parse($0, expressKeyCount: 6, stepTicks: 2) }
        XCTAssertTrue(ev2.contains(.ringStep(clockwise: true, steps: 1)))

        // Spin counter-clockwise across wrap-around: 1 -> 69 (delta = -4, accumulator +1-4=-3 -> 1 CCW step)
        let p3: [UInt8] = [0x03, 0x00, 0x80 | 69, 0x01, 0x00, 0x00, 0, 0, 0, 0]
        let ev3 = p3.withUnsafeBufferPointer { parser.parse($0, expressKeyCount: 6, stepTicks: 2) }
        XCTAssertTrue(ev3.contains(.ringStep(clockwise: false, steps: 1)))
        XCTAssertTrue(ev3.contains(.ringButtonChanged(pressed: true)))
        XCTAssertTrue(ev3.contains(.expressKeyChanged(index: 0, pressed: false)))
    }

    // MARK: - TouchParser Tests

    func testTouchParserMultiFinger() {
        let parser = TouchParser()

        // Build 64-byte wacom_bpt3_touch packet with 2 active fingers (IDs 2 and 3)
        var pkt = [UInt8](repeating: 0, count: 64)
        pkt[0] = 0x02
        pkt[1] = 2 // 2 sub-messages

        // Finger 1: id=2, active, x=2048 (0x800), y=1024 (0x400)
        pkt[2] = 2
        pkt[3] = 0x80
        pkt[4] = 0x80 // high 8 bits of 0x800
        pkt[5] = 0x40 // high 8 bits of 0x400
        pkt[6] = 0x00 // low nibbles 0, 0
        pkt[7] = 10
        pkt[8] = 12

        // Finger 2: id=3, active, x=3075 (0xC03), y=2053 (0x805)
        pkt[10] = 3
        pkt[11] = 0x80
        pkt[12] = 0xC0
        pkt[13] = 0x80
        pkt[14] = 0x35 // low nibble X=3, low nibble Y=5
        pkt[15] = 8
        pkt[16] = 9

        let frame = pkt.withUnsafeBufferPointer { parser.parse($0, xMax: 4096, yMax: 4096, timestamp: 100.0) }
        XCTAssertEqual(frame?.contacts.count, 2)
        XCTAssertEqual(frame?.contacts[0].id, 2)
        XCTAssertEqual(frame?.contacts[0].rawX, 2048)
        XCTAssertEqual(frame?.contacts[0].rawY, 1024)
        XCTAssertEqual(frame?.contacts[1].id, 3)
        XCTAssertEqual(frame?.contacts[1].rawX, 3075)
        XCTAssertEqual(frame?.contacts[1].rawY, 2053)
    }

    // MARK: - PressureCurve & CoordinateMapper Tests

    func testPressureCurveSoftNormalFirm() {
        var soft = PressureSettings()
        soft.applyPreset(.soft)
        var normal = PressureSettings()
        normal.applyPreset(.normal)
        var firm = PressureSettings()
        firm.applyPreset(.firm)

        let pSoft = PressureCurve.evaluate(raw: 1024, maxRaw: 2047, settings: soft)
        let pNorm = PressureCurve.evaluate(raw: 1024, maxRaw: 2047, settings: normal)
        let pFirm = PressureCurve.evaluate(raw: 1024, maxRaw: 2047, settings: firm)

        XCTAssertGreaterThan(pSoft, pNorm)
        XCTAssertGreaterThan(pNorm, pFirm)
        XCTAssertEqual(PressureCurve.evaluate(raw: 0, maxRaw: 2047, settings: normal), 0.0)
        XCTAssertEqual(PressureCurve.evaluate(raw: 2047, maxRaw: 2047, settings: normal), 1.0)
    }

    func testCoordinateMapperLeftHandedAndProportions() {
        let mapper = CoordinateMapper()
        var settings = PenSettings()
        settings.smoothing = 0
        settings.forceProportions = true
        settings.leftHanded = false

        let bounds = CGRect(x: 0, y: 0, width: 1600, height: 1000) // exact 1.6 aspect matching PTH-451
        let center = mapper.mapToScreen(
            rawX: TabletSpec.intuosProSmall.xMax / 2,
            rawY: TabletSpec.intuosProSmall.yMax / 2,
            spec: .intuosProSmall,
            settings: settings,
            precisionMode: false,
            overrideScreenBounds: bounds
        )
        XCTAssertEqual(center.screenPoint.x, 800, accuracy: 2.0)
        XCTAssertEqual(center.screenPoint.y, 500, accuracy: 2.0)

        // Left-handed top-left maps to bottom-right
        settings.leftHanded = true
        let corner = mapper.mapToScreen(
            rawX: 0,
            rawY: 0,
            spec: .intuosProSmall,
            settings: settings,
            precisionMode: false,
            overrideScreenBounds: bounds
        )
        XCTAssertEqual(corner.screenPoint.x, 1599, accuracy: 2.0)
        XCTAssertEqual(corner.screenPoint.y, 999, accuracy: 2.0)
    }

    // MARK: - GestureEngine Tests

    func testGestureEnginePalmRejectionAndTwoFingerTapAndPinch() {
        let engine = GestureEngine()
        let sink = MockGestureSink()
        engine.sink = sink
        let settings = TouchSettings()

        // 1. Palm rejection during pen proximity
        engine.notifyPenProximity(inProximity: true, now: 10.0)
        let f1 = TouchFrame(contacts: [
            TouchContact(id: 2, rawX: 2000, rawY: 2000, xMax: 4096, yMax: 4096, width: 8, height: 8, timestamp: 10.05)
        ], timestamp: 10.05)
        engine.processFrame(f1, settings: settings)
        engine.processFrame(TouchFrame(contacts: [], timestamp: 10.10), settings: settings)
        XCTAssertTrue(sink.clicks.isEmpty)

        // Leave pen proximity and wait past cooldown (300ms)
        engine.notifyPenProximity(inProximity: false, now: 10.15)

        // 2. Two-finger tap -> Right Click
        let t0 = 11.0
        let twoDown = TouchFrame(contacts: [
            TouchContact(id: 2, rawX: 1800, rawY: 2000, xMax: 4096, yMax: 4096, width: 8, height: 8, timestamp: t0),
            TouchContact(id: 3, rawX: 2200, rawY: 2000, xMax: 4096, yMax: 4096, width: 8, height: 8, timestamp: t0)
        ], timestamp: t0)
        engine.processFrame(twoDown, settings: settings)
        engine.processFrame(TouchFrame(contacts: [], timestamp: t0 + 0.08), settings: settings)
        XCTAssertEqual(sink.clicks.count, 1)
        XCTAssertEqual(sink.clicks[0].0, .right)

        // 3. Two-finger pinch -> Native Magnify
        let p0 = 12.0
        engine.processFrame(TouchFrame(contacts: [
            TouchContact(id: 2, rawX: 1900, rawY: 2000, xMax: 4096, yMax: 4096, width: 8, height: 8, timestamp: p0),
            TouchContact(id: 3, rawX: 2100, rawY: 2000, xMax: 4096, yMax: 4096, width: 8, height: 8, timestamp: p0)
        ], timestamp: p0), settings: settings)
        engine.processFrame(TouchFrame(contacts: [
            TouchContact(id: 2, rawX: 1600, rawY: 2000, xMax: 4096, yMax: 4096, width: 8, height: 8, timestamp: p0 + 0.05),
            TouchContact(id: 3, rawX: 2400, rawY: 2000, xMax: 4096, yMax: 4096, width: 8, height: 8, timestamp: p0 + 0.05)
        ], timestamp: p0 + 0.05), settings: settings)
        engine.processFrame(TouchFrame(contacts: [
            TouchContact(id: 2, rawX: 1400, rawY: 2000, xMax: 4096, yMax: 4096, width: 8, height: 8, timestamp: p0 + 0.10),
            TouchContact(id: 3, rawX: 2600, rawY: 2000, xMax: 4096, yMax: 4096, width: 8, height: 8, timestamp: p0 + 0.10)
        ], timestamp: p0 + 0.10), settings: settings)
        engine.processFrame(TouchFrame(contacts: [], timestamp: p0 + 0.15), settings: settings)

        XCTAssertTrue(sink.magnifies.contains(where: { $0.1 == .began }))
        XCTAssertTrue(sink.magnifies.contains(where: { $0.1 == .changed && $0.0 > 0 }))
        XCTAssertTrue(sink.magnifies.contains(where: { $0.1 == .ended }))
    }

    // MARK: - L10n Tests

    @MainActor
    func testLocalizationFRAndENAndPluralization() {
        let l10n = L10n()
        l10n.setLanguage(.fr)
        XCTAssertEqual(l10n.t("tab.pen"), "Stylet")
        XCTAssertEqual(l10n.plural("overview.fingers", count: 0), "Aucun doigt")
        XCTAssertEqual(l10n.plural("overview.fingers", count: 1), "1 doigt")
        XCTAssertEqual(l10n.plural("overview.fingers", count: 3), "3 doigts")

        l10n.setLanguage(.en)
        XCTAssertEqual(l10n.t("tab.pen"), "Stylus")
        XCTAssertEqual(l10n.plural("overview.fingers", count: 0), "No fingers")
        XCTAssertEqual(l10n.plural("overview.fingers", count: 1), "1 finger")
        XCTAssertEqual(l10n.plural("overview.fingers", count: 4), "4 fingers")
    }

    @MainActor
    func testDriverControllerConfigMutationsDoNotDeadlock() {
        let controller = DriverController()
        let beforeTouch = controller.currentProfile().touch.enabled
        controller.toggleTouchEnabled()
        XCTAssertEqual(controller.currentProfile().touch.enabled, !beforeTouch)
        controller.toggleTouchEnabled()
        XCTAssertEqual(controller.currentProfile().touch.enabled, beforeTouch)

        let beforeRing = controller.currentProfile().pad.activeRingModeIndex
        controller.cycleRingMode()
        XCTAssertEqual(controller.currentProfile().pad.activeRingModeIndex, (beforeRing + 1) % 4)
        controller.setRingMode(beforeRing)
        XCTAssertEqual(controller.currentProfile().pad.activeRingModeIndex, beforeRing)

        let origDisplay = controller.currentProfile().pen.displayTarget
        controller.cycleDisplayTarget()
        let activeID = controller.currentProfile().id
        controller.updateConfig { cfg in
            if let idx = cfg.profiles.firstIndex(where: { $0.id == activeID }) {
                cfg.profiles[idx].pen.displayTarget = origDisplay
            }
        }
    }

    func testWirelessStatusPacketParsing() {
        // Real captured 32-byte Report ID 0x80 packet from Wacom Wireless Receiver (056a:0084) paired with PTH-451 (0x0314)
        let raw: [UInt8] = [
            0x80, 0x01, 0x34, 0x98, 0xEA, 0x0E, 0x03, 0x14,
            0x01, 0x00, 0xD1, 0x00, 0x01, 0x10, 0xCF, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x64
        ]
        let status = raw.withUnsafeBufferPointer { WirelessStatus.parse($0) }
        XCTAssertNotNil(status)
        XCTAssertEqual(status?.isConnected, true)
        XCTAssertEqual(status?.pairedPID, 0x0314)
        XCTAssertEqual(status?.batteryPercent, 45)
        XCTAssertEqual(status?.isCharging, false)

        // Disconnected packet
        var offline = raw
        offline[1] = 0x00
        let offStatus = offline.withUnsafeBufferPointer { WirelessStatus.parse($0) }
        XCTAssertEqual(offStatus?.isConnected, false)
    }

    func testLEDBitEncodingAndLowBatteryHysteresis() {
        // crop = medium (1 << 4 = 0x10), ring = high (2 << 2 = 0x08), mode = 3 -> 0x1B
        let byte = WacomHIDManager.encodeLEDByte(modeIndex: 3, ringBrightness: .high, cropBrightness: .medium)
        XCTAssertEqual(byte, 0x1B)

        // crop = off (3 << 4 = 0x30), ring = off (3 << 2 = 0x0C), mode = 0 -> 0x3C
        let offByte = WacomHIDManager.encodeLEDByte(modeIndex: 0, ringBrightness: .off, cropBrightness: .off)
        XCTAssertEqual(offByte, 0x3C)

        // Low battery hysteresis: alerts once at <= 15%, stays quiet at 14%, resets once > 20% or charging
        var alerted = false
        XCTAssertFalse(DriverController.shouldTriggerLowBatteryAlert(percent: 45, charging: false, enabled: true, threshold: 15, alreadyAlerted: &alerted))
        XCTAssertTrue(DriverController.shouldTriggerLowBatteryAlert(percent: 15, charging: false, enabled: true, threshold: 15, alreadyAlerted: &alerted))
        XCTAssertFalse(DriverController.shouldTriggerLowBatteryAlert(percent: 14, charging: false, enabled: true, threshold: 15, alreadyAlerted: &alerted))
        XCTAssertFalse(DriverController.shouldTriggerLowBatteryAlert(percent: 18, charging: false, enabled: true, threshold: 15, alreadyAlerted: &alerted))
        XCTAssertFalse(DriverController.shouldTriggerLowBatteryAlert(percent: 22, charging: false, enabled: true, threshold: 15, alreadyAlerted: &alerted))
        XCTAssertFalse(alerted)
        XCTAssertTrue(DriverController.shouldTriggerLowBatteryAlert(percent: 12, charging: false, enabled: true, threshold: 15, alreadyAlerted: &alerted))
        XCTAssertFalse(DriverController.shouldTriggerLowBatteryAlert(percent: 12, charging: true, enabled: true, threshold: 15, alreadyAlerted: &alerted))
        XCTAssertFalse(alerted)
    }

    func testEightExpressKeysMediumLargeAndConfigBackwardCompatibility() throws {
        let parser = PadParser()
        // 8th ExpressKey (bit 7 = 0x80) on Intuos Pro M / L
        let p: [UInt8] = [0x03, 0x00, 0x00, 0x00, 0x81, 0x00, 0, 0, 0, 0]
        let evs = p.withUnsafeBufferPointer { parser.parse($0, expressKeyCount: 8, stepTicks: 3) }
        XCTAssertTrue(evs.contains(.expressKeyChanged(index: 0, pressed: true)))
        XCTAssertTrue(evs.contains(.expressKeyChanged(index: 7, pressed: true)))

        // Decode minimal legacy JSON without newer fields (trackingMode, cropLedBrightness, radialMenu, lowBatteryAlertEnabled)
        let legacyJSON = """
        {
          "language": "fr",
          "autoSwitchProfiles": true,
          "launchAtLogin": false,
          "profiles": [{
            "id": "9587E82A-30F9-47B7-98EC-0D7480CBA821",
            "bundleIdentifiers": [],
            "isDefault": true,
            "pen": {},
            "pad": {
              "expressKeys": [{"none": {}}]
            },
            "touch": {
              "enabled": true,
              "palmRejectionCooldownMs": 300,
              "pointerSpeed": 1.15,
              "naturalScrolling": true,
              "scrollSpeed": 1.0,
              "scrollMomentum": true,
              "tapToClick": true,
              "doubleTapDrag": true,
              "twoFingerTapRightClick": true,
              "pinchZoomMode": "nativeMagnify",
              "pinchSensitivity": 1.0,
              "rotateEnabled": true,
              "rotateSensitivity": 1.0,
              "threeFingerDrag": false,
              "threeFingerTap": {"none": {}},
              "threeFingerSwipeUp": {"none": {}},
              "threeFingerSwipeDown": {"none": {}},
              "threeFingerSwipeLeft": {"none": {}},
              "threeFingerSwipeRight": {"none": {}},
              "fourFingerTap": {"none": {}}
            }
          }]
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(DriverConfig.self, from: legacyJSON)
        XCTAssertEqual(decoded.lowBatteryAlertEnabled, true)
        XCTAssertEqual(decoded.lowBatteryThresholdPercent, 15)
        XCTAssertEqual(decoded.profiles[0].pen.trackingMode, .absolute)
        XCTAssertEqual(decoded.profiles[0].pad.cropLedBrightness, .low)
        XCTAssertEqual(decoded.profiles[0].pad.radialMenu.count, 8)
        XCTAssertEqual(decoded.ghostPen.enabled, false)
        XCTAssertEqual(decoded.ghostPen.autoFallbackWithoutTilt, true)
    }

    // MARK: - Ghost Pen Tests

    func testGhostPenCapabilityTrackerFallbackForNonTiltTabletsAndStyli() {
        var tracker = GhostPenCapabilityTracker()
        var cfg = GhostPenSettings()
        cfg.enabled = true
        cfg.autoFallbackWithoutTilt = true

        // 1. Standard Intuos Pro tablet + Grip Pen (0x0823): starts waiting, becomes active on first tilt sample
        tracker.configureHardware(spec: .intuosProSmall)
        tracker.observeProximityEnter(toolID: 0x0823, spec: .intuosProSmall)
        XCTAssertEqual(tracker.tiltStatus(settings: cfg), .waiting)
        XCTAssertFalse(tracker.shouldUseFixedAngle(settings: cfg))

        tracker.observeSample(rawX: 1000, rawY: 1000, tiltXNormalized: 0.25, tiltYNormalized: -0.15, distance: 10, isTipDown: false, toolID: 0x0823, spec: .intuosProSmall)
        XCTAssertEqual(tracker.tiltStatus(settings: cfg), .active)
        XCTAssertFalse(tracker.shouldUseFixedAngle(settings: cfg))

        // 2. Manual tilt overrides live tilt
        cfg.manualTilt = true
        XCTAssertEqual(tracker.tiltStatus(settings: cfg), .manualOverride)
        XCTAssertTrue(tracker.shouldUseFixedAngle(settings: cfg))
        cfg.manualTilt = false

        // 3. Non-tilt Wacom tool (2D Mouse / Lens Cursor 0x0806) immediately falls back to fixed angle
        tracker.observeProximityEnter(toolID: 0x0806, spec: .intuosProSmall)
        XCTAssertEqual(tracker.tiltStatus(settings: cfg), .unavailableHardware)
        XCTAssertTrue(tracker.shouldUseFixedAngle(settings: cfg))

        // 4. Non-tilt tablet hardware (e.g. entry-level tablet without tilt sensor)
        let nonTiltSpec = TabletSpec(
            vendorID: 0x056a,
            productID: 0x0374,
            modelName: "Basic Non-Tilt Tablet",
            xMax: 15200,
            yMax: 9500,
            pressureMax: 4095,
            touchXMax: 0,
            touchYMax: 0,
            touchMaxContacts: 0,
            expressKeyCount: 4,
            hasTouchRing: false,
            hasTouch: false,
            supportsTilt: false,
            supportsHoverDistance: false,
            maxHoverDistance: 0,
            tiltMaxDegrees: 0
        )
        tracker.configureHardware(spec: nonTiltSpec)
        tracker.observeProximityEnter(toolID: 0x0823, spec: nonTiltSpec)
        XCTAssertEqual(tracker.tiltStatus(settings: cfg), .unavailableHardware)
        XCTAssertTrue(tracker.shouldUseFixedAngle(settings: cfg))
        cfg.autoFallbackWithoutTilt = false
        XCTAssertFalse(tracker.shouldUseFixedAngle(settings: cfg))
        cfg.autoFallbackWithoutTilt = true

        // 5. Hovering upright with zero tilt must NOT falsely trigger fixed-angle fallback
        tracker.configureHardware(spec: .intuosProSmall)
        tracker.observeProximityEnter(toolID: 0x0842, spec: .intuosProSmall)
        for i in 0..<(GhostPenCapabilityTracker.noTiltDetectionThreshold + 10) {
            tracker.observeSample(rawX: 1000 + i * 20, rawY: 2000 + i * 10, tiltXNormalized: 0.0, tiltYNormalized: 0.0, distance: 45, isTipDown: false, toolID: 0x0842, spec: .intuosProSmall)
        }
        XCTAssertEqual(tracker.tiltStatus(settings: cfg), .waiting)
        XCTAssertFalse(tracker.shouldUseFixedAngle(settings: cfg))

        // 6. Unknown stylus reporting constant (0, 0) tilt across contact strokes falls back, then recovers if tilt appears
        for i in 0..<(GhostPenCapabilityTracker.noTiltDetectionThreshold + 5) {
            tracker.observeSample(rawX: 1000 + i * 20, rawY: 2000 + i * 10, tiltXNormalized: 0.0, tiltYNormalized: 0.0, distance: 0, isTipDown: true, toolID: 0x0842, spec: .intuosProSmall)
        }
        XCTAssertEqual(tracker.tiltStatus(settings: cfg), .unavailableSignal)
        XCTAssertTrue(tracker.shouldUseFixedAngle(settings: cfg))

        tracker.observeSample(rawX: 4000, rawY: 4000, tiltXNormalized: 0.30, tiltYNormalized: 0.10, distance: 8, isTipDown: false, toolID: 0x0842, spec: .intuosProSmall)
        XCTAssertEqual(tracker.tiltStatus(settings: cfg), .active)
        XCTAssertFalse(tracker.shouldUseFixedAngle(settings: cfg))
        XCTAssertTrue(tracker.hoverVariationObserved)
    }

    func testGhostPenGeometryRendererAndMotionLifecycle() throws {
        // Verify profiles & CGPath generation for all three styles
        for style in GhostPenStyle.allCases {
            let shape = GhostPenShape.shape(for: style)
            XCTAssertEqual(shape.radiusProfile.count, GhostPenShape.slices + 1)
            if !shape.isFlat {
                XCTAssertEqual(shape.radiusProfile[0], 0.0, accuracy: 0.0001)
                XCTAssertGreaterThan(shape.radiusProfile[GhostPenShape.slices], 0.01)
            }

            // Render into an offscreen RGBA bitmap and verify pixels were drawn
            let width = 320
            let height = 320
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let cs = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: &pixels,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return XCTFail("Failed to create CGContext")
            }

            var settings = GhostPenSettings()
            settings.style = style
            settings.showShadow = true
            settings.showPressureRing = true
            GhostPenPainter.paint(
                in: ctx,
                cx: 160,
                cy: 200,
                tiltXDegrees: 25,
                tiltYDegrees: -15,
                pressure: 0.65,
                lift: 8,
                isEraser: style == .sharp,
                settings: settings,
                useFixedAngle: style == .flat,
                scale: 0.7,
                length: 210
            )
            let nonZeroAlphaCount = stride(from: 3, to: pixels.count, by: 4).reduce(0) { $0 + (pixels[$1] > 0 ? 1 : 0) }
            XCTAssertGreaterThan(nonZeroAlphaCount, 200, "Expected visible rendered pixels for style \(style.rawValue)")
        }

        // Motion fade-in, hover lift disabled on non-hover hardware, and clean fade-out to zero
        let motion = GhostPenMotion()
        var settings = GhostPenSettings()
        settings.enabled = true
        settings.hoverLift = 20.0
        settings.holdMs = 60.0

        var input = GhostPenLiveInput()
        input.inProximity = true
        input.tiltXDegrees = 20.0
        input.tiltYDegrees = -10.0
        input.pressure = 0.0
        input.hoverNormalized = 0.8
        input.isTipDown = false
        input.hardwareSupportsHover = false
        input.lastSampleUptime = 10.0

        XCTAssertTrue(motion.step(input: input, settings: settings, now: 10.016))
        XCTAssertGreaterThan(motion.alpha, 0.3)
        XCTAssertEqual(motion.lift, 0.0, accuracy: 0.001, "Hover lift must remain 0 when hardware does not support hover distance")

        // Enable hover hardware -> lift increases smoothly
        input.hardwareSupportsHover = true
        XCTAssertTrue(motion.step(input: input, settings: settings, now: 10.032))
        XCTAssertGreaterThan(motion.lift, 1.0)

        // Pen leaves proximity -> fades completely to 0 after hold time
        input.inProximity = false
        var t = 10.20
        for _ in 0..<120 {
            _ = motion.step(input: input, settings: settings, now: t)
            t += 0.016
        }
        XCTAssertEqual(motion.alpha, 0.0, accuracy: 0.0001)

        // Settings JSON round-trip
        settings.style = .sharp
        settings.manualTilt = true
        settings.manualTiltAngle = 55.0
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(GhostPenSettings.self, from: encoded)
        XCTAssertEqual(decoded, settings)
    }

    @MainActor
    func testGhostPenToggleAndLocaleParity() throws {
        let controller = DriverController()
        let before = controller.currentConfig().ghostPen.enabled
        controller.toggleGhostPenEnabled()
        XCTAssertEqual(controller.currentConfig().ghostPen.enabled, !before)
        controller.toggleGhostPenEnabled()
        XCTAssertEqual(controller.currentConfig().ghostPen.enabled, before)

        let beforeSidecar = controller.currentConfig().ghostPen.followSystemTablets
        controller.toggleSystemTabletsEnabled()
        XCTAssertEqual(controller.currentConfig().ghostPen.followSystemTablets, !beforeSidecar)
        controller.toggleSystemTabletsEnabled()
        XCTAssertEqual(controller.currentConfig().ghostPen.followSystemTablets, beforeSidecar)
        controller.updateConfig { $0.ghostPen.enabled = before }

        let beforeCap = controller.currentProfile().pad.capacitiveTouchToPress
        controller.toggleCapacitiveTouchToPress()
        XCTAssertEqual(controller.currentProfile().pad.capacitiveTouchToPress, !beforeCap)
        controller.toggleCapacitiveTouchToPress()
        XCTAssertEqual(controller.currentProfile().pad.capacitiveTouchToPress, beforeCap)

        // Verify strict EN / FR key parity
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let enURL = repoRoot.appendingPathComponent("locales/en.json")
        let frURL = repoRoot.appendingPathComponent("locales/fr.json")
        let enDict = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: enURL))
        let frDict = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: frURL))

        let missingInFR = Set(enDict.keys).subtracting(frDict.keys)
        let missingInEN = Set(frDict.keys).subtracting(enDict.keys)
        XCTAssertTrue(missingInFR.isEmpty, "Keys missing in fr.json: \(missingInFR)")
        XCTAssertTrue(missingInEN.isEmpty, "Keys missing in en.json: \(missingInEN)")
        XCTAssertFalse(enDict.values.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }))
        XCTAssertFalse(frDict.values.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }))
    }

    func testGhostPenHoverTiltToleranceAndContinuousIntermediateAngles() {
        let motion = GhostPenMotion()
        var settings = GhostPenSettings()
        settings.enabled = true
        settings.smoothness = 0.0 // raw response to verify exact intermediate scaling
        settings.tiltSensitivity = 1.25
        settings.hoverTiltTolerance = 0.70

        // 1. Intermediate tilt angles map continuously and monotonically
        var outputs: [Double] = []
        var t = 1.0
        for rawDeg in [8.0, 18.0, 32.0, 48.0] {
            let input = GhostPenLiveInput(
                inProximity: true,
                tiltXDegrees: rawDeg,
                tiltYDegrees: 0.0,
                pressure: 0.5,
                hoverNormalized: 0.0,
                isTipDown: true,
                lastSampleUptime: t
            )
            _ = motion.step(input: input, settings: settings, now: t + 0.016)
            outputs.append(motion.tiltX)
            t += 0.016
        }
        XCTAssertLessThan(outputs[0], outputs[1])
        XCTAssertLessThan(outputs[1], outputs[2])
        XCTAssertLessThan(outputs[2], outputs[3])

        // 2. Lifting to high hover where EMR hardware drops tilt to (0, 0) holds the last reliable angle
        let highHoverDrop = GhostPenLiveInput(
            inProximity: true,
            tiltXDegrees: 0.0,
            tiltYDegrees: 0.0,
            pressure: 0.0,
            hoverNormalized: 0.85,
            isTipDown: false,
            lastSampleUptime: t
        )
        _ = motion.step(input: highHoverDrop, settings: settings, now: t + 0.016)
        XCTAssertGreaterThan(motion.tiltX, 30.0, "High hover with dropped raw tilt should hold the last reliable tilt angle")
    }

    func testCapacitiveExpressKeyTouchToPressDebounceAndNoDoubleTrigger() {
        var coord = CapacitiveExpressKeyCoordinator()

        // 1. Non-compatible tablet ignores capacitive touch completely
        let nonCompat = coord.updateCapacitiveTouch(mask: 0x01, keyCount: 6, enabled: true, hardwareSupported: false, delayMs: 0, now: 1.0)
        XCTAssertTrue(nonCompat.transitions.isEmpty)
        XCTAssertTrue(nonCompat.newlyPendingIndices.isEmpty)

        // 2. Debounced capacitive touch: brief 20ms brush does not trigger
        let r1 = coord.updateCapacitiveTouch(mask: 0x01, keyCount: 6, enabled: true, hardwareSupported: true, delayMs: 60, now: 2.0)
        XCTAssertTrue(r1.transitions.isEmpty)
        XCTAssertEqual(r1.newlyPendingIndices, [0])

        let early = coord.evaluatePending(keyCount: 6, enabled: true, hardwareSupported: true, delayMs: 60, now: 2.02)
        XCTAssertTrue(early.isEmpty)

        // Lift finger before 60ms -> cancelled cleanly
        let liftEarly = coord.updateCapacitiveTouch(mask: 0x00, keyCount: 6, enabled: true, hardwareSupported: true, delayMs: 60, now: 2.03)
        XCTAssertTrue(liftEarly.transitions.isEmpty)
        let afterLift = coord.evaluatePending(keyCount: 6, enabled: true, hardwareSupported: true, delayMs: 60, now: 2.10)
        XCTAssertTrue(afterLift.isEmpty)

        // 3. Sustained touch >= 60ms activates once; physical press on same key does NOT double-trigger
        let r2 = coord.updateCapacitiveTouch(mask: 0x02, keyCount: 6, enabled: true, hardwareSupported: true, delayMs: 60, now: 3.0)
        XCTAssertEqual(r2.newlyPendingIndices, [1])
        let ready = coord.evaluatePending(keyCount: 6, enabled: true, hardwareSupported: true, delayMs: 60, now: 3.065)
        XCTAssertEqual(ready.count, 1)
        XCTAssertEqual(ready[0].index, 1)
        XCTAssertEqual(ready[0].pressed, true)

        let physDown = coord.updatePhysical(mask: 0x02, keyCount: 6, capacitiveEnabled: true, hardwareSupported: true)
        XCTAssertTrue(physDown.isEmpty, "Physical press on already touch-activated key must not double-trigger")

        let physUp = coord.updatePhysical(mask: 0x00, keyCount: 6, capacitiveEnabled: true, hardwareSupported: true)
        XCTAssertTrue(physUp.isEmpty, "Releasing physical switch while finger remains on capacitive sensor stays held")

        let touchUp = coord.updateCapacitiveTouch(mask: 0x00, keyCount: 6, enabled: true, hardwareSupported: true, delayMs: 60, now: 3.20)
        XCTAssertEqual(touchUp.transitions.count, 1)
        XCTAssertEqual(touchUp.transitions[0].index, 1)
        XCTAssertEqual(touchUp.transitions[0].pressed, false)

        // 4. Instant mode (0ms) + disabling option cleanly releases held key
        let instant = coord.updateCapacitiveTouch(mask: 0x04, keyCount: 6, enabled: true, hardwareSupported: true, delayMs: 0, now: 4.0)
        XCTAssertEqual(instant.transitions.count, 1)
        XCTAssertEqual(instant.transitions[0].index, 2)
        XCTAssertEqual(instant.transitions[0].pressed, true)

        let disabled = coord.setCapacitiveEnabled(false, hardwareSupported: true, keyCount: 6)
        XCTAssertEqual(disabled.count, 1)
        XCTAssertEqual(disabled[0].index, 2)
        XCTAssertEqual(disabled[0].pressed, false)
    }

    func testApplePencilGenerationsSidecarMappingAndModifierDeviceBits() {
        // Verify Apple Pencil generation capabilities & relative proportions
        XCTAssertTrue(GhostPenStyle.applePencil1.isApplePencil)
        XCTAssertTrue(GhostPenStyle.applePencil2.isApplePencil)
        XCTAssertTrue(GhostPenStyle.applePencilUSBC.isApplePencil)
        XCTAssertTrue(GhostPenStyle.applePencilPro.isApplePencil)
        XCTAssertFalse(GhostPenStyle.applePencilUSBC.supportsHardwarePressure)
        XCTAssertTrue(GhostPenStyle.applePencil1.supportsHardwarePressure)
        XCTAssertTrue(GhostPenStyle.applePencil2.supportsHardwarePressure)
        XCTAssertTrue(GhostPenStyle.applePencilPro.supportsHardwarePressure)

        XCTAssertGreaterThan(GhostPenShape.applePencil1.lengthMultiplier, GhostPenShape.applePencil2.lengthMultiplier)
        XCTAssertGreaterThan(GhostPenShape.applePencil2.lengthMultiplier, GhostPenShape.applePencilUSBC.lengthMultiplier)

        // Verify Sidecar / Apple Pencil Cocoa -> Quartz & tilt mapping
        let proSample = SystemTabletSample.make(
            inProximity: true,
            cocoaLocation: CGPoint(x: 400, y: 200),
            primaryDisplayHeight: 1080,
            cocoaTiltX: 0.5,
            cocoaTiltY: -0.25,
            rotationDegrees: 42.0,
            pressure: 0.65,
            isTipDown: true,
            isEraser: false,
            styleSupportsPressure: true,
            timestamp: 12.0
        )
        XCTAssertEqual(proSample.screenPointQuartz.x, 400, accuracy: 0.01)
        XCTAssertEqual(proSample.screenPointQuartz.y, 880, accuracy: 0.01)
        XCTAssertEqual(proSample.tiltXDegrees, 30.0, accuracy: 0.01)
        XCTAssertEqual(proSample.tiltYDegrees, 15.0, accuracy: 0.01)
        XCTAssertEqual(proSample.rotationDegrees, 42.0, accuracy: 0.01)
        XCTAssertEqual(proSample.pressure, 0.65, accuracy: 0.001)
        XCTAssertTrue(proSample.hasAnalogPressure)

        // Apple Pencil USB-C suppresses pressure cleanly while keeping tilt
        let usbcSample = SystemTabletSample.make(
            inProximity: true,
            cocoaLocation: CGPoint(x: 100, y: 100),
            primaryDisplayHeight: 1000,
            cocoaTiltX: -0.5,
            cocoaTiltY: 0.5,
            rotationDegrees: 0.0,
            pressure: 1.0,
            isTipDown: true,
            isEraser: false,
            styleSupportsPressure: false,
            timestamp: 13.0
        )
        XCTAssertEqual(usbcSample.pressure, 0.0, accuracy: 0.0001)
        XCTAssertFalse(usbcSample.hasAnalogPressure)
        XCTAssertEqual(usbcSample.tiltXDegrees, -30.0, accuracy: 0.01)
        XCTAssertEqual(usbcSample.tiltYDegrees, -30.0, accuracy: 0.01)

        // Verify device-dependent modifier bits are included in KeyModifierMask.cgEventFlags
        XCTAssertNotEqual(KeyModifierMask.shift.cgEventFlags.rawValue & 0x000002, 0)
        XCTAssertNotEqual(KeyModifierMask.command.cgEventFlags.rawValue & 0x000008, 0)
        XCTAssertNotEqual(KeyModifierMask.option.cgEventFlags.rawValue & 0x000020, 0)
        XCTAssertNotEqual(KeyModifierMask.control.cgEventFlags.rawValue & 0x000001, 0)

        // Verify event-driven (Sidecar / Apple Pencil) pen stays live while held still on screen
        let heldStillTip = GhostPenLiveInput(
            inProximity: true,
            tiltXDegrees: 20,
            tiltYDegrees: -10,
            pressure: 0.5,
            isTipDown: true,
            eventsOnlyOnMove: true,
            lastSampleUptime: 10.0
        )
        XCTAssertTrue(GhostPenMotion.isInputLive(heldStillTip, now: 15.0))

        // While hovering still for 0.8s (within 1.5s hover timeout) it stays live; after proximity leave it hides
        let heldStillHover = GhostPenLiveInput(
            inProximity: true,
            tiltXDegrees: 20,
            tiltYDegrees: -10,
            pressure: 0.0,
            isTipDown: false,
            eventsOnlyOnMove: true,
            lastSampleUptime: 10.0
        )
        XCTAssertTrue(GhostPenMotion.isInputLive(heldStillHover, now: 10.8))
        XCTAssertFalse(GhostPenMotion.isInputLive(heldStillHover, now: 12.0))
    }
}
