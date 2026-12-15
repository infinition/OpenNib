import Foundation
import AppKit
import CoreGraphics
import Carbon.HIToolbox

public protocol HUDNotificationDelegate: AnyObject {
    @MainActor func showExpressKeysHUD(labels: [String], touchedMask: UInt8, pressedMask: UInt8)
    @MainActor func hideExpressKeysHUD()
    @MainActor func showToast(title: String)
    @MainActor func toggleRadialMenu(slices: [RadialSliceConfig], onSelect: @escaping (DriverAction) -> Void)
}

/// Central orchestrator binding WacomHIDManager -> Parsers -> Engine -> EventInjector,
/// managing per-application profile auto-switching, sleep/wake recovery, LEDs, HUD, and live UI telemetry.
public final class DriverController: @unchecked Sendable, WacomHIDDelegate, GestureActionSink {
    public let telemetry: LiveTelemetry
    public let ghostPenOverlay = GhostPenOverlayManager()
    public weak var hudDelegate: HUDNotificationDelegate?

    private let hidManager = WacomHIDManager()
    private let penParser = PenParser()
    private let padParser = PadParser()
    private let touchParser = TouchParser()
    private let mapper = CoordinateMapper()
    private let injector = EventInjector()
    private let gestureEngine = GestureEngine()
    private var systemTabletObserver: SystemTabletObserver?

    private let stateLock = NSLock()
    private var config: DriverConfig
    private var activeProfile: AppProfile
    private var activeSpec: TabletSpec = .intuosProSmall
    private var ghostPenCapabilities = GhostPenCapabilityTracker()
    private var systemTabletCapabilities = GhostPenCapabilityTracker()
    private var lastWacomPenUptime: TimeInterval = 0.0
    private var lastSystemTelemetryPush: TimeInterval = 0.0

    // Stylus button & tip state machine
    private var tipDown: Bool = false
    private var lowerBtnDown: Bool = false
    private var upperBtnDown: Bool = false
    private var activeButtonMouseOverride: MouseButtonAction? = nil
    private var precisionModeHeld: Bool = false
    private var lastScreenPoint: CGPoint = .zero
    private var lastNormalizedPoint: CGPoint = CGPoint(x: 0.5, y: 0.5)
    private var lastRelativeRawPoint: (x: Int, y: Int)? = nil
    private var lowBatteryAlertedThisCycle: Bool = false

    // Telemetry throttling (~30Hz to UI while keeping HID processing at full 200Hz)
    private var packetCounter: Int = 0
    private var lastRateSampleTime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var lastUITelemetryPush: TimeInterval = 0
    private var currentPacketRateHz: Int = 0
    private var lastPadState: PadState?

    // Held ExpressKey action map (to cleanly release modifiers/keys on release or profile switch)
    private var activeExpressActions: [Int: DriverAction] = [:]
    private var capacitiveKeyCoordinator = CapacitiveExpressKeyCoordinator()
    private let capacitiveKeyQueue = DispatchQueue(label: "com.infinition.OpenNib.CapacitiveKeys", qos: .userInteractive)
    private var capacitivePendingWorkItems: [Int: DispatchWorkItem] = [:]

    // Last valid Ghost Pen telemetry for high-hover (.inRange) continuity
    private var lastGhostPenTiltXDeg: Double = 0.0
    private var lastGhostPenTiltYDeg: Double = 0.0
    private var lastGhostPenIsEraser: Bool = false

    private var workspaceObservers: [NSObjectProtocol] = []
    private var permissionPollTask: Task<Void, Never>?

    @MainActor
    public init() {
        let loaded = ConfigStore.load()
        self.config = loaded
        self.activeProfile = loaded.profiles.first(where: { $0.isDefault }) ?? loaded.profiles[0]
        self.telemetry = LiveTelemetry()
        self.telemetry.activeProfileID = self.activeProfile.id
        self.telemetry.activeRingModeIndex = self.activeProfile.pad.activeRingModeIndex
        self.telemetry.accessibilityGranted = EventInjector.isAccessibilityTrusted(prompt: false)

        L10n.shared.setLanguage(loaded.language)

        self.hidManager.delegate = self
        self.gestureEngine.sink = self
    }

    @MainActor
    public func start() {
        setupWorkspaceObservers()
        updateActiveProfileForFrontmostApp()
        hidManager.start()
        syncLEDs()
        let gp = currentConfig().ghostPen
        ghostPenOverlay.applySettings(gp)
        syncSystemTabletObserver(settings: gp)
        syncGhostPenCapabilityTelemetry()
        refreshPermissions(prompt: false)
        startPermissionPollIfNeeded()
    }

    @MainActor
    public func stop() {
        permissionPollTask?.cancel()
        permissionPollTask = nil
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        systemTabletObserver?.stop()
        ghostPenOverlay.stop()
        resetCapacitiveKeys()
        injector.shutdown()
        gestureEngine.cancelActiveGesture()
        hidManager.stop()
    }

    @MainActor
    private func startPermissionPollIfNeeded() {
        permissionPollTask?.cancel()
        guard !telemetry.accessibilityGranted else { return }
        permissionPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self else { break }
                let granted = EventInjector.isAccessibilityTrusted(prompt: false)
                if granted != self.telemetry.accessibilityGranted {
                    self.telemetry.accessibilityGranted = granted
                }
                if granted {
                    self.permissionPollTask = nil
                    break
                }
            }
        }
    }

    // MARK: - Config Management

    public func currentConfig() -> DriverConfig {
        stateLock.lock()
        defer { stateLock.unlock() }
        return config
    }

    public func currentProfile() -> AppProfile {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeProfile
    }

    @MainActor
    public func updateConfig(_ mutate: (inout DriverConfig) -> Void) {
        stateLock.lock()
        var copy = config
        let currentActiveID = activeProfile.id
        stateLock.unlock()

        mutate(&copy)

        let newActive = copy.profiles.first(where: { $0.id == currentActiveID })
            ?? copy.profiles.first(where: { $0.isDefault })
            ?? copy.profiles[0]

        stateLock.lock()
        config = copy
        activeProfile = newActive
        stateLock.unlock()

        reconcileCapacitiveKeyToggle(profile: newActive)

        ConfigStore.save(copy)
        L10n.shared.setLanguage(copy.language)
        telemetry.activeProfileID = newActive.id
        telemetry.activeRingModeIndex = newActive.pad.activeRingModeIndex
        telemetry.configRevision += 1
        syncLEDs()
        ghostPenOverlay.applySettings(copy.ghostPen)
        syncSystemTabletObserver(settings: copy.ghostPen)
        syncGhostPenCapabilityTelemetry()
    }

    @MainActor
    private func syncSystemTabletObserver(settings: GhostPenSettings) {
        let shouldObserve = settings.enabled && settings.followSystemTablets
        if shouldObserve && systemTabletObserver == nil {
            let obs = SystemTabletObserver()
            obs.onSample = { [weak self] sample in
                self?.handleSystemTabletSample(sample)
            }
            systemTabletObserver = obs
        }
        systemTabletObserver?.setEnabled(shouldObserve, styleSupportsPressure: settings.style.supportsHardwarePressure)
        if !shouldObserve && telemetry.systemTabletActive {
            telemetry.systemTabletActive = false
            telemetry.systemTabletHasPressure = false
        }
    }

    @MainActor
    private func handleSystemTabletSample(_ sample: SystemTabletSample) {
        let now = sample.timestamp
        stateLock.lock()
        let wacomRecentlyActive = (now - lastWacomPenUptime) < 0.35
        let gpCfg = config.ghostPen
        let isLeftHanded = activeProfile.pen.leftHanded
        stateLock.unlock()

        // If a Wacom HID stylus is actively driving OpenNib, let Wacom keep priority
        guard !wacomRecentlyActive, gpCfg.enabled, gpCfg.followSystemTablets else { return }

        let systemSpec = TabletSpec(
            vendorID: 0x05AC,
            productID: 0x0000,
            modelName: "Sidecar / Apple Pencil",
            xMax: 10000,
            yMax: 10000,
            pressureMax: gpCfg.style.supportsHardwarePressure ? 4095 : 0,
            touchXMax: 0,
            touchYMax: 0,
            touchMaxContacts: 0,
            expressKeyCount: 0,
            hasTouchRing: false,
            hasTouch: false,
            hasCapacitiveExpressKeys: false,
            supportsTilt: true,
            supportsHoverDistance: false,
            maxHoverDistance: 0,
            tiltMaxDegrees: 60.0
        )

        stateLock.lock()
        if sample.inProximity {
            systemTabletCapabilities.observeSample(
                rawX: Int(sample.screenPointQuartz.x * 10.0),
                rawY: Int(sample.screenPointQuartz.y * 10.0),
                tiltXNormalized: sample.tiltXDegrees / 60.0,
                tiltYNormalized: sample.tiltYDegrees / 60.0,
                distance: sample.isTipDown ? 0 : 20,
                isTipDown: sample.isTipDown,
                toolID: 0x0823,
                spec: systemSpec
            )
        }
        let status = systemTabletCapabilities.tiltStatus(settings: gpCfg)
        let useFixed = systemTabletCapabilities.shouldUseFixedAngle(settings: gpCfg)
        stateLock.unlock()

        let gpInput = GhostPenLiveInput(
            inProximity: sample.inProximity,
            screenPointQuartz: sample.screenPointQuartz,
            hasScreenPoint: sample.hasScreenPoint,
            tiltXDegrees: sample.tiltXDegrees,
            tiltYDegrees: sample.tiltYDegrees,
            rotationDegrees: sample.rotationDegrees,
            pressure: sample.pressure,
            hoverNormalized: sample.hoverNormalized,
            isTipDown: sample.isTipDown,
            isEraser: sample.isEraser,
            isLeftHanded: isLeftHanded,
            hardwareSupportsTilt: true,
            hardwareSupportsHover: false,
            toolSupportsTilt: true,
            eventsOnlyOnMove: true,
            lastSampleUptime: sample.inProximity ? now : (now - GhostPenMotion.eventDrivenHoverTimeoutSeconds)
        )
        ghostPenOverlay.updateFromHID(input: gpInput, useFixedAngle: useFixed)

        if !sample.inProximity || (now - lastSystemTelemetryPush) >= 0.033 {
            lastSystemTelemetryPush = now
            telemetry.systemTabletActive = sample.inProximity
            if sample.hasAnalogPressure {
                telemetry.systemTabletHasPressure = true
            }
            if !telemetry.isConnected {
                telemetry.penInProximity = sample.inProximity
                telemetry.toolKind = sample.isEraser ? .eraser : .pen
                telemetry.tiltX = sample.tiltXDegrees / 60.0
                telemetry.tiltY = sample.tiltYDegrees / 60.0
                telemetry.rotation = sample.rotationDegrees
                telemetry.curvedPressure = sample.pressure
            }
            telemetry.ghostPenTiltStatus = status
            telemetry.ghostPenUsingFixedAngleFallback = useFixed
        }
    }

    @MainActor
    public func toggleGhostPenEnabled() {
        var newState = false
        updateConfig { cfg in
            cfg.ghostPen.enabled.toggle()
            newState = cfg.ghostPen.enabled
        }
        let msg = L10n.shared.t(newState ? "ghostpen.hud_on" : "ghostpen.hud_off")
        hudDelegate?.showToast(title: msg)
    }

    @MainActor
    public func toggleSystemTabletsEnabled() {
        var newState = false
        updateConfig { cfg in
            cfg.ghostPen.followSystemTablets.toggle()
            newState = cfg.ghostPen.followSystemTablets
            if newState && !cfg.ghostPen.enabled {
                cfg.ghostPen.enabled = true
            }
        }
        let msg = L10n.shared.t(newState ? "ghostpen.hud_sidecar_on" : "ghostpen.hud_sidecar_off")
        hudDelegate?.showToast(title: msg)
    }

    @MainActor
    public func toggleCapacitiveTouchToPress() {
        let targetID = currentProfile().id
        var newState = false
        updateConfig { cfg in
            if let idx = cfg.profiles.firstIndex(where: { $0.id == targetID }) {
                cfg.profiles[idx].pad.capacitiveTouchToPress.toggle()
                newState = cfg.profiles[idx].pad.capacitiveTouchToPress
            }
        }
        let msg = L10n.shared.t(newState ? "pad.hud_capacitive_press_on" : "pad.hud_capacitive_press_off")
        hudDelegate?.showToast(title: msg)
    }

    @MainActor
    private func syncGhostPenCapabilityTelemetry() {
        stateLock.lock()
        let gpCfg = config.ghostPen
        let status = ghostPenCapabilities.tiltStatus(settings: gpCfg)
        let fixed = ghostPenCapabilities.shouldUseFixedAngle(settings: gpCfg)
        let hover = ghostPenCapabilities.hoverVariationObserved
        stateLock.unlock()

        if telemetry.ghostPenTiltStatus != status {
            telemetry.ghostPenTiltStatus = status
        }
        if telemetry.ghostPenUsingFixedAngleFallback != fixed {
            telemetry.ghostPenUsingFixedAngleFallback = fixed
        }
        if telemetry.ghostPenHoverDetected != hover {
            telemetry.ghostPenHoverDetected = hover
        }
    }

    @MainActor
    public func selectProfile(id: UUID) {
        stateLock.lock()
        guard let found = config.profiles.first(where: { $0.id == id }) else {
            stateLock.unlock()
            return
        }
        activeProfile = found
        stateLock.unlock()

        reconcileCapacitiveKeyToggle(profile: found)

        telemetry.activeProfileID = found.id
        telemetry.activeRingModeIndex = found.pad.activeRingModeIndex
        syncLEDs()
    }

    @MainActor
    public func toggleTouchEnabled() {
        let targetID = currentProfile().id
        var newState = false
        updateConfig { cfg in
            if let idx = cfg.profiles.firstIndex(where: { $0.id == targetID }) {
                cfg.profiles[idx].touch.enabled.toggle()
                newState = cfg.profiles[idx].touch.enabled
            }
        }
        let msg = L10n.shared.t(newState ? "pad.hud_touch_on" : "pad.hud_touch_off")
        hudDelegate?.showToast(title: msg)
    }

    @MainActor
    public func cycleRingMode() {
        let targetID = currentProfile().id
        var modeTitle = ""
        updateConfig { cfg in
            if let idx = cfg.profiles.firstIndex(where: { $0.id == targetID }) {
                let count = max(1, cfg.profiles[idx].pad.ringModes.count)
                let next = (cfg.profiles[idx].pad.activeRingModeIndex + 1) % count
                cfg.profiles[idx].pad.activeRingModeIndex = next
                modeTitle = cfg.profiles[idx].pad.ringModes[next].displayName(l10n: L10n.shared)
            }
        }
        hudDelegate?.showToast(title: L10n.shared.t("pad.hud_ring_mode", ["mode": modeTitle]))
    }

    @MainActor
    public func setRingMode(_ index: Int) {
        let targetID = currentProfile().id
        var modeTitle = ""
        updateConfig { cfg in
            if let idx = cfg.profiles.firstIndex(where: { $0.id == targetID }) {
                let clamped = max(0, min(cfg.profiles[idx].pad.ringModes.count - 1, index))
                cfg.profiles[idx].pad.activeRingModeIndex = clamped
                modeTitle = cfg.profiles[idx].pad.ringModes[clamped].displayName(l10n: L10n.shared)
            }
        }
        hudDelegate?.showToast(title: L10n.shared.t("pad.hud_ring_mode", ["mode": modeTitle]))
    }

    @MainActor
    public func cycleDisplayTarget() {
        let targetID = currentProfile().id
        let displays = CoordinateMapper.connectedDisplays()
        var label = ""
        updateConfig { cfg in
            guard let idx = cfg.profiles.firstIndex(where: { $0.id == targetID }) else { return }
            let current = cfg.profiles[idx].pen.displayTarget
            var targets: [DisplayTarget] = [.main]
            for d in displays where !d.isMain {
                targets.append(.displayID(d.id))
            }
            if displays.count > 1 {
                targets.append(.all)
            }
            let pos = targets.firstIndex(of: current) ?? 0
            let next = targets[(pos + 1) % targets.count]
            cfg.profiles[idx].pen.displayTarget = next
            switch next {
            case .main:
                label = L10n.shared.t("pen.display.main")
            case .all:
                label = L10n.shared.t("pen.display.all")
            case .displayID(let did):
                if let d = displays.first(where: { $0.id == did }) {
                    label = L10n.shared.t("pen.display.index", [
                        "index": "\(d.index)",
                        "width": "\(Int(d.bounds.width))",
                        "height": "\(Int(d.bounds.height))"
                    ])
                }
            }
        }
        hudDelegate?.showToast(title: L10n.shared.t("pad.hud_display_switch", ["display": label]))
    }

    @MainActor
    public func resetUSBConnection() {
        penParser.reset()
        padParser.reset()
        touchParser.reset()
        resetCapacitiveKeys()
        gestureEngine.cancelActiveGesture()
        injector.releaseAllSyntheticModifiers()
        hidManager.resetConnection()
    }

    @MainActor
    public func refreshPermissions(prompt: Bool) {
        let granted = EventInjector.isAccessibilityTrusted(prompt: prompt)
        telemetry.accessibilityGranted = granted
    }

    public func syncLEDs() {
        let profile = currentProfile()
        hidManager.setTouchRingLED(
            modeIndex: profile.pad.activeRingModeIndex,
            brightness: profile.pad.ledBrightness,
            cropBrightness: profile.pad.cropLedBrightness
        )
    }

    @MainActor
    public func exportConfiguration(to url: URL) throws {
        try ConfigStore.exportConfig(currentConfig(), to: url)
    }

    @MainActor
    public func importConfiguration(from url: URL) throws {
        let imported = try ConfigStore.importConfig(from: url)
        updateConfig { cfg in
            cfg = imported
        }
    }

    @MainActor
    public func performDiscreteActionFromUI(_ action: DriverAction) {
        triggerDiscreteAction(action)
    }

    /// Evaluates whether a low-battery warning should fire (with 5% hysteresis so it alerts once per discharge cycle).
    public static func shouldTriggerLowBatteryAlert(
        percent: Int,
        charging: Bool,
        enabled: Bool,
        threshold: Int,
        alreadyAlerted: inout Bool
    ) -> Bool {
        if charging || percent > threshold + 5 {
            alreadyAlerted = false
            return false
        }
        guard enabled, percent <= threshold, !alreadyAlerted else {
            return false
        }
        alreadyAlerted = true
        return true
    }

    // MARK: - Workspace Observers (App Auto-Switch & Wake Recovery)

    @MainActor
    private func setupWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter

        let appObs = nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.updateActiveProfileForFrontmostApp()
            }
        }
        let wakeObs = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                Task { @MainActor in
                    self?.resetUSBConnection()
                }
            }
        }
        workspaceObservers = [appObs, wakeObs]
    }

    @MainActor
    private func updateActiveProfileForFrontmostApp() {
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              let bundleID = frontApp.bundleIdentifier else { return }

        telemetry.frontmostBundleID = bundleID

        stateLock.lock()
        let autoSwitch = config.autoSwitchProfiles
        let profiles = config.profiles
        stateLock.unlock()

        guard autoSwitch else { return }
        // Do not switch away when opening our own driver control center
        if bundleID == Bundle.main.bundleIdentifier { return }

        let matched = profiles.first(where: { profile in
            profile.bundleIdentifiers.contains { bid in
                bundleID.caseInsensitiveCompare(bid) == .orderedSame
            }
        }) ?? profiles.first(where: { $0.isDefault }) ?? profiles.first

        if let matched, matched.id != currentProfile().id {
            // Release any held synthetic modifiers on profile change
            injector.releaseAllSyntheticModifiers()
            selectProfile(id: matched.id)
        }
    }

    // MARK: - WacomHIDDelegate (Called on Real-Time HID Thread)

    public func hidDidConnect(spec: TabletSpec, transport: ConnectionTransport) {
        stateLock.lock()
        activeSpec = spec
        ghostPenCapabilities.configureHardware(spec: spec)
        stateLock.unlock()

        syncLEDs()
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.telemetry.isConnected = true
            self.telemetry.connectedSpec = spec
            self.telemetry.transport = transport
            self.syncGhostPenCapabilityTelemetry()
            if transport == .usb {
                self.telemetry.batteryPercent = nil
                self.telemetry.isCharging = false
                self.lowBatteryAlertedThisCycle = false
            }
            // Ensure all profiles have at least spec.expressKeyCount slots (e.g. 8 keys for M/L)
            if self.currentProfile().pad.expressKeys.count < spec.expressKeyCount {
                self.updateConfig { cfg in
                    for i in 0..<cfg.profiles.count {
                        cfg.profiles[i].pad.ensureExpressKeyCount(spec.expressKeyCount)
                    }
                }
            }
        }
    }

    public func hidDidUpdateWirelessBattery(percent: Int, charging: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.telemetry.batteryPercent != percent || self.telemetry.isCharging != charging {
                self.telemetry.batteryPercent = percent
                self.telemetry.isCharging = charging
            }
            let cfg = self.currentConfig()
            if Self.shouldTriggerLowBatteryAlert(
                percent: percent,
                charging: charging,
                enabled: cfg.lowBatteryAlertEnabled,
                threshold: cfg.lowBatteryThresholdPercent,
                alreadyAlerted: &self.lowBatteryAlertedThisCycle
            ) {
                NSSound.beep()
                let msg = L10n.shared.t("overview.battery_low_toast", ["percent": "\(percent)"])
                self.hudDelegate?.showToast(title: msg)
            }
        }
    }

    public func hidDidDisconnect() {
        penParser.reset()
        padParser.reset()
        touchParser.reset()
        resetCapacitiveKeys()
        gestureEngine.cancelActiveGesture()
        injector.releaseAllSyntheticModifiers()
        tipDown = false
        lowerBtnDown = false
        upperBtnDown = false
        lastPadState = nil

        stateLock.lock()
        ghostPenCapabilities.resetForDisconnect()
        let useFixed = ghostPenCapabilities.shouldUseFixedAngle(settings: config.ghostPen)
        stateLock.unlock()

        ghostPenOverlay.updateFromHID(input: GhostPenLiveInput(), useFixedAngle: useFixed)

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.telemetry.isConnected = false
            self.telemetry.penInProximity = false
            self.telemetry.activeTouchPoints = []
            self.telemetry.packetRateHz = 0
            self.telemetry.batteryPercent = nil
            self.telemetry.isCharging = false
            self.syncGhostPenCapabilityTelemetry()
        }
    }

    public func hidDidReceivePenPadReport(_ report: [UInt8]) {
        guard let reportID = report.first else { return }

        // Track live packet rate
        let now = ProcessInfo.processInfo.systemUptime
        packetCounter += 1
        if now - lastRateSampleTime >= 0.5 {
            currentPacketRateHz = Int(Double(packetCounter) / (now - lastRateSampleTime))
            packetCounter = 0
            lastRateSampleTime = now
        }

        if reportID == 0x02 {
            handlePenReport(report, now: now)
        } else if reportID == 0x03 {
            handlePadReport(report, now: now)
        }
    }

    public func hidDidReceiveTouchReport(_ report: [UInt8]) {
        let profile = currentProfile()
        let spec = currentSpec()
        let now = ProcessInfo.processInfo.systemUptime

        let frame = report.withUnsafeBufferPointer { buf in
            touchParser.parse(
                buf,
                xMax: spec.touchXMax,
                yMax: spec.touchYMax,
                leftHanded: profile.pen.leftHanded,
                timestamp: now
            )
        }

        guard let frame else { return }

        let suppressed = gestureEngine.isPalmRejected(settings: profile.touch, now: now)
        gestureEngine.processFrame(frame, settings: profile.touch)

        let liveContacts = frame.contacts.map {
            LiveTouchPoint(id: $0.id, normalizedX: $0.normalizedX, normalizedY: $0.normalizedY, width: $0.width, height: $0.height)
        }

        if now - lastUITelemetryPush >= 0.016 || liveContacts.isEmpty {
            lastUITelemetryPush = now
            Task { @MainActor [weak self] in
                self?.telemetry.activeTouchPoints = liveContacts
                self?.telemetry.touchTemporarilySuppressed = suppressed
            }
        }
    }

    // MARK: - Pen Report Processing

    private func handlePenReport(_ report: [UInt8], now: TimeInterval) {
        let profile = currentProfile()
        let spec = currentSpec()
        let penCfg = profile.pen

        let event = report.withUnsafeBufferPointer { buf in
            penParser.parse(buf, pressureMax: spec.pressureMax)
        }
        guard let event else { return }

        switch event {
        case .proximityEnter(let toolID, let serial, let toolKind):
            mapper.resetSmoothing()
            lastRelativeRawPoint = nil
            gestureEngine.notifyPenProximity(inProximity: true, now: now)
            let effectiveKind: StylusToolKind = (toolKind == .eraser && penCfg.eraserBehavior != .nativeEraser) ? .pen : toolKind
            injector.postTabletProximity(
                entering: true,
                spec: spec,
                toolKind: effectiveKind,
                toolID: toolID,
                serial: serial
            )
            stateLock.lock()
            ghostPenCapabilities.observeProximityEnter(toolID: toolID, spec: spec)
            let gpCfg = config.ghostPen
            let tiltStatus = ghostPenCapabilities.tiltStatus(settings: gpCfg)
            let useFixed = ghostPenCapabilities.shouldUseFixedAngle(settings: gpCfg)
            stateLock.unlock()

            var enterInput = GhostPenLiveInput()
            enterInput.inProximity = true
            enterInput.isEraser = (toolKind == .eraser && penCfg.eraserBehavior != .disabled)
            enterInput.isLeftHanded = penCfg.leftHanded
            enterInput.hardwareSupportsTilt = spec.supportsTilt
            enterInput.hardwareSupportsHover = spec.supportsHoverDistance
            enterInput.toolSupportsTilt = StylusToolKind.toolSupportsTilt(toolID)
            enterInput.lastSampleUptime = now
            ghostPenOverlay.updateFromHID(input: enterInput, useFixedAngle: useFixed)

            Task { @MainActor [weak self] in
                self?.telemetry.penInProximity = true
                self?.telemetry.toolKind = toolKind
                self?.telemetry.toolID = toolID
                self?.telemetry.toolSerial = serial
                self?.telemetry.touchTemporarilySuppressed = true
                self?.telemetry.ghostPenTiltStatus = tiltStatus
                self?.telemetry.ghostPenUsingFixedAngleFallback = useFixed
            }

        case .proximityLeave(let toolID, let serial, let toolKind):
            lastRelativeRawPoint = nil
            // Cleanly release tip and stylus buttons on lift
            if tipDown {
                tipDown = false
                let releaseSample = PenSample(
                    rawX: 0, rawY: 0, pressure: 0, tiltX: 0, tiltY: 0, distance: 63,
                    lowerButton: false, upperButton: false, rotation: 0, wheel: 0,
                    toolKind: toolKind, toolID: toolID, serial: serial
                )
                let btnType: CGEventType = (toolKind == .eraser && penCfg.eraserBehavior == .rightClick) ? .rightMouseUp : .leftMouseUp
                let btn: CGMouseButton = (btnType == .rightMouseUp) ? .right : .left
                injector.postPenMouseEvent(
                    type: btnType,
                    button: btn,
                    at: lastScreenPoint,
                    sample: releaseSample,
                    pressure: 0,
                    tiltX: 0,
                    tiltY: 0,
                    buttonMask: 0
                )
            }
            if lowerBtnDown {
                lowerBtnDown = false
                executeAction(penCfg.lowerButton, pressed: false)
            }
            if upperBtnDown {
                upperBtnDown = false
                executeAction(penCfg.upperButton, pressed: false)
            }
            activeButtonMouseOverride = nil

            injector.postTabletProximity(
                entering: false,
                spec: spec,
                toolKind: toolKind,
                toolID: toolID,
                serial: serial
            )
            gestureEngine.notifyPenProximity(inProximity: false, now: now)

            stateLock.lock()
            let leaveFixed = ghostPenCapabilities.shouldUseFixedAngle(settings: config.ghostPen)
            stateLock.unlock()

            var leaveInput = GhostPenLiveInput()
            leaveInput.inProximity = false
            leaveInput.screenPointQuartz = lastScreenPoint
            leaveInput.hasScreenPoint = true
            leaveInput.isEraser = (toolKind == .eraser)
            leaveInput.isLeftHanded = penCfg.leftHanded
            leaveInput.hardwareSupportsTilt = spec.supportsTilt
            leaveInput.hardwareSupportsHover = spec.supportsHoverDistance
            leaveInput.toolSupportsTilt = StylusToolKind.toolSupportsTilt(toolID)
            leaveInput.lastSampleUptime = now - GhostPenMotion.signalTimeoutSeconds
            ghostPenOverlay.updateFromHID(input: leaveInput, useFixedAngle: leaveFixed)

            Task { @MainActor [weak self] in
                self?.telemetry.penInProximity = false
                self?.telemetry.rawPressure = 0
                self?.telemetry.curvedPressure = 0
                self?.telemetry.lowerButtonPressed = false
                self?.telemetry.upperButtonPressed = false
                self?.telemetry.packetRateHz = 0
            }

        case .inRange:
            gestureEngine.notifyPenProximity(inProximity: true, now: now)
            stateLock.lock()
            let inRangeFixed = ghostPenCapabilities.shouldUseFixedAngle(settings: config.ghostPen)
            stateLock.unlock()

            let inRangeInput = GhostPenLiveInput(
                inProximity: true,
                screenPointQuartz: lastScreenPoint,
                hasScreenPoint: lastScreenPoint != .zero,
                tiltXDegrees: lastGhostPenTiltXDeg,
                tiltYDegrees: lastGhostPenTiltYDeg,
                pressure: 0.0,
                hoverNormalized: 1.0,
                isTipDown: false,
                isEraser: lastGhostPenIsEraser,
                isLeftHanded: penCfg.leftHanded,
                hardwareSupportsTilt: spec.supportsTilt,
                hardwareSupportsHover: spec.supportsHoverDistance,
                toolSupportsTilt: StylusToolKind.toolSupportsTilt(penParser.currentToolID),
                lastSampleUptime: now
            )
            ghostPenOverlay.updateFromHID(input: inRangeInput, useFixedAngle: inRangeFixed)

        case .sample(let sample):
            gestureEngine.notifyPenProximity(inProximity: true, now: now)

            let screenPt: CGPoint
            let normX: Double
            let normY: Double

            if penCfg.trackingMode == .relative {
                var nx = max(0.0, min(1.0, Double(sample.rawX) / Double(max(1, spec.xMax))))
                var ny = max(0.0, min(1.0, Double(sample.rawY) / Double(max(1, spec.yMax))))
                if penCfg.leftHanded {
                    nx = 1.0 - nx
                    ny = 1.0 - ny
                }
                normX = nx
                normY = ny

                let cur = injector.currentCursorLocation()
                let bounds = CoordinateMapper.targetBounds(for: penCfg.displayTarget)
                if let prev = lastRelativeRawPoint {
                    var dxRaw = Double(sample.rawX - prev.x) / Double(max(1, spec.xMax))
                    var dyRaw = Double(sample.rawY - prev.y) / Double(max(1, spec.yMax))
                    if penCfg.leftHanded {
                        dxRaw = -dxRaw
                        dyRaw = -dyRaw
                    }
                    let precMult = precisionModeHeld ? max(0.1, min(0.9, penCfg.precisionScale)) : 1.0
                    let gainX = Double(bounds.width) * penCfg.relativeSpeed * precMult
                    let gainY = Double(bounds.height) * penCfg.relativeSpeed * precMult
                    let targetX = max(Double(bounds.minX), min(Double(bounds.maxX - 1), Double(cur.x) + dxRaw * gainX))
                    let targetY = max(Double(bounds.minY), min(Double(bounds.maxY - 1), Double(cur.y) + dyRaw * gainY))
                    screenPt = CGPoint(x: targetX, y: targetY)
                } else {
                    screenPt = cur
                }
                lastRelativeRawPoint = (sample.rawX, sample.rawY)
            } else {
                lastRelativeRawPoint = nil
                let mapped = mapper.mapToScreen(
                    rawX: sample.rawX,
                    rawY: sample.rawY,
                    spec: spec,
                    settings: penCfg,
                    precisionMode: precisionModeHeld
                )
                screenPt = mapped.screenPoint
                normX = mapped.normalizedX
                normY = mapped.normalizedY
            }
            lastScreenPoint = screenPt
            lastNormalizedPoint = CGPoint(x: normX, y: normY)

            let tiltX = penCfg.leftHanded ? -sample.tiltX : sample.tiltX
            let tiltY = penCfg.leftHanded ? -sample.tiltY : sample.tiltY

            let isEraserDisabled = (sample.toolKind == .eraser && penCfg.eraserBehavior == .disabled)
            let isEraserRightClick = (sample.toolKind == .eraser && penCfg.eraserBehavior == .rightClick)

            let curvedP = isEraserDisabled ? 0.0 : PressureCurve.evaluate(
                raw: sample.pressure,
                maxRaw: spec.pressureMax,
                settings: penCfg.pressure
            )
            let isTipPressed = curvedP > 0.0

            // Handle barrel buttons (Hover Click vs Click-and-Tap)
            let canTriggerButtons = penCfg.hoverClick || isTipPressed
            if sample.lowerButton != lowerBtnDown {
                if sample.lowerButton && canTriggerButtons {
                    lowerBtnDown = true
                    handleStylusBarrelButton(penCfg.lowerButton, pressed: true, at: screenPt, sample: sample, tiltX: tiltX, tiltY: tiltY)
                } else if !sample.lowerButton && lowerBtnDown {
                    lowerBtnDown = false
                    handleStylusBarrelButton(penCfg.lowerButton, pressed: false, at: screenPt, sample: sample, tiltX: tiltX, tiltY: tiltY)
                }
            }
            if sample.upperButton != upperBtnDown {
                if sample.upperButton && canTriggerButtons {
                    upperBtnDown = true
                    handleStylusBarrelButton(penCfg.upperButton, pressed: true, at: screenPt, sample: sample, tiltX: tiltX, tiltY: tiltY)
                } else if !sample.upperButton && upperBtnDown {
                    upperBtnDown = false
                    handleStylusBarrelButton(penCfg.upperButton, pressed: false, at: screenPt, sample: sample, tiltX: tiltX, tiltY: tiltY)
                }
            }

            var btnMask: Int64 = 0
            if isTipPressed { btnMask |= 1 }
            if lowerBtnDown { btnMask |= 2 }
            if upperBtnDown { btnMask |= 4 }

            // If a barrel button is currently holding right or middle mouse button, emit corresponding dragged event while moving!
            if let mouseOverride = activeButtonMouseOverride {
                let dragType: CGEventType
                let cgBtn: CGMouseButton
                switch mouseOverride {
                case .right:
                    dragType = .rightMouseDragged
                    cgBtn = .right
                case .middle:
                    dragType = .otherMouseDragged
                    cgBtn = .center
                case .left, .doubleLeft:
                    dragType = .leftMouseDragged
                    cgBtn = .left
                }
                injector.postPenMouseEvent(
                    type: dragType,
                    button: cgBtn,
                    at: screenPt,
                    sample: sample,
                    pressure: curvedP,
                    tiltX: tiltX,
                    tiltY: tiltY,
                    buttonMask: btnMask
                )
            } else {
                // Normal Tip Down / Dragged / Up / Hover Move
                let primaryDown: CGEventType = isEraserRightClick ? .rightMouseDown : .leftMouseDown
                let primaryDrag: CGEventType = isEraserRightClick ? .rightMouseDragged : .leftMouseDragged
                let primaryUp: CGEventType   = isEraserRightClick ? .rightMouseUp : .leftMouseUp
                let primaryBtn: CGMouseButton = isEraserRightClick ? .right : .left

                if isTipPressed && !tipDown {
                    tipDown = true
                    injector.postPenMouseEvent(
                        type: primaryDown,
                        button: primaryBtn,
                        at: screenPt,
                        sample: sample,
                        pressure: curvedP,
                        tiltX: tiltX,
                        tiltY: tiltY,
                        buttonMask: btnMask,
                        emitStandaloneTabletPointer: penCfg.emitTabletPointerEvents
                    )
                } else if isTipPressed && tipDown {
                    injector.postPenMouseEvent(
                        type: primaryDrag,
                        button: primaryBtn,
                        at: screenPt,
                        sample: sample,
                        pressure: curvedP,
                        tiltX: tiltX,
                        tiltY: tiltY,
                        buttonMask: btnMask,
                        emitStandaloneTabletPointer: penCfg.emitTabletPointerEvents
                    )
                } else if !isTipPressed && tipDown {
                    tipDown = false
                    injector.postPenMouseEvent(
                        type: primaryUp,
                        button: primaryBtn,
                        at: screenPt,
                        sample: sample,
                        pressure: 0.0,
                        tiltX: tiltX,
                        tiltY: tiltY,
                        buttonMask: btnMask
                    )
                } else {
                    injector.postPenMouseEvent(
                        type: .mouseMoved,
                        button: .left,
                        at: screenPt,
                        sample: sample,
                        pressure: 0.0,
                        tiltX: tiltX,
                        tiltY: tiltY,
                        buttonMask: btnMask
                    )
                }
            }

            // Update Ghost Pen capability detector & real-time overlay feed
            stateLock.lock()
            lastWacomPenUptime = now
            ghostPenCapabilities.observeSample(
                rawX: sample.rawX,
                rawY: sample.rawY,
                tiltXNormalized: sample.tiltX,
                tiltYNormalized: sample.tiltY,
                distance: sample.distance,
                isTipDown: isTipPressed,
                toolID: sample.toolID,
                spec: spec
            )
            let gpCfg = config.ghostPen
            let gpTiltStatus = ghostPenCapabilities.tiltStatus(settings: gpCfg)
            let gpUseFixed = ghostPenCapabilities.shouldUseFixedAngle(settings: gpCfg)
            let gpHoverDetected = ghostPenCapabilities.hoverVariationObserved
            stateLock.unlock()

            let hoverNorm = spec.supportsHoverDistance
                ? max(0.0, min(1.0, Double(sample.distance) / Double(max(1, spec.maxHoverDistance))))
                : 0.0
            let tiltXDeg = tiltX * spec.tiltMaxDegrees
            let tiltYDeg = tiltY * spec.tiltMaxDegrees
            if hypot(tiltXDeg, tiltYDeg) >= 2.0 {
                lastGhostPenTiltXDeg = tiltXDeg
                lastGhostPenTiltYDeg = tiltYDeg
            }
            lastGhostPenIsEraser = (sample.toolKind == .eraser && !isEraserDisabled)

            let gpInput = GhostPenLiveInput(
                inProximity: true,
                screenPointQuartz: screenPt,
                hasScreenPoint: true,
                tiltXDegrees: tiltXDeg,
                tiltYDegrees: tiltYDeg,
                rotationDegrees: sample.rotation,
                pressure: curvedP,
                hoverNormalized: hoverNorm,
                isTipDown: isTipPressed,
                isEraser: lastGhostPenIsEraser,
                isLeftHanded: penCfg.leftHanded,
                hardwareSupportsTilt: spec.supportsTilt,
                hardwareSupportsHover: spec.supportsHoverDistance,
                toolSupportsTilt: StylusToolKind.toolSupportsTilt(sample.toolID),
                lastSampleUptime: now
            )
            ghostPenOverlay.updateFromHID(input: gpInput, useFixedAngle: gpUseFixed)

            // Throttle UI telemetry updates to ~30Hz
            if now - lastUITelemetryPush >= 0.033 {
                lastUITelemetryPush = now
                let hz = currentPacketRateHz
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.telemetry.penInProximity = true
                    self.telemetry.toolKind = sample.toolKind
                    self.telemetry.toolID = sample.toolID
                    self.telemetry.penNormalizedX = normX
                    self.telemetry.penNormalizedY = normY
                    self.telemetry.rawPressure = sample.pressure
                    self.telemetry.curvedPressure = curvedP
                    self.telemetry.tiltX = tiltX
                    self.telemetry.tiltY = tiltY
                    self.telemetry.rotation = sample.rotation
                    self.telemetry.distance = sample.distance
                    self.telemetry.lowerButtonPressed = sample.lowerButton
                    self.telemetry.upperButtonPressed = sample.upperButton
                    self.telemetry.packetRateHz = hz
                    self.telemetry.ghostPenTiltStatus = gpTiltStatus
                    self.telemetry.ghostPenHoverDetected = gpHoverDetected
                    self.telemetry.ghostPenUsingFixedAngleFallback = gpUseFixed
                }
            }
        }
    }

    private func handleStylusBarrelButton(
        _ action: DriverAction,
        pressed: Bool,
        at point: CGPoint,
        sample: PenSample,
        tiltX: Double,
        tiltY: Double
    ) {
        if case .mouse(let btn) = action {
            if btn == .doubleLeft {
                if pressed {
                    injector.postMouseButton(.doubleLeft, pressed: true, at: point)
                }
                return
            }
            if pressed {
                activeButtonMouseOverride = btn
            } else if activeButtonMouseOverride == btn {
                activeButtonMouseOverride = nil
            }
            let type: CGEventType
            let cgBtn: CGMouseButton
            switch btn {
            case .left:
                type = pressed ? .leftMouseDown : .leftMouseUp
                cgBtn = .left
            case .right:
                type = pressed ? .rightMouseDown : .rightMouseUp
                cgBtn = .right
            case .middle:
                type = pressed ? .otherMouseDown : .otherMouseUp
                cgBtn = .center
            case .doubleLeft:
                return
            }
            injector.postPenMouseEvent(
                type: type,
                button: cgBtn,
                at: point,
                sample: sample,
                pressure: 0,
                tiltX: tiltX,
                tiltY: tiltY,
                buttonMask: pressed ? 2 : 0
            )
        } else {
            executeAction(action, pressed: pressed)
        }
    }

    // MARK: - Pad (ExpressKeys & Touch Ring) Processing

    private func handlePadReport(_ report: [UInt8], now: TimeInterval) {
        let profile = currentProfile()
        let spec = currentSpec()
        let padCfg = profile.pad
        let activeRingIndex = max(0, min(padCfg.ringModes.count - 1, padCfg.activeRingModeIndex))
        let ringMode = padCfg.ringModes[activeRingIndex]

        let events = report.withUnsafeBufferPointer { buf in
            padParser.parse(
                buf,
                expressKeyCount: spec.expressKeyCount,
                stepTicks: ringMode.stepTicks,
                leftHanded: profile.pen.leftHanded
            )
        }

        for ev in events {
            switch ev {
            case .expressKeyChanged(let index, let pressed):
                capacitiveKeyQueue.async { [weak self] in
                    guard let self else { return }
                    let currentPad = self.currentProfile().pad
                    let currentSpec = self.currentSpec()
                    var nextPhysical = self.capacitiveKeyCoordinator.physicalMask
                    let bit = UInt8(1 << index)
                    if pressed {
                        nextPhysical |= bit
                    } else {
                        nextPhysical &= ~bit
                    }
                    self.capacitivePendingWorkItems.removeValue(forKey: index)?.cancel()
                    let transitions = self.capacitiveKeyCoordinator.updatePhysical(
                        mask: nextPhysical,
                        keyCount: currentSpec.expressKeyCount,
                        capacitiveEnabled: currentPad.capacitiveTouchToPress,
                        hardwareSupported: currentSpec.hasCapacitiveExpressKeys
                    )
                    self.applyExpressKeyTransitions(transitions, padCfg: currentPad)
                }

            case .capacitiveHoverChanged(let mask):
                if spec.hasCapacitiveExpressKeys && padCfg.capacitiveTouchToPress {
                    let delayMs = padCfg.capacitiveTouchDelayMs
                    let keyCount = spec.expressKeyCount
                    capacitiveKeyQueue.async { [weak self] in
                        guard let self else { return }
                        let currentPad = self.currentProfile().pad
                        let currentSpec = self.currentSpec()
                        let result = self.capacitiveKeyCoordinator.updateCapacitiveTouch(
                            mask: mask,
                            keyCount: keyCount,
                            enabled: currentPad.capacitiveTouchToPress,
                            hardwareSupported: currentSpec.hasCapacitiveExpressKeys,
                            delayMs: delayMs,
                            now: now
                        )
                        self.applyExpressKeyTransitions(result.transitions, padCfg: currentPad)

                        // Cancel timers for keys no longer touched
                        for (idx, item) in self.capacitivePendingWorkItems {
                            if (mask & UInt8(1 << idx)) == 0 {
                                item.cancel()
                                self.capacitivePendingWorkItems.removeValue(forKey: idx)
                            }
                        }

                        // Schedule debounce activation timers for newly touched keys
                        for idx in result.newlyPendingIndices {
                            self.capacitivePendingWorkItems[idx]?.cancel()
                            let work = DispatchWorkItem { [weak self] in
                                guard let self else { return }
                                self.capacitivePendingWorkItems.removeValue(forKey: idx)
                                let latestPad = self.currentProfile().pad
                                let latestSpec = self.currentSpec()
                                let ready = self.capacitiveKeyCoordinator.evaluatePending(
                                    keyCount: latestSpec.expressKeyCount,
                                    enabled: latestPad.capacitiveTouchToPress,
                                    hardwareSupported: latestSpec.hasCapacitiveExpressKeys,
                                    delayMs: latestPad.capacitiveTouchDelayMs,
                                    now: ProcessInfo.processInfo.systemUptime
                                )
                                self.applyExpressKeyTransitions(ready, padCfg: latestPad)
                            }
                            self.capacitivePendingWorkItems[idx] = work
                            self.capacitiveKeyQueue.asyncAfter(
                                deadline: .now() + .milliseconds(max(1, delayMs)),
                                execute: work
                            )
                        }
                    }
                }
                if padCfg.capacitiveHUDEnabled {
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if mask != 0 {
                            let labels = self.currentProfile().pad.expressKeys.map { $0.shortHUDLabel(l10n: L10n.shared) }
                            self.hudDelegate?.showExpressKeysHUD(
                                labels: labels,
                                touchedMask: mask,
                                pressedMask: self.telemetry.expressKeysPressedMask
                            )
                        } else {
                            self.hudDelegate?.hideExpressKeysHUD()
                        }
                    }
                }

            case .ringButtonChanged(let pressed):
                if pressed {
                    Task { @MainActor [weak self] in
                        self?.cycleRingMode()
                    }
                }

            case .ringStep(let clockwise, let steps):
                let action = clockwise ? ringMode.clockwise : ringMode.counterClockwise
                for _ in 0..<steps {
                    triggerDiscreteAction(action)
                }

            case .stateUpdated(let state):
                if state != lastPadState {
                    lastPadState = state
                    capacitiveKeyQueue.async { [weak self] in
                        guard let self else { return }
                        let effectiveMask = self.capacitiveKeyCoordinator.effectiveMask | state.expressKeysPressedMask
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.telemetry.expressKeysPressedMask = effectiveMask
                            self.telemetry.expressKeysTouchedMask = state.expressKeysTouchedMask
                            self.telemetry.ringButtonPressed = state.ringButtonPressed
                            self.telemetry.ringTouching = state.ringTouching
                            self.telemetry.ringPosition = state.ringPosition
                        }
                    }
                }
            }
        }
    }

    // MARK: - ExpressKey Execution & Capacitive Lifecycle

    private func applyExpressKeyTransitions(_ transitions: [(index: Int, pressed: Bool)], padCfg: PadSettings) {
        guard !transitions.isEmpty else { return }
        for (index, pressed) in transitions {
            if pressed {
                if index < padCfg.expressKeys.count {
                    let action = padCfg.expressKeys[index]
                    activeExpressActions[index] = action
                    executeAction(action, pressed: true)
                }
            } else {
                if let heldAction = activeExpressActions.removeValue(forKey: index) {
                    executeAction(heldAction, pressed: false)
                }
            }
        }
        let effectiveMask = capacitiveKeyCoordinator.effectiveMask
        Task { @MainActor [weak self] in
            self?.telemetry.expressKeysPressedMask = effectiveMask
        }
    }

    private func reconcileCapacitiveKeyToggle(profile: AppProfile) {
        let spec = currentSpec()
        capacitiveKeyQueue.async { [weak self] in
            guard let self else { return }
            if !profile.pad.capacitiveTouchToPress || !spec.hasCapacitiveExpressKeys {
                for item in self.capacitivePendingWorkItems.values { item.cancel() }
                self.capacitivePendingWorkItems.removeAll()
            }
            let transitions = self.capacitiveKeyCoordinator.setCapacitiveEnabled(
                profile.pad.capacitiveTouchToPress,
                hardwareSupported: spec.hasCapacitiveExpressKeys,
                keyCount: spec.expressKeyCount
            )
            self.applyExpressKeyTransitions(transitions, padCfg: profile.pad)
        }
    }

    private func resetCapacitiveKeys() {
        let spec = currentSpec()
        let pad = currentProfile().pad
        capacitiveKeyQueue.async { [weak self] in
            guard let self else { return }
            for item in self.capacitivePendingWorkItems.values { item.cancel() }
            self.capacitivePendingWorkItems.removeAll()
            let releases = self.capacitiveKeyCoordinator.reset(keyCount: spec.expressKeyCount)
            self.applyExpressKeyTransitions(releases, padCfg: pad)
        }
    }

    // MARK: - Action Execution

    private func executeAction(_ action: DriverAction, pressed: Bool) {
        switch action {
        case .none:
            break
        case .mouse(let btn):
            injector.postMouseButton(btn, pressed: pressed)
        case .keyCombo(let keyCode, let mods):
            injector.postKeyCombo(keyCode: keyCode, modifiers: mods, keyDown: pressed)
        case .modifierHold(let mods):
            injector.setSyntheticModifier(mods, pressed: pressed)
        case .scrollZoom(let sz):
            if pressed {
                triggerScrollZoom(sz)
            }
        case .special(let sp):
            handleSpecialAction(sp, pressed: pressed)
        }
    }

    private func triggerDiscreteAction(_ action: DriverAction) {
        switch action {
        case .none:
            break
        case .mouse(let btn):
            injector.postSimpleClick(btn)
        case .keyCombo(let keyCode, let mods):
            injector.tapKeyCombo(keyCode: keyCode, modifiers: mods)
        case .modifierHold(let mods):
            injector.setSyntheticModifier(mods, pressed: true)
            injector.setSyntheticModifier(mods, pressed: false)
        case .scrollZoom(let sz):
            triggerScrollZoom(sz)
        case .special(let sp):
            handleSpecialAction(sp, pressed: true)
        }
    }

    private func triggerScrollZoom(_ sz: ScrollZoomAction) {
        switch sz {
        case .scrollUp:
            injector.postLineScroll(linesY: 2)
        case .scrollDown:
            injector.postLineScroll(linesY: -2)
        case .zoomIn:
            injector.tapKeyCombo(keyCode: UInt16(kVK_ANSI_Equal), modifiers: [.command])
        case .zoomOut:
            injector.tapKeyCombo(keyCode: UInt16(kVK_ANSI_Minus), modifiers: [.command])
        }
    }

    private func handleSpecialAction(_ sp: DriverSpecialAction, pressed: Bool) {
        switch sp {
        case .toggleTouch:
            if pressed {
                Task { @MainActor [weak self] in
                    self?.toggleTouchEnabled()
                }
            }
        case .toggleGhostPen:
            if pressed {
                Task { @MainActor [weak self] in
                    self?.toggleGhostPenEnabled()
                }
            }
        case .precisionMode:
            precisionModeHeld = pressed
            if pressed {
                mapper.beginPrecisionMode(currentScreenPoint: lastScreenPoint, currentNormalized: lastNormalizedPoint)
                Task { @MainActor [weak self] in
                    self?.telemetry.precisionModeActive = true
                    self?.hudDelegate?.showToast(title: L10n.shared.t("pad.hud_precision_on"))
                }
            } else {
                mapper.endPrecisionMode()
                Task { @MainActor [weak self] in
                    self?.telemetry.precisionModeActive = false
                }
            }
        case .displayToggle:
            if pressed {
                Task { @MainActor [weak self] in
                    self?.cycleDisplayTarget()
                }
            }
        case .showHUD:
            Task { @MainActor [weak self] in
                guard let self else { return }
                if pressed {
                    let count = self.telemetry.connectedSpec.expressKeyCount
                    let labels = self.currentProfile().pad.expressKeys.prefix(count).map { $0.shortHUDLabel(l10n: L10n.shared) }
                    let allMask: UInt8 = count >= 8 ? 0xFF : UInt8((1 << count) - 1)
                    self.hudDelegate?.showExpressKeysHUD(
                        labels: labels,
                        touchedMask: allMask,
                        pressedMask: self.telemetry.expressKeysPressedMask
                    )
                } else {
                    self.hudDelegate?.hideExpressKeysHUD()
                }
            }
        case .radialMenu:
            if pressed {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let slices = self.currentProfile().pad.radialMenu
                    self.hudDelegate?.toggleRadialMenu(slices: slices) { [weak self] chosen in
                        self?.performDiscreteActionFromUI(chosen)
                    }
                }
            }
        case .missionControl, .appExpose, .spaceLeft, .spaceRight:
            if pressed {
                injector.triggerSystemGestureAction(sp)
            }
        }
    }

    // MARK: - GestureActionSink

    public func gestureMoveCursor(dx: Double, dy: Double, draggingLeft: Bool) {
        injector.postRelativeMouseMove(dx: dx, dy: dy, draggingLeft: draggingLeft)
    }

    public func gestureMouseButton(_ button: MouseButtonAction, pressed: Bool) {
        injector.postMouseButton(button, pressed: pressed)
    }

    public func gestureClick(_ button: MouseButtonAction, clickCount: Int64) {
        injector.postSimpleClick(button, clickCount: clickCount)
    }

    public func gestureScroll(dx: Double, dy: Double, phase: GesturePhase, momentumPhase: GesturePhase) {
        injector.postSmoothScroll(dx: dx, dy: dy, phase: phase, momentumPhase: momentumPhase)
    }

    public func gestureMagnify(delta: Double, phase: GesturePhase, mode: PinchZoomMode) {
        switch mode {
        case .nativeMagnify:
            injector.postMagnifyGesture(delta: delta, phase: phase)
        case .ctrlScroll:
            if phase == .changed {
                injector.postSmoothScroll(dx: 0, dy: delta * 180.0, phase: .changed, extraModifiers: .maskControl)
            }
        case .optionScroll:
            if phase == .changed {
                injector.postSmoothScroll(dx: 0, dy: delta * 180.0, phase: .changed, extraModifiers: .maskAlternate)
            }
        case .cmdPlusMinus:
            if phase == .changed {
                if delta > 0 {
                    injector.tapKeyCombo(keyCode: UInt16(kVK_ANSI_Equal), modifiers: [.command])
                } else if delta < 0 {
                    injector.tapKeyCombo(keyCode: UInt16(kVK_ANSI_Minus), modifiers: [.command])
                }
            }
        case .disabled:
            break
        }
    }

    public func gestureRotate(degreesDelta: Double, phase: GesturePhase) {
        injector.postRotateGesture(degreesDelta: degreesDelta, phase: phase)
    }

    public func gestureTriggerAction(_ action: DriverAction) {
        triggerDiscreteAction(action)
    }

    private func currentSpec() -> TabletSpec {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeSpec
    }
}
