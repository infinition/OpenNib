import AppKit
import SwiftUI
import Combine

@MainActor
public final class MenuBarManager: NSObject, NSMenuDelegate {
    private let controller: DriverController
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var cancellables: Set<AnyCancellable> = []

    public init(controller: DriverController) {
        self.controller = controller
        super.init()
        setupStatusItem()
        observeState()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "pencil.and.outline", accessibilityDescription: L10n.shared.t("app.name"))
            button.image?.isTemplate = true
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    private func observeState() {
        controller.telemetry.$isConnected
            .receive(on: DispatchQueue.main)
            .sink { [weak self] connected in
                guard let btn = self?.statusItem?.button else { return }
                let symbol = connected ? "pencil.tip.crop.circle.fill" : "pencil.slash"
                btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: L10n.shared.t("app.name"))
                btn.image?.isTemplate = true
            }
            .store(in: &cancellables)
    }

    public func openControlCenter() {
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = ControlCenterView(controller: controller)
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = L10n.shared.t("app.name")
        win.contentViewController = hosting
        win.center()
        win.isReleasedWhenClosed = false
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow = win
    }

    // MARK: - NSMenuDelegate

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let l10n = L10n.shared
        let telemetry = controller.telemetry
        let profile = controller.currentProfile()

        // Status header
        let statusText = telemetry.isConnected
            ? l10n.t("menu.status.connected", ["model": telemetry.connectedSpec.modelName])
            : l10n.t("menu.status.disconnected")
        let statusMenuItem = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        if let pct = telemetry.batteryPercent {
            let batKey = telemetry.isCharging ? "overview.battery.charging" : "overview.battery.value"
            let batText = "\(l10n.t("overview.battery")): \(l10n.t(batKey, ["percent": "\(pct)"]))"
            let batItem = NSMenuItem(title: batText, action: nil, keyEquivalent: "")
            batItem.isEnabled = false
            menu.addItem(batItem)
        }

        let profileText = l10n.t("menu.profile", ["profile": profile.displayName(l10n: l10n)])
        let profileMenuItem = NSMenuItem(title: profileText, action: nil, keyEquivalent: "")
        profileMenuItem.isEnabled = false
        menu.addItem(profileMenuItem)

        let ringIdx = max(0, min(profile.pad.ringModes.count - 1, profile.pad.activeRingModeIndex))
        let ringName = profile.pad.ringModes[ringIdx].displayName(l10n: l10n)
        let ringItem = NSMenuItem(title: l10n.t("menu.ring_mode", ["mode": ringName]), action: #selector(handleCycleRing), keyEquivalent: "")
        ringItem.target = self
        menu.addItem(ringItem)

        menu.addItem(.separator())

        // Touch toggle
        let touchItem = NSMenuItem(title: l10n.t("menu.touch_enabled"), action: #selector(handleToggleTouch), keyEquivalent: "")
        touchItem.target = self
        touchItem.state = profile.touch.enabled ? .on : .off
        menu.addItem(touchItem)

        // Capacitive ExpressKeys touch-to-press toggle (compatible tablets only)
        if telemetry.connectedSpec.hasCapacitiveExpressKeys {
            let capPressItem = NSMenuItem(title: l10n.t("menu.capacitive_touch_to_press"), action: #selector(handleToggleCapacitiveTouchToPress), keyEquivalent: "")
            capPressItem.target = self
            capPressItem.state = profile.pad.capacitiveTouchToPress ? .on : .off
            menu.addItem(capPressItem)
        }

        // Ghost Pen overlay toggle
        let ghostPenCfg = controller.currentConfig().ghostPen
        let ghostPenItem = NSMenuItem(title: l10n.t("menu.ghost_pen_enabled"), action: #selector(handleToggleGhostPen), keyEquivalent: "")
        ghostPenItem.target = self
        ghostPenItem.state = ghostPenCfg.enabled ? .on : .off
        menu.addItem(ghostPenItem)

        // Apple Pencil (Sidecar) & system tablets toggle
        let applePencilItem = NSMenuItem(title: l10n.t("menu.apple_pencil_sidecar_enabled"), action: #selector(handleToggleSystemTablets), keyEquivalent: "")
        applePencilItem.target = self
        applePencilItem.state = (ghostPenCfg.enabled && ghostPenCfg.followSystemTablets) ? .on : .off
        menu.addItem(applePencilItem)

        // Accessibility warning if needed
        if !EventInjector.isAccessibilityTrusted(prompt: false) {
            let permItem = NSMenuItem(title: l10n.t("menu.permissions"), action: #selector(handleOpenAccessibility), keyEquivalent: "")
            permItem.target = self
            menu.addItem(permItem)
        }

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: l10n.t("menu.open_settings"), action: #selector(handleOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let resetItem = NSMenuItem(title: l10n.t("menu.reconnect"), action: #selector(handleReconnect), keyEquivalent: "r")
        resetItem.target = self
        menu.addItem(resetItem)

        let loginItem = NSMenuItem(title: l10n.t("menu.launch_at_login"), action: #selector(handleToggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = LaunchAgentHelper.isInstalled() ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: l10n.t("menu.quit"), action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func handleOpenSettings() {
        openControlCenter()
    }

    @objc private func handleToggleTouch() {
        controller.toggleTouchEnabled()
    }

    @objc private func handleToggleGhostPen() {
        controller.toggleGhostPenEnabled()
    }

    @objc private func handleToggleSystemTablets() {
        controller.toggleSystemTabletsEnabled()
    }

    @objc private func handleToggleCapacitiveTouchToPress() {
        controller.toggleCapacitiveTouchToPress()
    }

    @objc private func handleCycleRing() {
        controller.cycleRingMode()
    }

    @objc private func handleReconnect() {
        controller.resetUSBConnection()
    }

    @objc private func handleOpenAccessibility() {
        controller.refreshPermissions(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func handleToggleLaunchAtLogin() {
        if LaunchAgentHelper.isInstalled() {
            LaunchAgentHelper.uninstall()
        } else {
            LaunchAgentHelper.install()
        }
    }

    @objc private func handleQuit() {
        controller.stop()
        NSApp.terminate(nil)
    }
}

public enum LaunchAgentHelper {
    private static let label = "com.infinition.OpenNib"

    private static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    public static func isInstalled() -> Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    public static func install() {
        let execPath = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let dict: [String: Any] = [
            "Label": label,
            "ProgramArguments": [execPath],
            "RunAtLoad": true,
            "KeepAlive": false
        ]
        try? FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) {
            try? data.write(to: plistURL, options: .atomic)
        }
    }

    public static func uninstall() {
        try? FileManager.default.removeItem(at: plistURL)
    }
}
