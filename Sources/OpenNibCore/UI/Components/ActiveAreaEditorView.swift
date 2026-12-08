import SwiftUI

/// Interactive visual active-area selector allowing drag-to-move and corner-handle drag-to-resize.
public struct ActiveAreaEditorView: View {
    @Binding var area: ActiveAreaRect
    let tabletAspect: Double
    let screenAspect: Double
    let forceProportions: Bool

    @State private var dragStartArea: ActiveAreaRect? = nil

    public init(
        area: Binding<ActiveAreaRect>,
        tabletAspect: Double,
        screenAspect: Double,
        forceProportions: Bool
    ) {
        self._area = area
        self.tabletAspect = max(0.5, tabletAspect)
        self.screenAspect = max(0.5, screenAspect)
        self.forceProportions = forceProportions
    }

    public var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            let rx = CGFloat(area.x) * w
            let ry = CGFloat(area.y) * h
            let rw = CGFloat(area.width) * w
            let rh = CGFloat(area.height) * h

            let effective = effectiveProportionArea()
            let ex = CGFloat(effective.x) * w
            let ey = CGFloat(effective.y) * h
            let ew = CGFloat(effective.width) * w
            let eh = CGFloat(effective.height) * h

            ZStack(alignment: .topLeading) {
                // Full tablet area background
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.secondary.opacity(0.35), lineWidth: 1)
                    )

                // User active area rectangle (draggable)
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.accentColor.opacity(0.16))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .stroke(Color.accentColor, lineWidth: 1.5)
                    )
                    .frame(width: max(12, rw), height: max(12, rh))
                    .offset(x: rx, y: ry)
                    .gesture(
                        DragGesture()
                            .onChanged { val in
                                let base = dragStartArea ?? area
                                if dragStartArea == nil { dragStartArea = base }
                                let dx = Double(val.translation.width / max(1, w))
                                let dy = Double(val.translation.height / max(1, h))
                                let newX = max(0.0, min(1.0 - base.width, base.x + dx))
                                let newY = max(0.0, min(1.0 - base.height, base.y + dy))
                                area = ActiveAreaRect(x: newX, y: newY, width: base.width, height: base.height)
                            }
                            .onEnded { _ in
                                dragStartArea = nil
                            }
                    )

                // Force-proportions effective inner preview
                if forceProportions {
                    Rectangle()
                        .stroke(Color.orange.opacity(0.85), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                        .frame(width: max(8, ew), height: max(8, eh))
                        .offset(x: ex, y: ey)
                        .allowsHitTesting(false)
                }

                // Bottom-right resize handle
                Circle()
                    .fill(Color.accentColor)
                    .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                    .frame(width: 14, height: 14)
                    .offset(x: rx + rw - 7, y: ry + rh - 7)
                    .gesture(
                        DragGesture()
                            .onChanged { val in
                                let base = dragStartArea ?? area
                                if dragStartArea == nil { dragStartArea = base }
                                let dw = Double(val.translation.width / max(1, w))
                                let dh = Double(val.translation.height / max(1, h))
                                let newW = max(0.15, min(1.0 - base.x, base.width + dw))
                                let newH = max(0.15, min(1.0 - base.y, base.height + dh))
                                area = ActiveAreaRect(x: base.x, y: base.y, width: newW, height: newH)
                            }
                            .onEnded { _ in
                                dragStartArea = nil
                            }
                    )
            }
        }
        .aspectRatio(CGFloat(tabletAspect), contentMode: .fit)
        .frame(maxWidth: 340, maxHeight: 200)
    }

    private func effectiveProportionArea() -> ActiveAreaRect {
        let currentAspect = (tabletAspect * area.width) / max(0.001, area.height)
        if currentAspect > screenAspect {
            let newW = area.width * (screenAspect / currentAspect)
            let delta = (area.width - newW) * 0.5
            return ActiveAreaRect(x: area.x + delta, y: area.y, width: newW, height: area.height)
        } else if currentAspect < screenAspect {
            let newH = area.height * (currentAspect / screenAspect)
            let delta = (area.height - newH) * 0.5
            return ActiveAreaRect(x: area.x, y: area.y + delta, width: area.width, height: newH)
        }
        return area
    }
}
