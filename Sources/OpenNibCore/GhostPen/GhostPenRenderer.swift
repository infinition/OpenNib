// Adapted from Ghost Pen by Ireh Choi (https://github.com/iretional/ghost-pen), MIT License.

import Foundation
import CoreGraphics

/// Defines the 3D/2D pen silhouettes ported from Ghost Pen's built-in SVG profiles
/// (Digital 3D, Sharp 3D, and Flat 2D on the shared 91.42 x 700.44 reference artboard).
public struct GhostPenShape: Sendable {
    public static let slices = 64
    private static let envelopeRows = 72
    private static let viewBoxWidth: Double = 91.42
    private static let viewBoxHeight: Double = 700.44
    private static let viewBoxMidX: Double = 45.71

    public let style: GhostPenStyle
    public let isFlat: Bool
    public let halfWidthRatio: Double
    public let flatTipRatio: Double
    public let lengthMultiplier: Double
    public let radiusProfile: [Double] // 65 samples from tip (0) to tail (64), in units of length

    public static let digital = GhostPenShape.buildDigital()
    public static let sharp = GhostPenShape.buildSharp()
    public static let flat = GhostPenShape.buildFlat()
    public static let applePencil1 = GhostPenShape.buildApplePencil(style: .applePencil1, lengthMultiplier: 1.04, roundedTail: true)
    public static let applePencil2 = GhostPenShape.buildApplePencil(style: .applePencil2, lengthMultiplier: 0.98, roundedTail: true)
    public static let applePencilUSBC = GhostPenShape.buildApplePencil(style: .applePencilUSBC, lengthMultiplier: 0.91, roundedTail: false)
    public static let applePencilPro = GhostPenShape.buildApplePencil(style: .applePencilPro, lengthMultiplier: 0.98, roundedTail: true)

    public static let maxHalfWidthRatio: Double = max(digital.halfWidthRatio, max(sharp.halfWidthRatio, flat.halfWidthRatio))

    public static func shape(for style: GhostPenStyle) -> GhostPenShape {
        switch style {
        case .digital: return digital
        case .sharp: return sharp
        case .flat: return flat
        case .applePencil1: return applePencil1
        case .applePencil2: return applePencil2
        case .applePencilUSBC: return applePencilUSBC
        case .applePencilPro: return applePencilPro
        }
    }

    public func margin(scale: Double, length: Double) -> Double {
        max(24.0 * scale, length * max(Self.maxHalfWidthRatio, flatTipRatio) + 3.0 * scale) + 10.0
    }

    /// Computes the projected pen body CGPath (tip at origin, Y going down) and optional tail cap path.
    public func bodyPath(ax: Double, ay: Double, length: Double, foreshortenK: Double) -> (body: CGPath, cap: CGPath?) {
        if isFlat {
            return (flatBodyPath(ax: ax, ay: ay, length: length), nil)
        }
        return solidBodyPath(ax: ax, ay: ay, length: length, k: foreshortenK)
    }

    /// Affine transform rotating local frame (+Y along pen axis from tip to tail) to align with (ax, ay).
    private static func alongTransform(ax: Double, ay: Double) -> CGAffineTransform {
        let l = hypot(ax, ay)
        let ux = l > 1e-6 ? ax / l : 0.0
        let uy = l > 1e-6 ? ay / l : -1.0
        // Maps (x, y) -> (-uy * x + ux * y, ux * x + uy * y)
        return CGAffineTransform(
            a: CGFloat(-uy), b: CGFloat(ux),
            c: CGFloat(ux), d: CGFloat(uy),
            tx: 0, ty: 0
        )
    }

    private func flatBodyPath(ax: Double, ay: Double, length: Double) -> CGPath {
        let l = hypot(ax, ay)
        let w = CGFloat(halfWidthRatio * length)
        let tip = CGFloat(flatTipRatio * length)
        let end = tip + CGFloat((1.0 - flatTipRatio) * min(l, length))

        let pts = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: w, y: tip),
            CGPoint(x: w, y: end),
            CGPoint(x: -w, y: end),
            CGPoint(x: -w, y: tip)
        ]
        var transform = Self.alongTransform(ax: ax, ay: ay)
        let path = CGMutablePath()
        path.addLines(between: pts)
        path.closeSubpath()
        return path.copy(using: &transform) ?? path
    }

    /// 3D solid of revolution: computes the outer envelope of 65 projected circular cross-sections.
    private func solidBodyPath(ax: Double, ay: Double, length: Double, k: Double) -> (body: CGPath, cap: CGPath?) {
        let l = hypot(ax, ay)
        let n = Self.slices
        var cy = [Double](repeating: 0, count: n + 1)
        var rx = [Double](repeating: 0, count: n + 1)
        var ry = [Double](repeating: 0, count: n + 1)

        var lo = 0.0
        var hi = l
        for i in 0...n {
            cy[i] = l * Double(i) / Double(n)
            rx[i] = radiusProfile[i] * length
            ry[i] = max(rx[i] * k, 0.05)
            lo = min(lo, cy[i] - ry[i])
            hi = max(hi, cy[i] + ry[i])
        }

        let rows = Self.envelopeRows
        var poly = [CGPoint](repeating: .zero, count: 2 * (rows + 1))

        for j in 0...rows {
            // Cosine spacing concentrates vertices near the tip and tail where curvature is highest.
            let y = lo + (hi - lo) * ((1.0 - cos(Double.pi * Double(j) / Double(rows))) * 0.5)
            var w = 0.0
            for i in 0...n {
                let t = (y - cy[i]) / ry[i]
                if t > -1.0 && t < 1.0 {
                    w = max(w, rx[i] * sqrt(1.0 - t * t))
                }
            }
            if l > 0.5 && y >= 0.0 && y <= l {
                let f = (y / l) * Double(n)
                let i0 = min(Int(f), n - 1)
                let frac = f - Double(i0)
                w = max(w, rx[i0] + (rx[i0 + 1] - rx[i0]) * frac)
            }
            poly[j] = CGPoint(x: w, y: y)
            poly[poly.count - 1 - j] = CGPoint(x: -w, y: y)
        }

        var transform = Self.alongTransform(ax: ax, ay: ay)
        let body = CGMutablePath()
        body.addLines(between: poly)
        body.closeSubpath()
        let transformedBody = body.copy(using: &transform) ?? body

        let cr = radiusProfile[n] * length
        let cry = max(cr * k, 0.01)
        let capRect = CGRect(x: -cr, y: l - cry, width: 2.0 * cr, height: 2.0 * cry)
        let cap = CGPath(ellipseIn: capRect, transform: &transform)
        return (transformedBody, cap)
    }

    // MARK: - Profile Sampling from Ghost Pen's Reference Geometry

    private static func cubicBezier(
        p0: CGPoint, p1: CGPoint, p2: CGPoint, p3: CGPoint, steps: Int
    ) -> [CGPoint] {
        var pts: [CGPoint] = []
        pts.reserveCapacity(steps)
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            let mt = 1.0 - t
            let mt2 = mt * mt
            let t2 = t * t
            let x = mt2 * mt * Double(p0.x) + 3.0 * mt2 * t * Double(p1.x) + 3.0 * mt * t2 * Double(p2.x) + t2 * t * Double(p3.x)
            let y = mt2 * mt * Double(p0.y) + 3.0 * mt2 * t * Double(p1.y) + 3.0 * mt * t2 * Double(p2.y) + t2 * t * Double(p3.y)
            pts.append(CGPoint(x: x, y: y))
        }
        return pts
    }

    private static func sampleRadiusProfile(leftContour: [CGPoint]) -> [Double] {
        var profile = [Double](repeating: 0.0, count: slices + 1)
        for s in 0...slices {
            let frac = max(0.0005, min(0.9995, Double(s) / Double(slices)))
            let y = viewBoxHeight * (1.0 - frac)
            var maxHalfW = 0.0
            for j in 0..<(leftContour.count - 1) {
                let p = leftContour[j]
                let q = leftContour[j + 1]
                let py = Double(p.y)
                let qy = Double(q.y)
                if (py - y) * (qy - y) > 0.0 || py == qy { continue }
                let x = Double(p.x) + (Double(q.x) - Double(p.x)) * (y - py) / (qy - py)
                maxHalfW = max(maxHalfW, abs(x - viewBoxMidX))
            }
            profile[s] = maxHalfW / viewBoxHeight
        }
        profile[0] = 0.0
        return profile
    }

    private static func buildDigital() -> GhostPenShape {
        // Exact left-side profile of Ghost Pen's pen.svg (viewBox 0 0 91.42 700.44).
        let p0 = CGPoint(x: 8.48, y: 0.0)
        let p1 = CGPoint(x: 8.48, y: 326.76)
        let p2 = CGPoint(x: 1.09, y: 570.18)
        let p3 = CGPoint(x: 35.06, y: 682.17)
        let p4 = CGPoint(x: 40.49, y: 689.22)
        let p5 = CGPoint(x: 45.41, y: 700.44)

        var contour: [CGPoint] = [p0, p1]
        contour.append(contentsOf: cubicBezier(
            p0: p1,
            p1: CGPoint(x: 8.48, y: 408.57),
            p2: CGPoint(x: 5.75, y: 552.59),
            p3: p2,
            steps: 80
        ))
        contour.append(contentsOf: cubicBezier(
            p0: p2,
            p1: CGPoint(x: -3.58, y: 587.78),
            p2: CGPoint(x: 6.59, y: 595.69),
            p3: p3,
            steps: 80
        ))
        contour.append(contentsOf: cubicBezier(
            p0: p3,
            p1: CGPoint(x: 35.06, y: 682.17),
            p2: CGPoint(x: 40.56, y: 686.22),
            p3: p4,
            steps: 24
        ))
        contour.append(contentsOf: cubicBezier(
            p0: p4,
            p1: CGPoint(x: 40.25, y: 699.60),
            p2: CGPoint(x: 45.41, y: 700.44),
            p3: p5,
            steps: 24
        ))

        let profile = sampleRadiusProfile(leftContour: contour)
        let halfW = viewBoxWidth * 0.5 / viewBoxHeight
        return GhostPenShape(style: .digital, isFlat: false, halfWidthRatio: halfW, flatTipRatio: 0.0, lengthMultiplier: 1.0, radiusProfile: profile)
    }

    private static func buildSharp() -> GhostPenShape {
        // Exact left-side profile of Ghost Pen's pen-sharp.svg (viewBox 0 0 91.42 700.44).
        let contour: [CGPoint] = [
            CGPoint(x: 9.0, y: 0.0),
            CGPoint(x: 9.0, y: 582.91),
            CGPoint(x: 44.46, y: 689.53),
            CGPoint(x: 45.02, y: 699.79),
            CGPoint(x: 45.71, y: 700.44)
        ]
        let profile = sampleRadiusProfile(leftContour: contour)
        let halfW = viewBoxWidth * 0.5 / viewBoxHeight
        return GhostPenShape(style: .sharp, isFlat: false, halfWidthRatio: halfW, flatTipRatio: 0.0, lengthMultiplier: 1.0, radiusProfile: profile)
    }

    private static func buildFlat() -> GhostPenShape {
        // Exact dimensions of Ghost Pen's pen-flat.svg (rect 91.42 x 614.85 + triangle tip to 700.44).
        let halfW = viewBoxWidth * 0.5 / viewBoxHeight
        let tipRatio = (viewBoxHeight - 614.85) / viewBoxHeight
        let profile = [Double](repeating: halfW, count: slices + 1)
        return GhostPenShape(style: .flat, isFlat: true, halfWidthRatio: halfW, flatTipRatio: tipRatio, lengthMultiplier: 1.0, radiusProfile: profile)
    }

    private static func buildApplePencil(style: GhostPenStyle, lengthMultiplier: Double, roundedTail: Bool) -> GhostPenShape {
        // Sleek cylindrical Apple Pencil profile: conical tip (0...10.5%), uniform slim barrel (radius ~0.0365),
        // and rounded dome (1st/2nd/Pro) or flat-chamfered sliding cap (USB-C).
        let barrelRadius = 0.0365
        var profile = [Double](repeating: 0.0, count: slices + 1)
        for s in 0...slices {
            let t = Double(s) / Double(slices)
            if t <= 0.008 {
                profile[s] = 0.004 * (t / 0.008)
            } else if t < 0.105 {
                let u = (t - 0.008) / (0.105 - 0.008)
                profile[s] = 0.004 + (barrelRadius - 0.004) * pow(u, 0.92)
            } else if roundedTail && t > 0.965 {
                let u = (t - 0.965) / 0.035
                profile[s] = barrelRadius * sqrt(max(0.08, 1.0 - 0.72 * u * u))
            } else if !roundedTail && t > 0.985 {
                let u = (t - 0.985) / 0.015
                profile[s] = barrelRadius * (1.0 - 0.14 * u)
            } else {
                profile[s] = barrelRadius
            }
        }
        profile[0] = 0.0
        return GhostPenShape(
            style: style,
            isFlat: false,
            halfWidthRatio: barrelRadius,
            flatTipRatio: 0.0,
            lengthMultiplier: lengthMultiplier,
            radiusProfile: profile
        )
    }
}

/// RGBA color helper for hex strings such as "#2D3036".
public struct GhostPenRGBA: Sendable, Equatable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = max(0, min(1, r))
        self.g = max(0, min(1, g))
        self.b = max(0, min(1, b))
        self.a = max(0, min(1, a))
    }

    public static func fromHex(_ hex: String?, alpha: Double, fallback: String) -> GhostPenRGBA {
        if let parsed = parseHex(hex) {
            return GhostPenRGBA(r: parsed.r, g: parsed.g, b: parsed.b, a: alpha)
        }
        let fb = parseHex(fallback) ?? GhostPenRGBA(r: 0.18, g: 0.19, b: 0.21, a: 1.0)
        return GhostPenRGBA(r: fb.r, g: fb.g, b: fb.b, a: alpha)
    }

    public static func parseHex(_ hex: String?) -> GhostPenRGBA? {
        guard var s = hex?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let val = UInt32(s, radix: 16) else { return nil }
        return GhostPenRGBA(
            r: Double((val >> 16) & 0xFF) / 255.0,
            g: Double((val >> 8) & 0xFF) / 255.0,
            b: Double(val & 0xFF) / 255.0,
            a: 1.0
        )
    }

    public var hexString: String {
        let ri = Int((r * 255.0).rounded())
        let gi = Int((g * 255.0).rounded())
        let bi = Int((b * 255.0).rounded())
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    public var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
    }

    public func capShade() -> GhostPenRGBA {
        let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
        func mix(_ v: Double) -> Double {
            lum > 0.75 ? v * 0.88 : v + (1.0 - v) * 0.20
        }
        return GhostPenRGBA(r: mix(r), g: mix(g), b: mix(b), a: a)
    }
}

/// CoreGraphics renderer for the Ghost Pen virtual stylus.
/// Used both by the floating click-through overlay and by the live preview inside the Control Center.
public enum GhostPenPainter {
    public static let basePenLength: Double = 300.0
    public static let defaultPreviewTiltX: Double = 20.0
    public static let defaultPreviewTiltY: Double = -10.0

    private static let bodyEraser = GhostPenRGBA(r: 200.0 / 255.0, g: 110.0 / 255.0, b: 120.0 / 255.0, a: 1.0)
    private static let capEraser = GhostPenRGBA(r: 225.0 / 255.0, g: 150.0 / 255.0, b: 158.0 / 255.0, a: 1.0)
    private static let shadowColor = GhostPenRGBA(r: 0.0, g: 0.0, b: 0.0, a: 70.0 / 255.0)
    private static let accentColor = GhostPenRGBA(r: 60.0 / 255.0, g: 160.0 / 255.0, b: 1.0, a: 240.0 / 255.0)

    /// Computes the unit 3D axis vector from pen tip to tail in tablet space (x right, y toward user, z up).
    public static func axis(
        tiltXDegrees: Double,
        tiltYDegrees: Double,
        settings: GhostPenSettings,
        useFixedAngle: Bool,
        isLeftHanded: Bool = false
    ) -> (x: Double, y: Double, z: Double) {
        if useFixedAngle {
            let mirrorX: Double = (settings.flipTiltX != isLeftHanded) ? -1.0 : 1.0
            let mirrorY: Double = settings.flipTiltY ? -1.0 : 1.0
            let ux = tan(defaultPreviewTiltX * Double.pi / 180.0) * mirrorX
            let uy = tan(defaultPreviewTiltY * Double.pi / 180.0) * mirrorY
            let ul = hypot(ux, uy)
            let a = settings.manualTiltAngle * Double.pi / 180.0
            return (cos(a) * ux / ul, cos(a) * uy / ul, sin(a))
        }
        let clampedX = max(-80.0, min(80.0, tiltXDegrees))
        let clampedY = max(-80.0, min(80.0, tiltYDegrees))
        let ax = tan(clampedX * Double.pi / 180.0)
        let ay = tan(clampedY * Double.pi / 180.0)
        let n = sqrt(ax * ax + ay * ay + 1.0)
        return (ax / n, ay / n, 1.0 / n)
    }

    /// Computes required square canvas side (in points) so the pen, shadow, and hover lift never clip.
    public static func requiredOverlaySide(settings: GhostPenSettings) -> CGFloat {
        let scale = max(0.3, min(4.0, settings.scale))
        let shape = GhostPenShape.shape(for: settings.style)
        let len = basePenLength * scale * shape.lengthMultiplier
        let margin = shape.margin(scale: scale, length: len)
        let hover = max(0.0, min(40.0, settings.hoverLift))
        return CGFloat(ceil(2.0 * (len + hover + margin + 3.0 * scale)))
    }

    /// Draws the virtual pen into a top-down (flipped) CoreGraphics context with its tip contact point at (cx, cy).
    public static func paint(
        in ctx: CGContext,
        cx: CGFloat,
        cy: CGFloat,
        tiltXDegrees: Double,
        tiltYDegrees: Double,
        rotationDegrees: Double = 0.0,
        pressure: Double,
        lift: Double,
        isEraser: Bool,
        settings: GhostPenSettings,
        useFixedAngle: Bool,
        isLeftHanded: Bool = false,
        scale: Double,
        length: Double
    ) {
        let shape = GhostPenShape.shape(for: settings.style)
        let effectiveLength = length * shape.lengthMultiplier

        let (dx, dy, dz) = axis(
            tiltXDegrees: tiltXDegrees,
            tiltYDegrees: tiltYDegrees,
            settings: settings,
            useFixedAngle: useFixedAngle,
            isLeftHanded: isLeftHanded
        )

        let el = max(5.0, min(90.0, settings.cameraElevation)) * Double.pi / 180.0
        let sinEl = sin(el)
        let cosEl = cos(el)

        let axX = dx * effectiveLength
        let axY = (dy * sinEl - dz * cosEl) * effectiveLength
        let grX = dx * effectiveLength
        let grY = dy * effectiveLength

        let tipX = cx
        let tipY = cy - CGFloat(lift)
        let shadowOffset = CGFloat(3.0 * scale)

        let towardCamera = dy * cosEl + dz * sinEl

        ctx.saveGState()
        ctx.setShouldAntialias(true)
        ctx.setAllowsAntialiasing(true)

        // 1. Ground shadow projected onto the tablet plane
        if settings.showShadow {
            let (shadowPath, _) = shape.bodyPath(ax: grX, ay: grY, length: effectiveLength, foreshortenK: abs(dz))
            var shTransform = CGAffineTransform(
                a: 1.0, b: 0.0,
                c: 0.0, d: CGFloat(sinEl),
                tx: cx + shadowOffset, ty: cy + shadowOffset
            )
            if let placedShadow = shadowPath.copy(using: &shTransform) {
                ctx.setFillColor(shadowColor.cgColor)
                ctx.addPath(placedShadow)
                ctx.fillPath()
            }
        }

        // 2. Pen body, outline, and optional 3D tail cap
        // Apple Pencil presets default to authentic white & cool gray outline unless the user picks a custom color.
        let usesDefaultPalette = settings.fillHex.caseInsensitiveCompare(GhostPenSettings.defaultFillHex) == .orderedSame
            && settings.strokeHex.caseInsensitiveCompare(GhostPenSettings.defaultStrokeHex) == .orderedSame
        let bodyRGBA: GhostPenRGBA
        let strokeRGBA: GhostPenRGBA
        if settings.style.isApplePencil && usesDefaultPalette {
            let whiteHex = settings.style == .applePencil1 ? "#F8F9FB" : "#F1F2F5"
            bodyRGBA = GhostPenRGBA.fromHex(whiteHex, alpha: settings.fillOpacity, fallback: whiteHex)
            strokeRGBA = GhostPenRGBA.fromHex("#8E95A3", alpha: max(0.75, settings.strokeOpacity), fallback: "#8E95A3")
        } else {
            bodyRGBA = GhostPenRGBA.fromHex(settings.fillHex, alpha: settings.fillOpacity, fallback: GhostPenSettings.defaultFillHex)
            strokeRGBA = GhostPenRGBA.fromHex(settings.strokeHex, alpha: settings.strokeOpacity, fallback: GhostPenSettings.defaultStrokeHex)
        }

        let (penPath, capPath) = shape.bodyPath(ax: axX, ay: axY, length: effectiveLength, foreshortenK: abs(towardCamera))

        var place = CGAffineTransform(translationX: tipX, y: tipY)
        let placedPen = penPath.copy(using: &place) ?? penPath
        let placedCap = capPath?.copy(using: &place)

        let seeThrough = bodyRGBA.a < 0.999
        if seeThrough {
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }

        // Outer stroke (drawn first; body covers its inner half)
        ctx.setStrokeColor(strokeRGBA.cgColor)
        ctx.setLineWidth(CGFloat(max(2.6, 2.2 * scale)))
        ctx.setLineJoin(.round)
        ctx.addPath(placedPen)
        ctx.strokePath()

        // Body fill
        if seeThrough {
            ctx.setBlendMode(.copy)
        }
        let fillColor = isEraser
            ? GhostPenRGBA(r: bodyEraser.r, g: bodyEraser.g, b: bodyEraser.b, a: bodyRGBA.a)
            : bodyRGBA
        ctx.setFillColor(fillColor.cgColor)
        ctx.addPath(placedPen)
        ctx.fillPath()

        // Generation-specific Apple Pencil industrial details clipped cleanly to the pen silhouette
        if settings.style.isApplePencil {
            if seeThrough {
                ctx.setBlendMode(.normal)
            }
            drawApplePencilDetails(
                in: ctx,
                clipPath: placedPen,
                tipX: tipX,
                tipY: tipY,
                axX: axX,
                axY: axY,
                length: effectiveLength,
                barrelRadius: shape.halfWidthRatio * effectiveLength,
                style: settings.style,
                rotationDegrees: rotationDegrees,
                alpha: bodyRGBA.a,
                scale: scale
            )
        }

        // Tail end-face cap (3D styles when tail points toward camera)
        if let placedCap, towardCamera > 0.02 {
            let capColor = isEraser
                ? GhostPenRGBA(r: capEraser.r, g: capEraser.g, b: capEraser.b, a: bodyRGBA.a)
                : bodyRGBA.capShade()
            if seeThrough {
                ctx.setBlendMode(.copy)
            }
            ctx.setFillColor(capColor.cgColor)
            ctx.addPath(placedCap)
            ctx.fillPath()

            if seeThrough {
                ctx.setBlendMode(.normal)
            }
            ctx.setStrokeColor(strokeRGBA.cgColor)
            ctx.setLineWidth(CGFloat(max(1.0, 0.6 * scale)))
            ctx.setLineJoin(.miter)
            ctx.addPath(placedCap)
            ctx.strokePath()
        }

        if seeThrough {
            ctx.setBlendMode(.normal)
            ctx.endTransparencyLayer()
        }

        // 3. Contact pressure ring (suppressed automatically on Apple Pencil USB-C which has no pressure sensor)
        if settings.showPressureRing && settings.style.supportsHardwarePressure && pressure > 0.005 {
            let r = CGFloat((4.0 + pressure * 18.0) * scale)
            let ry = r * CGFloat(sinEl)
            let ringRect = CGRect(x: cx - r, y: cy - ry, width: 2.0 * r, height: 2.0 * ry)
            ctx.setStrokeColor(accentColor.cgColor)
            ctx.setLineWidth(2.0)
            ctx.strokeEllipse(in: ringRect)
        }

        // 4. Tip contact dot
        let dotR: CGFloat = 2.0
        ctx.setFillColor(accentColor.cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - dotR, y: cy - dotR, width: 2.0 * dotR, height: 2.0 * dotR))

        ctx.restoreGState()
    }

    private static func drawApplePencilDetails(
        in ctx: CGContext,
        clipPath: CGPath,
        tipX: CGFloat,
        tipY: CGFloat,
        axX: Double,
        axY: Double,
        length: Double,
        barrelRadius: Double,
        style: GhostPenStyle,
        rotationDegrees: Double,
        alpha: Double,
        scale: Double
    ) {
        let projLen = hypot(axX, axY)
        guard projLen > 6.0 else { return }

        let ux = axX / projLen
        let uy = axY / projLen
        // Perpendicular across barrel
        let px = -uy
        let py = ux

        func pt(t: Double, offset: Double) -> CGPoint {
            CGPoint(
                x: tipX + CGFloat(ux * projLen * t + px * offset),
                y: tipY + CGFloat(uy * projLen * t + py * offset)
            )
        }

        ctx.saveGState()
        ctx.addPath(clipPath)
        ctx.clip()

        let w = barrelRadius * 1.15

        // Subtle cylindrical shading along one side for 3D depth
        let shadeStart = pt(t: 0.09, offset: barrelRadius * 0.55)
        let shadeEnd = pt(t: 0.99, offset: barrelRadius * 0.55)
        ctx.setStrokeColor(GhostPenRGBA(r: 0.55, g: 0.58, b: 0.64, a: 0.18 * alpha).cgColor)
        ctx.setLineWidth(CGFloat(barrelRadius * 0.72))
        ctx.setLineCap(.butt)
        ctx.move(to: shadeStart)
        ctx.addLine(to: shadeEnd)
        ctx.strokePath()

        // Tip collar seam (where replaceable Apple Pencil tip meets body)
        ctx.setStrokeColor(GhostPenRGBA(r: 0.62, g: 0.65, b: 0.70, a: 0.55 * alpha).cgColor)
        ctx.setLineWidth(CGFloat(max(0.8, 0.9 * scale)))
        ctx.move(to: pt(t: 0.105, offset: -w))
        ctx.addLine(to: pt(t: 0.105, offset: w))
        ctx.strokePath()

        switch style {
        case .applePencil1:
            // Signature metallic silver ring near the magnetic cap (t = 0.875...0.912)
            let ringStart = 0.875
            let ringEnd = 0.912
            let band = CGMutablePath()
            band.move(to: pt(t: ringStart, offset: -w))
            band.addLine(to: pt(t: ringStart, offset: w))
            band.addLine(to: pt(t: ringEnd, offset: w))
            band.addLine(to: pt(t: ringEnd, offset: -w))
            band.closeSubpath()
            ctx.setFillColor(GhostPenRGBA(r: 0.72, g: 0.75, b: 0.80, a: 0.95 * alpha).cgColor)
            ctx.addPath(band)
            ctx.fillPath()

            // Crisp metallic edge lines on the silver ring
            ctx.setStrokeColor(GhostPenRGBA(r: 0.48, g: 0.51, b: 0.57, a: 0.85 * alpha).cgColor)
            ctx.setLineWidth(CGFloat(max(0.7, 0.8 * scale)))
            ctx.move(to: pt(t: ringStart, offset: -w))
            ctx.addLine(to: pt(t: ringStart, offset: w))
            ctx.move(to: pt(t: ringEnd, offset: -w))
            ctx.addLine(to: pt(t: ringEnd, offset: w))
            ctx.strokePath()

            // Glossy white specular highlight streak
            ctx.setStrokeColor(GhostPenRGBA(r: 1.0, g: 1.0, b: 1.0, a: 0.65 * alpha).cgColor)
            ctx.setLineWidth(CGFloat(max(1.2, barrelRadius * 0.24)))
            ctx.move(to: pt(t: 0.13, offset: -barrelRadius * 0.38))
            ctx.addLine(to: pt(t: 0.86, offset: -barrelRadius * 0.38))
            ctx.strokePath()

        case .applePencil2:
            // Matte flat magnetic edge highlight along the shaft (no metallic ring)
            ctx.setStrokeColor(GhostPenRGBA(r: 0.72, g: 0.74, b: 0.79, a: 0.42 * alpha).cgColor)
            ctx.setLineWidth(CGFloat(max(1.0, barrelRadius * 0.28)))
            ctx.move(to: pt(t: 0.14, offset: -barrelRadius * 0.30))
            ctx.addLine(to: pt(t: 0.93, offset: -barrelRadius * 0.30))
            ctx.strokePath()

        case .applePencilUSBC:
            // Recessed sliding cap seam + cool metallic collar near the USB-C tail (t = 0.855...0.885)
            let collarStart = 0.858
            let collarEnd = 0.884
            let band = CGMutablePath()
            band.move(to: pt(t: collarStart, offset: -w))
            band.addLine(to: pt(t: collarStart, offset: w))
            band.addLine(to: pt(t: collarEnd, offset: w))
            band.addLine(to: pt(t: collarEnd, offset: -w))
            band.closeSubpath()
            ctx.setFillColor(GhostPenRGBA(r: 0.76, g: 0.78, b: 0.82, a: 0.85 * alpha).cgColor)
            ctx.addPath(band)
            ctx.fillPath()

            ctx.setStrokeColor(GhostPenRGBA(r: 0.42, g: 0.45, b: 0.50, a: 0.80 * alpha).cgColor)
            ctx.setLineWidth(CGFloat(max(0.8, 0.9 * scale)))
            ctx.move(to: pt(t: collarStart, offset: -w))
            ctx.addLine(to: pt(t: collarStart, offset: w))
            ctx.strokePath()

            // Flat magnetic edge highlight
            ctx.setStrokeColor(GhostPenRGBA(r: 0.72, g: 0.74, b: 0.79, a: 0.38 * alpha).cgColor)
            ctx.setLineWidth(CGFloat(max(1.0, barrelRadius * 0.26)))
            ctx.move(to: pt(t: 0.14, offset: -barrelRadius * 0.30))
            ctx.addLine(to: pt(t: 0.84, offset: -barrelRadius * 0.30))
            ctx.strokePath()

        case .applePencilPro:
            // Matte flat magnetic edge highlight
            ctx.setStrokeColor(GhostPenRGBA(r: 0.72, g: 0.74, b: 0.79, a: 0.42 * alpha).cgColor)
            ctx.setLineWidth(CGFloat(max(1.0, barrelRadius * 0.28)))
            ctx.move(to: pt(t: 0.14, offset: -barrelRadius * 0.30))
            ctx.addLine(to: pt(t: 0.93, offset: -barrelRadius * 0.30))
            ctx.strokePath()

            // Subtle squeeze-zone micro-accent near lower barrel
            let squeezeDot = pt(t: 0.25, offset: -barrelRadius * 0.30)
            let sR = CGFloat(max(1.3, barrelRadius * 0.18))
            ctx.setFillColor(GhostPenRGBA(r: 0.35, g: 0.62, b: 0.98, a: 0.65 * alpha).cgColor)
            ctx.fillEllipse(in: CGRect(x: squeezeDot.x - sR, y: squeezeDot.y - sR, width: 2 * sR, height: 2 * sR))

            // Barrel-roll orientation indicator near upper barrel (moves laterally with rotationDegrees)
            let rad = rotationDegrees * Double.pi / 180.0
            let rollOffset = sin(rad) * barrelRadius * 0.65
            let rollPt = pt(t: 0.76, offset: rollOffset)
            let rR = CGFloat(max(1.5, barrelRadius * 0.22))
            ctx.setFillColor(GhostPenRGBA(r: 0.30, g: 0.56, b: 0.95, a: 0.85 * alpha).cgColor)
            ctx.fillEllipse(in: CGRect(x: rollPt.x - rR, y: rollPt.y - rR, width: 2 * rR, height: 2 * rR))

        case .digital, .sharp, .flat:
            break
        }

        ctx.restoreGState()
    }
}
