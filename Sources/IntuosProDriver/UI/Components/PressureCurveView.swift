import SwiftUI

public struct PressureCurveView: View {
    var settings: PressureSettings
    var liveRawNormalized: Double
    var liveCurved: Double

    public init(settings: PressureSettings, liveRawNormalized: Double, liveCurved: Double) {
        self.settings = settings
        self.liveRawNormalized = liveRawNormalized
        self.liveCurved = liveCurved
    }

    public var body: some View {
        Canvas { ctx, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 8)

            // Grid
            var grid = Path()
            for i in 0...4 {
                let f = CGFloat(i) / 4.0
                let x = rect.minX + rect.width * f
                let y = rect.minY + rect.height * f
                grid.move(to: CGPoint(x: x, y: rect.minY))
                grid.addLine(to: CGPoint(x: x, y: rect.maxY))
                grid.move(to: CGPoint(x: rect.minX, y: y))
                grid.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            ctx.stroke(grid, with: .color(.secondary.opacity(0.18)), lineWidth: 1)

            // Linear reference diagonal
            var diag = Path()
            diag.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            diag.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            ctx.stroke(diag, with: .color(.secondary.opacity(0.3)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

            // Evaluated pressure curve
            var curve = Path()
            let steps = 80
            for i in 0...steps {
                let xNorm = Double(i) / Double(steps)
                let yNorm = PressureCurve.evaluate(normalized: xNorm, settings: settings)
                let pt = CGPoint(
                    x: rect.minX + CGFloat(xNorm) * rect.width,
                    y: rect.maxY - CGFloat(yNorm) * rect.height
                )
                if i == 0 {
                    curve.move(to: pt)
                } else {
                    curve.addLine(to: pt)
                }
            }
            ctx.stroke(curve, with: .color(.accentColor), lineWidth: 2.5)

            // Live pressure dot
            if liveRawNormalized > 0.001 {
                let dotPt = CGPoint(
                    x: rect.minX + CGFloat(liveRawNormalized) * rect.width,
                    y: rect.maxY - CGFloat(liveCurved) * rect.height
                )
                let dotRect = CGRect(x: dotPt.x - 5, y: dotPt.y - 5, width: 10, height: 10)
                ctx.fill(Path(ellipseIn: dotRect), with: .color(.orange))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
        )
        .frame(height: 130)
    }
}
