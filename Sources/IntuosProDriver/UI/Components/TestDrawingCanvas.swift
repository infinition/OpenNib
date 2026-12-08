import SwiftUI
import AppKit

/// Native NSView drawing pad that verifies end-to-end macOS NSEvent tablet pressure, tilt, eraser,
/// smooth 2-finger pan, and pinch-to-zoom directly through AppKit.
public struct TestDrawingCanvas: NSViewRepresentable {
    @Binding var clearTrigger: Int

    public init(clearTrigger: Binding<Int>) {
        self._clearTrigger = clearTrigger
    }

    public func makeNSView(context: Context) -> TabletTestNSView {
        TabletTestNSView()
    }

    public func updateNSView(_ nsView: TabletTestNSView, context: Context) {
        if context.coordinator.lastClearTrigger != clearTrigger {
            context.coordinator.lastClearTrigger = clearTrigger
            nsView.clearStrokes()
        }
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(lastClearTrigger: clearTrigger)
    }

    public final class Coordinator {
        var lastClearTrigger: Int
        init(lastClearTrigger: Int) { self.lastClearTrigger = lastClearTrigger }
    }
}

public final class TabletTestNSView: NSView {
    private struct StrokeSegment {
        let from: CGPoint
        let to: CGPoint
        let pressure: CGFloat
        let isEraser: Bool
        let tilt: NSPoint
    }

    private var segments: [StrokeSegment] = []
    private var lastPoint: CGPoint?
    private var currentIsEraser: Bool = false
    private var canvasScale: CGFloat = 1.0
    private var canvasOffset: CGPoint = .zero
    private var lastPressureRead: Float = 0
    private var lastTiltRead: NSPoint = .zero

    public override var acceptsFirstResponder: Bool { true }
    public override var isFlipped: Bool { true }

    public func clearStrokes() {
        segments.removeAll()
        canvasScale = 1.0
        canvasOffset = .zero
        needsDisplay = true
    }

    public override func tabletProximity(with event: NSEvent) {
        currentIsEraser = (event.pointingDeviceType == .eraser)
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.subtype == .tabletProximity {
            currentIsEraser = (event.pointingDeviceType == .eraser)
        }
        let pt = viewToCanvas(convert(event.locationInWindow, from: nil))
        lastPoint = pt
        lastPressureRead = event.pressure
        lastTiltRead = event.tilt
        let p = max(0.05, CGFloat(event.pressure))
        segments.append(StrokeSegment(from: pt, to: pt, pressure: p, isEraser: currentIsEraser, tilt: event.tilt))
        needsDisplay = true
    }

    public override func mouseDragged(with event: NSEvent) {
        let pt = viewToCanvas(convert(event.locationInWindow, from: nil))
        let prev = lastPoint ?? pt
        lastPoint = pt
        lastPressureRead = event.pressure
        lastTiltRead = event.tilt
        let p = max(0.05, CGFloat(event.pressure))
        segments.append(StrokeSegment(from: prev, to: pt, pressure: p, isEraser: currentIsEraser, tilt: event.tilt))
        if segments.count > 4000 {
            segments.removeFirst(500)
        }
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        lastPoint = nil
    }

    public override func magnify(with event: NSEvent) {
        canvasScale = max(0.4, min(4.0, canvasScale + event.magnification))
        needsDisplay = true
    }

    public override func scrollWheel(with event: NSEvent) {
        canvasOffset.x += event.scrollingDeltaX
        canvasOffset.y += event.scrollingDeltaY
        needsDisplay = true
    }

    private func viewToCanvas(_ pt: CGPoint) -> CGPoint {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        return CGPoint(
            x: (pt.x - center.x - canvasOffset.x) / canvasScale + center.x,
            y: (pt.y - center.y - canvasOffset.y) / canvasScale + center.y
        )
    }

    public override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        let bg = NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10)
        bg.fill()

        NSColor.separatorColor.setStroke()
        bg.lineWidth = 1
        bg.stroke()

        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        ctx.translateBy(x: center.x + canvasOffset.x, y: center.y + canvasOffset.y)
        ctx.scaleBy(x: canvasScale, y: canvasScale)
        ctx.translateBy(x: -center.x, y: -center.y)

        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        for seg in segments {
            let lineWidth = max(1.0, seg.pressure * 16.0)
            let color: NSColor = seg.isEraser
                ? NSColor.systemPink.withAlphaComponent(0.75)
                : NSColor.controlAccentColor.withAlphaComponent(0.35 + seg.pressure * 0.65)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.beginPath()
            ctx.move(to: seg.from)
            ctx.addLine(to: seg.to)
            ctx.strokePath()
        }
        ctx.restoreGState()

        // Live HUD readout inside test pad corner
        let statusText = String(format: "P: %.2f  Tilt: (%.2f, %.2f)  Zoom: %.0f%%",
                                lastPressureRead, lastTiltRead.x, lastTiltRead.y, canvasScale * 100)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        (statusText as NSString).draw(at: NSPoint(x: 10, y: bounds.height - 20), withAttributes: attrs)
    }
}
