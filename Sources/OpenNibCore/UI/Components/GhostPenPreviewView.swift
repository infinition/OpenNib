// Adapted from Ghost Pen by Ireh Choi (https://github.com/iretional/ghost-pen), MIT License.

import SwiftUI
import AppKit

/// Interactive live preview canvas for Ghost Pen inside the Control Center.
/// Uses the exact same CoreGraphics renderer as the on-screen overlay.
public struct GhostPenPreviewView: View {
    public let settings: GhostPenSettings
    @ObservedObject public var telemetry: LiveTelemetry
    public let isLeftHanded: Bool
    public let previewEraser: Bool

    public init(
        settings: GhostPenSettings,
        telemetry: LiveTelemetry,
        isLeftHanded: Bool,
        previewEraser: Bool
    ) {
        self.settings = settings
        self.telemetry = telemetry
        self.isLeftHanded = isLeftHanded
        self.previewEraser = previewEraser
    }

    public var body: some View {
        let hoverNorm: Double = {
            guard telemetry.penInProximity,
                  telemetry.connectedSpec.supportsHoverDistance,
                  telemetry.curvedPressure <= 0.001 else {
                return 0.0
            }
            return max(0.0, min(1.0, Double(telemetry.distance) / Double(max(1, telemetry.connectedSpec.maxHoverDistance))))
        }()
        let sens = max(0.5, min(2.5, settings.tiltSensitivity))
        let hoverGain = 1.0 + hoverNorm * max(0.0, min(1.0, settings.hoverTiltTolerance)) * 0.85
        let liveTiltX: Double = {
            if telemetry.penInProximity {
                let raw = telemetry.tiltX * telemetry.connectedSpec.tiltMaxDegrees * (settings.flipTiltX ? -1.0 : 1.0)
                return max(-75.0, min(75.0, raw * sens * hoverGain))
            }
            return GhostPenPainter.defaultPreviewTiltX * (settings.flipTiltX ? -1.0 : 1.0)
        }()
        let liveTiltY: Double = {
            if telemetry.penInProximity {
                let raw = telemetry.tiltY * telemetry.connectedSpec.tiltMaxDegrees * (settings.flipTiltY ? -1.0 : 1.0)
                return max(-75.0, min(75.0, raw * sens * hoverGain))
            }
            return GhostPenPainter.defaultPreviewTiltY * (settings.flipTiltY ? -1.0 : 1.0)
        }()
        let useFixed = settings.manualTilt || (telemetry.penInProximity && telemetry.ghostPenUsingFixedAngleFallback)
        let effectivePressure = telemetry.penInProximity
            ? telemetry.curvedPressure
            : (settings.showPressureRing ? 0.55 : 0.0)
        let effectiveEraser = telemetry.penInProximity ? (telemetry.toolKind == .eraser) : previewEraser
        let effectiveLift = hoverNorm * max(0.0, min(40.0, settings.hoverLift)) * 0.6

        ZStack(alignment: .bottomLeading) {
            Canvas { context, size in
                let tipX = size.width * 0.5
                let tipY = size.height * 0.76

                // Crosshair guides centered on the pen tip
                var hLine = Path()
                hLine.move(to: CGPoint(x: 0, y: tipY))
                hLine.addLine(to: CGPoint(x: size.width, y: tipY))
                context.stroke(hLine, with: .color(.primary.opacity(0.08)), lineWidth: 1)

                var vLine = Path()
                vLine.move(to: CGPoint(x: tipX, y: 0))
                vLine.addLine(to: CGPoint(x: tipX, y: size.height))
                context.stroke(vLine, with: .color(.primary.opacity(0.08)), lineWidth: 1)

                let previewLen = min(Double(size.height) * 0.68, 145.0 * max(0.5, min(2.0, settings.scale)))
                let previewScale = previewLen / GhostPenPainter.basePenLength

                context.opacity = max(0.05, min(1.0, settings.opacity))
                context.withCGContext { cg in
                    GhostPenPainter.paint(
                        in: cg,
                        cx: tipX,
                        cy: tipY,
                        tiltXDegrees: liveTiltX,
                        tiltYDegrees: liveTiltY,
                        rotationDegrees: telemetry.rotation,
                        pressure: effectivePressure,
                        lift: effectiveLift,
                        isEraser: effectiveEraser,
                        settings: settings,
                        useFixedAngle: useFixed,
                        isLeftHanded: isLeftHanded,
                        scale: previewScale,
                        length: previewLen
                    )
                }
            }

            HStack(spacing: 10) {
                if useFixed {
                    Text(String(format: "%.0f°", settings.manualTiltAngle))
                } else {
                    Text(String(format: "X %+.0f°  Y %+.0f°", liveTiltX, liveTiltY))
                }
                if telemetry.penInProximity {
                    Text(String(format: "%.0f%%", telemetry.curvedPressure * 100.0))
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Bridges SwiftUI ColorPicker with GhostPenSettings hex string and alpha storage.
public enum GhostPenColorBridge {
    public static func color(hex: String, opacity: Double, fallback: String) -> Color {
        let rgba = GhostPenRGBA.fromHex(hex, alpha: opacity, fallback: fallback)
        return Color(.sRGB, red: rgba.r, green: rgba.g, blue: rgba.b, opacity: rgba.a)
    }

    public static func decompose(_ color: Color, fallbackHex: String) -> (hex: String, opacity: Double) {
        let ns = NSColor(color)
        guard let rgb = ns.usingColorSpace(.sRGB) else {
            return (fallbackHex, 1.0)
        }
        let rgba = GhostPenRGBA(
            r: Double(rgb.redComponent),
            g: Double(rgb.greenComponent),
            b: Double(rgb.blueComponent),
            a: Double(rgb.alphaComponent)
        )
        return (rgba.hexString, rgba.a)
    }
}
