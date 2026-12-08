import Foundation
import CoreGraphics

public struct DisplayInfo: Sendable, Identifiable, Equatable {
    public let id: UInt32
    public let bounds: CGRect
    public let isMain: Bool
    public let index: Int

    public init(id: UInt32, bounds: CGRect, isMain: Bool, index: Int) {
        self.id = id
        self.bounds = bounds
        self.isMain = isMain
        self.index = index
    }
}

/// Maps raw Wacom hardware coordinates into macOS global screen coordinates with proportion lock,
/// multi-monitor selection, 180-degree left-handed rotation, precision mode, and adaptive smoothing.
public final class CoordinateMapper: @unchecked Sendable {
    private var smoothedPoint: CGPoint?
    private var precisionAnchorScreen: CGPoint?
    private var precisionAnchorNormalized: CGPoint?

    public init() {}

    public func resetSmoothing() {
        smoothedPoint = nil
    }

    public func beginPrecisionMode(currentScreenPoint: CGPoint, currentNormalized: CGPoint) {
        precisionAnchorScreen = currentScreenPoint
        precisionAnchorNormalized = currentNormalized
    }

    public func endPrecisionMode() {
        precisionAnchorScreen = nil
        precisionAnchorNormalized = nil
    }

    public static func connectedDisplays() -> [DisplayInfo] {
        var displayCount: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &displayCount)
        guard displayCount > 0 else {
            return [DisplayInfo(id: CGMainDisplayID(), bounds: CGDisplayBounds(CGMainDisplayID()), isMain: true, index: 1)]
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        CGGetActiveDisplayList(displayCount, &ids, &displayCount)
        let mainID = CGMainDisplayID()
        return ids.enumerated().map { idx, did in
            DisplayInfo(id: did, bounds: CGDisplayBounds(did), isMain: did == mainID, index: idx + 1)
        }
    }

    public static func targetBounds(for target: DisplayTarget) -> CGRect {
        let displays = connectedDisplays()
        switch target {
        case .main:
            return CGDisplayBounds(CGMainDisplayID())
        case .all:
            guard let first = displays.first else {
                return CGDisplayBounds(CGMainDisplayID())
            }
            return displays.dropFirst().reduce(first.bounds) { $0.union($1.bounds) }
        case .displayID(let id):
            if let match = displays.first(where: { $0.id == id }) {
                return match.bounds
            }
            return CGDisplayBounds(CGMainDisplayID())
        }
    }

    public func mapToScreen(
        rawX: Int,
        rawY: Int,
        spec: TabletSpec,
        settings: PenSettings,
        precisionMode: Bool,
        overrideScreenBounds: CGRect? = nil
    ) -> (screenPoint: CGPoint, normalizedX: Double, normalizedY: Double) {
        var nx = max(0.0, min(1.0, Double(rawX) / Double(max(1, spec.xMax))))
        var ny = max(0.0, min(1.0, Double(rawY) / Double(max(1, spec.yMax))))

        if settings.leftHanded {
            nx = 1.0 - nx
            ny = 1.0 - ny
        }

        let screenBounds = overrideScreenBounds ?? Self.targetBounds(for: settings.displayTarget)
        var area = settings.activeArea

        // Force proportions: crop the active tablet sub-area so tablet aspect ratio matches target display aspect ratio
        if settings.forceProportions, screenBounds.height > 0, spec.yMax > 0 {
            let screenAspect = Double(screenBounds.width / screenBounds.height)
            let tabletAspect = (Double(spec.xMax) * area.width) / (Double(spec.yMax) * area.height)
            if tabletAspect > screenAspect {
                // Tablet area is wider than screen -> narrow effective width centered
                let newW = area.width * (screenAspect / tabletAspect)
                let delta = (area.width - newW) * 0.5
                area = ActiveAreaRect(x: area.x + delta, y: area.y, width: newW, height: area.height)
            } else if tabletAspect < screenAspect {
                // Tablet area is taller than screen -> shorten effective height centered
                let newH = area.height * (tabletAspect / screenAspect)
                let delta = (area.height - newH) * 0.5
                area = ActiveAreaRect(x: area.x, y: area.y + delta, width: area.width, height: newH)
            }
        }

        let mappedX = max(0.0, min(1.0, (nx - area.x) / max(0.001, area.width)))
        let mappedY = max(0.0, min(1.0, (ny - area.y) / max(0.001, area.height)))

        var targetX = Double(screenBounds.origin.x) + mappedX * Double(screenBounds.width)
        var targetY = Double(screenBounds.origin.y) + mappedY * Double(screenBounds.height)

        if precisionMode {
            let currentNorm = CGPoint(x: mappedX, y: mappedY)
            if let anchorScreen = precisionAnchorScreen, let anchorNorm = precisionAnchorNormalized {
                let scale = max(0.1, min(0.9, settings.precisionScale))
                let dx = (mappedX - Double(anchorNorm.x)) * Double(screenBounds.width) * scale
                let dy = (mappedY - Double(anchorNorm.y)) * Double(screenBounds.height) * scale
                targetX = Double(anchorScreen.x) + dx
                targetY = Double(anchorScreen.y) + dy
            } else {
                precisionAnchorScreen = CGPoint(x: targetX, y: targetY)
                precisionAnchorNormalized = currentNorm
            }
        } else if precisionAnchorScreen != nil {
            precisionAnchorScreen = nil
            precisionAnchorNormalized = nil
        }

        targetX = max(Double(screenBounds.minX), min(Double(screenBounds.maxX - 1), targetX))
        targetY = max(Double(screenBounds.minY), min(Double(screenBounds.maxY - 1), targetY))
        var pt = CGPoint(x: targetX, y: targetY)

        // Adaptive low-latency EMA smoothing: reduces micro-jitter when moving slowly without adding lag on fast strokes
        let smoothing = max(0.0, min(0.75, settings.smoothing))
        if smoothing > 0.01, let prev = smoothedPoint {
            let dist = hypot(pt.x - prev.x, pt.y - prev.y)
            // Fast movements (> 18 px/sample) bypass smoothing for zero lag
            let speedFactor = min(1.0, dist / 18.0)
            let alpha = min(1.0, (1.0 - smoothing) + smoothing * speedFactor)
            pt = CGPoint(
                x: prev.x + (pt.x - prev.x) * alpha,
                y: prev.y + (pt.y - prev.y) * alpha
            )
        }
        smoothedPoint = pt
        return (pt, nx, ny)
    }
}
