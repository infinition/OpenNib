import SwiftUI

public struct LiveTabletCanvas: View {
    @ObservedObject var telemetry: LiveTelemetry
    @ObservedObject var l10n: L10n = .shared
    var keyLabels: [String]

    public init(telemetry: LiveTelemetry, keyLabels: [String]) {
        self.telemetry = telemetry
        self.keyLabels = keyLabels
    }

    public var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(telemetry.isConnected ? Color.accentColor.opacity(0.45) : Color.secondary.opacity(0.25), lineWidth: 1.5)
                    )

                HStack(spacing: max(10, w * 0.03)) {
                    // Left control column: top ExpressKeys (3 on S, 4 on M/L), Touch Ring, bottom ExpressKeys
                    let totalKeys = telemetry.connectedSpec.expressKeyCount
                    let halfKeys = totalKeys / 2
                    VStack(spacing: 5) {
                        ForEach(0..<halfKeys, id: \.self) { idx in
                            expressKeyView(index: idx)
                        }
                        touchRingView
                            .frame(width: min(60, h * 0.26), height: min(60, h * 0.26))
                            .padding(.vertical, 2)
                        ForEach(halfKeys..<totalKeys, id: \.self) { idx in
                            expressKeyView(index: idx)
                        }
                    }
                    .frame(width: max(68, w * 0.19))
                    .padding(.vertical, 10)
                    .padding(.leading, 10)

                    // Right active drawing + touch surface
                    GeometryReader { padGeo in
                        let pw = padGeo.size.width
                        let ph = padGeo.size.height
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.primary.opacity(0.05))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(Color.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                                )

                            // Corner crop marks (Wacom Intuos Pro style)
                            Canvas { ctx, size in
                                let m: CGFloat = 10
                                let len: CGFloat = 12
                                var path = Path()
                                // Top-left
                                path.move(to: CGPoint(x: m, y: m + len))
                                path.addLine(to: CGPoint(x: m, y: m))
                                path.addLine(to: CGPoint(x: m + len, y: m))
                                // Top-right
                                path.move(to: CGPoint(x: size.width - m - len, y: m))
                                path.addLine(to: CGPoint(x: size.width - m, y: m))
                                path.addLine(to: CGPoint(x: size.width - m, y: m + len))
                                // Bottom-left
                                path.move(to: CGPoint(x: m, y: size.height - m - len))
                                path.addLine(to: CGPoint(x: m, y: size.height - m))
                                path.addLine(to: CGPoint(x: m + len, y: size.height - m))
                                // Bottom-right
                                path.move(to: CGPoint(x: size.width - m - len, y: size.height - m))
                                path.addLine(to: CGPoint(x: size.width - m, y: size.height - m))
                                path.addLine(to: CGPoint(x: size.width - m, y: size.height - m - len))
                                ctx.stroke(path, with: .color(.secondary.opacity(0.45)), lineWidth: 1.5)
                            }

                            // Active Multi-Touch contacts
                            ForEach(telemetry.activeTouchPoints) { pt in
                                let cx = CGFloat(pt.normalizedX) * pw
                                let cy = CGFloat(pt.normalizedY) * ph
                                Circle()
                                    .fill(Color.teal.opacity(0.35))
                                    .overlay(Circle().stroke(Color.teal, lineWidth: 1.5))
                                    .frame(width: 24, height: 24)
                                    .overlay(
                                        Text("\(pt.id)")
                                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(.primary)
                                    )
                                    .position(x: cx, y: cy)
                            }

                            // Active Stylus position + pressure halo + tilt vector
                            if telemetry.penInProximity {
                                let px = CGFloat(telemetry.penNormalizedX) * pw
                                let py = CGFloat(telemetry.penNormalizedY) * ph
                                let radius = 8.0 + telemetry.curvedPressure * 24.0
                                let penColor: Color = telemetry.toolKind == .eraser ? .pink : .accentColor

                                // Tilt vector line
                                Path { p in
                                    p.move(to: CGPoint(x: px, y: py))
                                    p.addLine(to: CGPoint(x: px + CGFloat(telemetry.tiltX * 28.0), y: py + CGFloat(telemetry.tiltY * 28.0)))
                                }
                                .stroke(penColor.opacity(0.75), lineWidth: 2)

                                Circle()
                                    .fill(penColor.opacity(0.22 + telemetry.curvedPressure * 0.45))
                                    .overlay(Circle().stroke(penColor, lineWidth: 2))
                                    .frame(width: radius * 2, height: radius * 2)
                                    .position(x: px, y: py)
                            }
                        }
                    }
                    .padding(.vertical, 10)
                    .padding(.trailing, 10)
                }
            }
        }
        .frame(minHeight: 190)
    }

    private func expressKeyView(index: Int) -> some View {
        let bit = UInt8(1 << index)
        let isPressed = (telemetry.expressKeysPressedMask & bit) != 0
        let isTouched = (telemetry.expressKeysTouchedMask & bit) != 0
        let label = index < keyLabels.count ? keyLabels[index] : "K\(index + 1)"

        return RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(isPressed ? Color.accentColor : (isTouched ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.08)))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(isTouched || isPressed ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: 1)
            )
            .overlay(
                Text(label)
                    .font(.system(size: 9, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(isPressed ? .white : .primary)
                    .padding(.horizontal, 4)
            )
            .frame(maxWidth: .infinity, maxHeight: 22)
    }

    private var touchRingView: some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.25), lineWidth: 6)

            // 4 mode LEDs at 45, 135, 225, 315 deg
            ForEach(0..<4, id: \.self) { q in
                let active = (telemetry.activeRingModeIndex % 4) == q
                Circle()
                    .fill(active ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: 5, height: 5)
                    .offset(x: quadOffset(q).x, y: quadOffset(q).y)
            }

            // Finger position marker on Touch Ring
            if telemetry.ringTouching {
                let angleRad = (Double(telemetry.ringPosition) / 72.0) * 2.0 * .pi - .pi / 2.0
                Circle()
                    .fill(Color.orange)
                    .frame(width: 8, height: 8)
                    .offset(x: CGFloat(cos(angleRad)) * 22, y: CGFloat(sin(angleRad)) * 22)
            }

            // Center Mode Switch Button
            Circle()
                .fill(telemetry.ringButtonPressed ? Color.accentColor : Color.primary.opacity(0.14))
                .frame(width: 22, height: 22)
                .overlay(
                    Text("\(telemetry.activeRingModeIndex + 1)")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(telemetry.ringButtonPressed ? .white : .primary)
                )
        }
    }

    private func quadOffset(_ q: Int) -> CGPoint {
        let r: CGFloat = 17
        switch q {
        case 0: return CGPoint(x: -r * 0.7, y: -r * 0.7)
        case 1: return CGPoint(x: r * 0.7, y: -r * 0.7)
        case 2: return CGPoint(x: r * 0.7, y: r * 0.7)
        default: return CGPoint(x: -r * 0.7, y: r * 0.7)
        }
    }
}
