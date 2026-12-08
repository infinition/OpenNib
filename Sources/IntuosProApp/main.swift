import AppKit
import Foundation
import IntuosProCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: DriverController!
    private var hudManager: HUDOverlayManager!
    private var menuBarManager: MenuBarManager!

    func applicationDidFinishLaunching(_ notification: Notification) {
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
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
