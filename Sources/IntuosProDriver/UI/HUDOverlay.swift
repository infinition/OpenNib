import SwiftUI
import AppKit

/// Non-activating translucent macOS HUD overlays for ExpressKey capacitive hover preview,
/// Touch Ring mode / battery toasts, and interactive 8-slice Radial Menu.
@MainActor
public final class HUDOverlayManager: HUDNotificationDelegate {
    private var expressPanel: NSPanel?
    private var toastPanel: NSPanel?
    private var radialPanel: NSPanel?
    private var radialClickOutsideMonitor: Any?
    private var toastDismissWorkItem: DispatchWorkItem?

    public init() {}

    public func showExpressKeysHUD(labels: [String], touchedMask: UInt8, pressedMask: UInt8) {
        let view = ExpressKeysHUDView(labels: labels, touchedMask: touchedMask, pressedMask: pressedMask)
        let hosting = NSHostingView(rootView: view)
        let panel = ensureExpressPanel()
        panel.contentView = hosting

        let height = CGFloat(max(6, labels.count)) * 38.0 + 30.0
        let size = NSSize(width: 220, height: height)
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    public func toggleRadialMenu(slices: [RadialSliceConfig], onSelect: @escaping (DriverAction) -> Void) {
        if let existing = radialPanel, existing.isVisible {
            hideRadialMenu()
            return
        }

        let size = NSSize(width: 310, height: 310)
        let view = RadialMenuHUDView(
            slices: slices,
            onSelect: { [weak self] action in
                self?.hideRadialMenu()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                    onSelect(action)
                }
            },
            onClose: { [weak self] in
                self?.hideRadialMenu()
            }
        )
        let hosting = NSHostingView(rootView: view)
        let panel = ensureRadialPanel()
        panel.contentView = hosting
        panel.setContentSize(size)

        let mousePt = NSEvent.mouseLocation
        var origin = NSPoint(x: mousePt.x - size.width / 2.0, y: mousePt.y - size.height / 2.0)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mousePt) }) ?? NSScreen.main {
            origin.x = max(screen.visibleFrame.minX + 8, min(screen.visibleFrame.maxX - size.width - 8, origin.x))
            origin.y = max(screen.visibleFrame.minY + 8, min(screen.visibleFrame.maxY - size.height - 8, origin.y))
        }
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()

        radialClickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] ev in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.radialPanel, panel.isVisible else { return }
                if ev.type == .keyDown && ev.keyCode == 53 { // Escape
                    self.hideRadialMenu()
                    return
                }
                if ev.type == .leftMouseDown || ev.type == .rightMouseDown {
                    let loc = NSEvent.mouseLocation
                    if !panel.frame.contains(loc) {
                        self.hideRadialMenu()
                    }
                }
            }
        }
    }

    public func hideRadialMenu() {
        radialPanel?.orderOut(nil)
        if let mon = radialClickOutsideMonitor {
            NSEvent.removeMonitor(mon)
            radialClickOutsideMonitor = nil
        }
    }

    private func ensureExpressPanel() -> NSPanel {
        if let existing = expressPanel { return existing }
        let p = makeHUDPanel(ignoresMouse: true)
        expressPanel = p
        return p
    }

    private func ensureToastPanel() -> NSPanel {
        if let existing = toastPanel { return existing }
        let p = makeHUDPanel(ignoresMouse: true)
        toastPanel = p
        return p
    }

    private func ensureRadialPanel() -> NSPanel {
        if let existing = radialPanel { return existing }
        let p = makeHUDPanel(ignoresMouse: false)
        radialPanel = p
        return p
    }

    private func makeHUDPanel(ignoresMouse: Bool) -> NSPanel {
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
        panel.ignoresMouseEvents = ignoresMouse
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        return panel
    }
}

private struct ExpressKeysHUDView: View {
    let labels: [String]
    let touchedMask: UInt8
    let pressedMask: UInt8

    var body: some View {
        let half = labels.count / 2
        VStack(spacing: 6) {
            ForEach(0..<labels.count, id: \.self) { idx in
                if idx == half {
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

private struct RadialMenuHUDView: View {
    let slices: [RadialSliceConfig]
    let onSelect: (DriverAction) -> Void
    let onClose: () -> Void
    @ObservedObject var l10n: L10n = .shared
    @State private var hoveredIndex: Int? = nil

    var body: some View {
        let count = max(1, min(8, slices.count))
        ZStack {
            // Outer glass ring background
            Circle()
                .fill(.ultraThinMaterial)
                .environment(\.colorScheme, .dark)
                .overlay(Circle().stroke(Color.white.opacity(0.2), lineWidth: 1.5))

            // 8 sector slices
            ForEach(0..<count, id: \.self) { idx in
                let stepDeg = 360.0 / Double(count)
                let startDeg = -90.0 - stepDeg / 2.0 + Double(idx) * stepDeg
                let endDeg = startDeg + stepDeg
                let midRad = ((startDeg + endDeg) / 2.0) * .pi / 180.0
                let isHovered = hoveredIndex == idx

                RadialSliceShape(startAngle: .degrees(startDeg), endAngle: .degrees(endDeg), innerRadiusRatio: 0.30)
                    .fill(isHovered ? Color.accentColor.opacity(0.72) : Color.white.opacity(0.06))
                    .overlay(
                        RadialSliceShape(startAngle: .degrees(startDeg), endAngle: .degrees(endDeg), innerRadiusRatio: 0.30)
                            .stroke(Color.white.opacity(0.14), lineWidth: 1)
                    )
                    .contentShape(RadialSliceShape(startAngle: .degrees(startDeg), endAngle: .degrees(endDeg), innerRadiusRatio: 0.30))
                    .onHover { inside in
                        hoveredIndex = inside ? idx : (hoveredIndex == idx ? nil : hoveredIndex)
                    }
                    .onTapGesture {
                        onSelect(slices[idx].action)
                    }

                let labelRadius: CGFloat = 102
                Text(slices[idx].displayLabel(l10n: l10n))
                    .font(.system(size: 11, weight: isHovered ? .bold : .medium))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(width: 74)
                    .offset(x: CGFloat(cos(midRad)) * labelRadius, y: CGFloat(sin(midRad)) * labelRadius)
                    .allowsHitTesting(false)
            }

            // Center close button
            Button(action: onClose) {
                Circle()
                    .fill(Color.black.opacity(0.65))
                    .overlay(Circle().stroke(Color.white.opacity(0.28), lineWidth: 1.2))
                    .frame(width: 78, height: 78)
                    .overlay(
                        Text(l10n.t("pad.radial_close"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    )
            }
            .buttonStyle(.plain)
        }
        .frame(width: 300, height: 300)
        .padding(5)
    }
}

private struct RadialSliceShape: Shape {
    let startAngle: Angle
    let endAngle: Angle
    let innerRadiusRatio: CGFloat

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outerR = min(rect.width, rect.height) / 2.0
        let innerR = outerR * innerRadiusRatio
        var path = Path()
        path.addArc(center: center, radius: outerR, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        path.addArc(center: center, radius: innerR, startAngle: endAngle, endAngle: startAngle, clockwise: true)
        path.closeSubpath()
        return path
    }
}
