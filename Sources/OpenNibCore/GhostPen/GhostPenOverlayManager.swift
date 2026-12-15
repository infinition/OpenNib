// Adapted from Ghost Pen by Ireh Choi (https://github.com/iretional/ghost-pen), MIT License.

import Foundation
import AppKit
import CoreGraphics

/// Click-through, non-activating AppKit view that renders the virtual pen via CoreGraphics.
@MainActor
final class GhostPenCanvasView: NSView {
    struct RenderParams: Equatable {
        var tiltX: Double = 0.0
        var tiltY: Double = 0.0
        var rotation: Double = 0.0
        var pressure: Double = 0.0
        var lift: Double = 0.0
        var isEraser: Bool = false
        var useFixedAngle: Bool = false
        var isLeftHanded: Bool = false
        var settings: GhostPenSettings = GhostPenSettings()
    }

    var params = RenderParams()

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        let scale = max(0.3, min(4.0, params.settings.scale))
        let len = GhostPenPainter.basePenLength * scale
        GhostPenPainter.paint(
            in: ctx,
            cx: bounds.midX,
            cy: bounds.midY,
            tiltXDegrees: params.tiltX,
            tiltYDegrees: params.tiltY,
            rotationDegrees: params.rotation,
            pressure: params.pressure,
            lift: params.lift,
            isEraser: params.isEraser,
            settings: params.settings,
            useFixedAngle: params.useFixedAngle,
            isLeftHanded: params.isLeftHanded,
            scale: scale,
            length: len
        )
    }
}

/// Manages the floating click-through Ghost Pen NSPanel on macOS.
/// Zero timers or windows are allocated when disabled; the render timer automatically pauses when idle.
public final class GhostPenOverlayManager: @unchecked Sendable {
    private let lock = NSLock()
    private var sharedInput = GhostPenLiveInput()
    private var sharedSettings = GhostPenSettings()
    private var sharedUseFixedAngle: Bool = false
    private var loopRunning: Bool = false
    private var wakeQueued: Bool = false

    // Main-actor owned state
    private var panel: NSPanel?
    private var canvasView: GhostPenCanvasView?
    private var renderTimer: Timer?
    private let motion = GhostPenMotion()
    private var predictor = GhostPenCursorPredictor()
    private var isShown: Bool = false
    private var currentSide: CGFloat = 0
    private var dirty: Bool = true
    private var frameCounter: Int = 0
    private var lastDrawnTiltX: Double = 0
    private var lastDrawnTiltY: Double = 0
    private var lastDrawnRotation: Double = 0
    private var lastDrawnPressure: Double = 0
    private var lastDrawnLift: Double = 0
    private var lastDrawnEraser: Bool = false
    private var lastDrawnFixedAngle: Bool = false
    private var lastDrawnLeftHanded: Bool = false
    private var lastDrawnSettings = GhostPenSettings()

    public init() {}

    /// Updates overlay settings from the main thread. Starts or stops the overlay immediately.
    @MainActor
    public func applySettings(_ settings: GhostPenSettings) {
        lock.lock()
        let wasEnabled = sharedSettings.enabled
        sharedSettings = settings
        lock.unlock()

        dirty = true

        if !settings.enabled {
            stopAndHideOnMain()
            return
        }

        if !wasEnabled {
            motion.reset()
            predictor.reset()
        }

        if settings.alwaysShow || isShown {
            ensureRenderLoopRunningOnMain()
        } else {
            // Check if the pen is currently live so enabling while hovering shows immediately.
            lock.lock()
            let isLive = sharedInput.inProximity
            lock.unlock()
            if isLive {
                ensureRenderLoopRunningOnMain()
            }
        }
    }

    /// Thread-safe ingestion called from DriverController's real-time HID thread.
    /// Does zero work when Ghost Pen is disabled.
    public func updateFromHID(input: GhostPenLiveInput, useFixedAngle: Bool) {
        lock.lock()
        let enabled = sharedSettings.enabled
        guard enabled else {
            lock.unlock()
            return
        }
        sharedInput = input
        sharedUseFixedAngle = useFixedAngle
        let needsWake = !loopRunning && !wakeQueued && (input.inProximity || sharedSettings.alwaysShow)
        if needsWake {
            wakeQueued = true
        }
        lock.unlock()

        if needsWake {
            DispatchQueue.main.async { [weak self] in
                self?.handleWakeOnMain()
            }
        }
    }

    /// Cleanly hides the overlay and releases timer resources (e.g., on app termination or disconnect).
    @MainActor
    public func stop() {
        stopAndHideOnMain()
    }

    // MARK: - Main Thread Overlay Lifecycle

    @MainActor
    private func handleWakeOnMain() {
        lock.lock()
        wakeQueued = false
        let enabled = sharedSettings.enabled
        lock.unlock()

        guard enabled else {
            stopAndHideOnMain()
            return
        }
        ensureRenderLoopRunningOnMain()
    }

    @MainActor
    private func ensureRenderLoopRunningOnMain() {
        lock.lock()
        let alreadyRunning = loopRunning
        if !alreadyRunning {
            loopRunning = true
        }
        lock.unlock()

        guard !alreadyRunning else { return }

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tickOnMain()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        renderTimer = timer
        tickOnMain()
    }

    @MainActor
    private func stopAndHideOnMain() {
        renderTimer?.invalidate()
        renderTimer = nil

        lock.lock()
        loopRunning = false
        wakeQueued = false
        lock.unlock()

        if isShown {
            panel?.orderOut(nil)
            isShown = false
        }
        motion.reset()
        predictor.reset()
    }

    @MainActor
    private func ensurePanelOnMain(side: CGFloat) -> (NSPanel, GhostPenCanvasView) {
        if let existingPanel = panel, let existingView = canvasView {
            if abs(currentSide - side) > 0.5 {
                currentSide = side
                existingPanel.setContentSize(NSSize(width: side, height: side))
                existingView.frame = NSRect(x: 0, y: 0, width: side, height: side)
                dirty = true
            }
            return (existingPanel, existingView)
        }

        let rect = NSRect(x: 0, y: 0, width: side, height: side)
        let newPanel = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.title = "OpenNib Ghost Pen"
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.ignoresMouseEvents = true
        newPanel.level = .screenSaver
        newPanel.hidesOnDeactivate = false
        newPanel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

        let view = GhostPenCanvasView(frame: rect)
        newPanel.contentView = view

        panel = newPanel
        canvasView = view
        currentSide = side
        dirty = true
        return (newPanel, view)
    }

    @MainActor
    private func tickOnMain() {
        lock.lock()
        let input = sharedInput
        let settings = sharedSettings
        let useFixedAngle = sharedUseFixedAngle
        lock.unlock()

        guard settings.enabled else {
            stopAndHideOnMain()
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let visible = motion.step(input: input, settings: settings, now: now)
        if !visible {
            if isShown {
                panel?.orderOut(nil)
                isShown = false
            }
            // Pause render timer when pen is out of range and fade-out finished -> 0% idle CPU.
            if !settings.alwaysShow {
                renderTimer?.invalidate()
                renderTimer = nil
                lock.lock()
                loopRunning = false
                lock.unlock()
            }
            return
        }

        let side = GhostPenPainter.requiredOverlaySide(settings: settings)
        let (overlayPanel, view) = ensurePanelOnMain(side: side)

        // Position overlay tip at the exact cursor location in Cocoa global coordinates.
        let isLive = input.inProximity && (now - input.lastSampleUptime) < GhostPenMotion.signalTimeoutSeconds
        let rawCocoaPoint: CGPoint
        if isLive && input.hasScreenPoint {
            let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
            rawCocoaPoint = CGPoint(x: input.screenPointQuartz.x, y: primaryHeight - input.screenPointQuartz.y)
        } else {
            rawCocoaPoint = NSEvent.mouseLocation
        }

        let predicted = predictor.predict(point: rawCocoaPoint, predictionMs: settings.predictionMs, now: now)
        let origin = NSPoint(
            x: (predicted.x - side * 0.5).rounded(),
            y: (predicted.y - side * 0.5).rounded()
        )
        overlayPanel.setFrameOrigin(origin)

        let effectiveAlpha = CGFloat(motion.alpha * max(0.0, min(1.0, settings.opacity)))
        overlayPanel.alphaValue = effectiveAlpha

        if !isShown {
            overlayPanel.orderFrontRegardless()
            isShown = true
        } else {
            frameCounter &+= 1
            if frameCounter % 120 == 0 {
                overlayPanel.level = .screenSaver
            }
        }

        let tiltChanged = !useFixedAngle && (abs(motion.tiltX - lastDrawnTiltX) > 0.02 || abs(motion.tiltY - lastDrawnTiltY) > 0.02)
        let rotationChanged = abs(motion.rotation - lastDrawnRotation) > 0.5
        let needsRedraw = dirty
            || tiltChanged
            || rotationChanged
            || abs(motion.pressure - lastDrawnPressure) > 0.002
            || abs(motion.lift - lastDrawnLift) > 0.1
            || input.isEraser != lastDrawnEraser
            || useFixedAngle != lastDrawnFixedAngle
            || input.isLeftHanded != lastDrawnLeftHanded
            || settings != lastDrawnSettings

        if needsRedraw {
            dirty = false
            lastDrawnTiltX = motion.tiltX
            lastDrawnTiltY = motion.tiltY
            lastDrawnRotation = motion.rotation
            lastDrawnPressure = motion.pressure
            lastDrawnLift = motion.lift
            lastDrawnEraser = input.isEraser
            lastDrawnFixedAngle = useFixedAngle
            lastDrawnLeftHanded = input.isLeftHanded
            lastDrawnSettings = settings

            view.params = GhostPenCanvasView.RenderParams(
                tiltX: motion.tiltX,
                tiltY: motion.tiltY,
                rotation: motion.rotation,
                pressure: motion.pressure,
                lift: motion.lift,
                isEraser: input.isEraser,
                useFixedAngle: useFixedAngle,
                isLeftHanded: input.isLeftHanded,
                settings: settings
            )
            view.needsDisplay = true
        }
    }
}
