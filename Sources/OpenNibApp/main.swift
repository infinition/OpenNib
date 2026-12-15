import AppKit
import SwiftUI
import Foundation
import OpenNibCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: DriverController!
    private var hudManager: HUDOverlayManager!
    private var menuBarManager: MenuBarManager!

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let idx = CommandLine.arguments.firstIndex(of: "--render-screenshots"),
           idx + 1 < CommandLine.arguments.count {
            let outDir = URL(fileURLWithPath: CommandLine.arguments[idx + 1], isDirectory: true)
            renderScreenshots(to: outDir)
            NSApp.terminate(nil)
            return
        }

        NSApp.setActivationPolicy(.accessory)

        controller = DriverController()
        hudManager = HUDOverlayManager()
        controller.hudDelegate = hudManager
        menuBarManager = MenuBarManager(controller: controller)
        controller.start()

        let openWindowOnLaunch = CommandLine.arguments.contains("--open-ui") || !EventInjector.isAccessibilityTrusted(prompt: false)
        if openWindowOnLaunch {
            menuBarManager.openControlCenter()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private func renderScreenshots(to outDir: URL) {
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        NSApp.appearance = NSAppearance(named: .darkAqua)

        let ctrl = DriverController()
        L10n.shared.setLanguage(.en)
        ctrl.telemetry.isConnected = true
        ctrl.telemetry.connectedSpec = .intuosProSmall
        ctrl.telemetry.transport = .wireless
        ctrl.telemetry.batteryPercent = 82
        ctrl.telemetry.isCharging = false
        ctrl.telemetry.accessibilityGranted = true
        ctrl.telemetry.penInProximity = true
        ctrl.telemetry.toolKind = .pen
        ctrl.telemetry.penNormalizedX = 0.62
        ctrl.telemetry.penNormalizedY = 0.44
        ctrl.telemetry.rawPressure = 1380
        ctrl.telemetry.curvedPressure = 0.67
        ctrl.telemetry.tiltX = 0.28
        ctrl.telemetry.tiltY = -0.35
        ctrl.telemetry.ghostPenTiltStatus = .active
        ctrl.telemetry.ghostPenHoverDetected = true
        ctrl.telemetry.packetRateHz = 200
        ctrl.telemetry.expressKeysTouchedMask = 0x01
        ctrl.telemetry.ringTouching = true
        ctrl.telemetry.ringPosition = 18
        ctrl.telemetry.activeTouchPoints = [
            LiveTouchPoint(id: 2, normalizedX: 0.28, normalizedY: 0.68, width: 10, height: 10),
            LiveTouchPoint(id: 3, normalizedX: 0.37, normalizedY: 0.62, width: 10, height: 10)
        ]

        let captures: [(String, ControlTab)] = [
            ("overview.png", .overview),
            ("stylus.png", .pen),
            ("ghost_pen.png", .ghostPen),
            ("keys_ring.png", .pad)
        ]

        for (filename, tab) in captures {
            let root = ControlCenterView(controller: ctrl, initialTab: tab)
                .frame(width: 920, height: 680)
                .background(Color(red: 0.12, green: 0.12, blue: 0.14))
                .environment(\.colorScheme, .dark)
            let hosting = NSHostingView(rootView: root)
            hosting.frame = NSRect(x: 0, y: 0, width: 920, height: 680)
            hosting.wantsLayer = true

            let win = NSWindow(
                contentRect: NSRect(x: -2000, y: -2000, width: 920, height: 680),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            win.title = "OpenNib"
            win.appearance = NSAppearance(named: .darkAqua)
            win.backgroundColor = NSColor(red: 0.12, green: 0.12, blue: 0.14, alpha: 1.0)
            win.contentView = hosting
            win.orderFront(nil)

            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            hosting.layoutSubtreeIfNeeded()

            let scale: CGFloat = 2.0
            let pw = Int(hosting.bounds.width * scale)
            let ph = Int(hosting.bounds.height * scale)
            if let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pw,
                pixelsHigh: ph,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) {
                rep.size = hosting.bounds.size
                NSGraphicsContext.saveGraphicsState()
                if let gctx = NSGraphicsContext(bitmapImageRep: rep) {
                    NSGraphicsContext.current = gctx
                    NSColor(red: 0.12, green: 0.12, blue: 0.14, alpha: 1.0).setFill()
                    hosting.bounds.fill()
                    hosting.displayIgnoringOpacity(hosting.bounds, in: gctx)
                }
                NSGraphicsContext.restoreGraphicsState()
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: outDir.appendingPathComponent(filename))
                }
            }
            win.orderOut(nil)
        }
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
