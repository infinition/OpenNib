import SwiftUI
import AppKit

/// Non-activating translucent macOS HUD overlays for ExpressKey capacitive hover preview and Touch Ring mode toasts.
@MainActor
public final class HUDOverlayManager: HUDNotificationDelegate {
    private var expressPanel: NSPanel?
    private var toastPanel: NSPanel?
    private var toastDismissWorkItem: DispatchWorkItem?

    public init() {}

    public func showExpressKeysHUD(labels: [String], touchedMask: UInt8, pressedMask: UInt8) {
        let view = ExpressKeysHUDView(labels: labels, touchedMask: touchedMask, pressedMask: pressedMask)
        let hosting = NSHostingView(rootView: view)
        let panel = ensureExpressPanel()
        panel.contentView = hosting

        let size = NSSize(width: 210, height: 248)
        panel.setContentSize(size)

        if let screen = NSScreen.main {
            let x = screen.visibleFrame.minX + 24
            let y = screen.visibleFrame.midY - size.height / 2.0
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        panel.orderFrontRegardless()
    }

    public func hideExpressKeysHUD() {
        expressPanel?.orderOut(nil)
    }

    public func showToast(title: String) {
        toastDismissWorkItem?.cancel()
        let view = ToastHUDView(title: title)
        let hosting = NSHostingView(rootView: view)
        let panel = ensureToastPanel()
        panel.contentView = hosting

        let fitting = hosting.fittingSize
        let size = NSSize(width: max(200, fitting.width + 28), height: max(40, fitting.height + 16))
        panel.setContentSize(size)

        if let screen = NSScreen.main {
            let x = screen.visibleFrame.midX - size.width / 2.0
            let y = screen.visibleFrame.minY + 90
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        panel.orderFrontRegardless()

        let work = DispatchWorkItem { [weak self] in
            self?.toastPanel?.orderOut(nil)
        }
        toastDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    private func ensureExpressPanel() -> NSPanel {
        if let existing = expressPanel { return existing }
        let p = makeHUDPanel()
        expressPanel = p
        return p
    }

    private func ensureToastPanel() -> NSPanel {
        if let existing = toastPanel { return existing }
        let p = makeHUDPanel()
        toastPanel = p
        return p
    }

    private func makeHUDPanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 60),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        return panel
    }
}

private struct ExpressKeysHUDView: View {
    let labels: [String]
    let touchedMask: UInt8
    let pressedMask: UInt8

    var body: some View {
        VStack(spacing: 6) {
            ForEach(0..<min(6, labels.count), id: \.self) { idx in
                if idx == 3 {
                    Divider()
                        .padding(.vertical, 4)
                }
                let bit = UInt8(1 << idx)
                let pressed = (pressedMask & bit) != 0
                let touched = (touchedMask & bit) != 0
                HStack(spacing: 8) {
                    Text("\(idx + 1)")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(pressed ? Color.accentColor : (touched ? Color.accentColor.opacity(0.4) : Color.white.opacity(0.15))))
                        .foregroundStyle(.white)
                    Text(labels[idx])
                        .font(.system(size: 12, weight: touched || pressed ? .semibold : .regular))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(pressed ? Color.accentColor.opacity(0.75) : (touched ? Color.white.opacity(0.18) : Color.white.opacity(0.05)))
                )
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.ultraThinMaterial)
                .environment(\.colorScheme, .dark)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
    }
}

private struct ToastHUDView: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
                    .environment(\.colorScheme, .dark)
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Color.white.opacity(0.22), lineWidth: 1)
            )
    }
}
