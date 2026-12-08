#!/usr/bin/env swift
import Foundation
import AppKit
import CoreGraphics

let args = CommandLine.arguments
let outPNG = args.count > 1 ? args[1] : "icon_1024.png"

let size = 1024
let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fatalError("Failed to create CGContext")
}

let rect = CGRect(x: 0, y: 0, width: size, height: size)
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

// macOS squircle-like rounded background
let insetRect = rect.insetBy(dx: 72, dy: 72)
let bgPath = CGPath(roundedRect: insetRect, cornerWidth: 196, cornerHeight: 196, transform: nil)
ctx.saveGState()
ctx.addPath(bgPath)
ctx.clip()

// Dark slate gradient background
let gradColors = [
    CGColor(red: 0.11, green: 0.13, blue: 0.18, alpha: 1.0),
    CGColor(red: 0.06, green: 0.07, blue: 0.11, alpha: 1.0)
] as CFArray
if let grad = CGGradient(colorsSpace: colorSpace, colors: gradColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: CGFloat(size)), end: CGPoint(x: CGFloat(size), y: 0), options: [])
}
ctx.restoreGState()

// Subtle outer border
ctx.saveGState()
ctx.addPath(bgPath)
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.14))
ctx.setLineWidth(6)
ctx.strokePath()
ctx.restoreGState()

// Tablet body rectangle inside icon
let tabRect = CGRect(x: 185, y: 270, width: 654, height: 430)
let tabPath = CGPath(roundedRect: tabRect, cornerWidth: 34, cornerHeight: 34, transform: nil)
ctx.saveGState()
ctx.addPath(tabPath)
ctx.setFillColor(CGColor(red: 0.16, green: 0.18, blue: 0.24, alpha: 1.0))
ctx.fillPath()
ctx.addPath(tabPath)
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
ctx.setLineWidth(5)
ctx.strokePath()
ctx.restoreGState()

// Touch Ring on left side of tablet
let ringCenter = CGPoint(x: 272, y: 485)
ctx.saveGState()
ctx.setStrokeColor(CGColor(red: 0.45, green: 0.50, blue: 0.60, alpha: 0.55))
ctx.setLineWidth(14)
ctx.addArc(center: ringCenter, radius: 46, startAngle: 0, endAngle: .pi * 2, clockwise: false)
ctx.strokePath()

// Active cyan LED quadrant on Touch Ring
ctx.setFillColor(CGColor(red: 0.22, green: 0.78, blue: 0.96, alpha: 1.0))
ctx.addArc(center: CGPoint(x: ringCenter.x - 24, y: ringCenter.y + 24), radius: 8, startAngle: 0, endAngle: .pi * 2, clockwise: false)
ctx.fillPath()

// Center ring button
ctx.setFillColor(CGColor(red: 0.24, green: 0.27, blue: 0.35, alpha: 1.0))
ctx.addArc(center: ringCenter, radius: 18, startAngle: 0, endAngle: .pi * 2, clockwise: false)
ctx.fillPath()
ctx.restoreGState()

// ExpressKeys (3 above ring, 3 below ring)
ctx.saveGState()
ctx.setFillColor(CGColor(red: 0.28, green: 0.31, blue: 0.40, alpha: 0.9))
for dy in [88.0, 122.0, 156.0, -108.0, -142.0, -176.0] {
    let kRect = CGRect(x: 242, y: ringCenter.y + dy, width: 60, height: 18)
    let kPath = CGPath(roundedRect: kRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
    ctx.addPath(kPath)
    ctx.fillPath()
}
ctx.restoreGState()

// Active area crop marks (4 glowing corners)
let areaRect = CGRect(x: 356, y: 326, width: 432, height: 318)
ctx.saveGState()
ctx.setStrokeColor(CGColor(red: 0.22, green: 0.78, blue: 0.96, alpha: 0.85))
ctx.setLineWidth(7)
ctx.setLineCap(.round)
let cl: CGFloat = 28
let corners: [(CGPoint, CGPoint, CGPoint)] = [
    (CGPoint(x: areaRect.minX, y: areaRect.minY + cl), CGPoint(x: areaRect.minX, y: areaRect.minY), CGPoint(x: areaRect.minX + cl, y: areaRect.minY)),
    (CGPoint(x: areaRect.maxX - cl, y: areaRect.minY), CGPoint(x: areaRect.maxX, y: areaRect.minY), CGPoint(x: areaRect.maxX, y: areaRect.minY + cl)),
    (CGPoint(x: areaRect.minX, y: areaRect.maxY - cl), CGPoint(x: areaRect.minX, y: areaRect.maxY), CGPoint(x: areaRect.minX + cl, y: areaRect.maxY)),
    (CGPoint(x: areaRect.maxX - cl, y: areaRect.maxY), CGPoint(x: areaRect.maxX, y: areaRect.maxY), CGPoint(x: areaRect.maxX, y: areaRect.maxY - cl))
]
for (p1, p2, p3) in corners {
    ctx.move(to: p1)
    ctx.addLine(to: p2)
    ctx.addLine(to: p3)
}
ctx.strokePath()
ctx.restoreGState()

// Pressure stroke curve on the active area
ctx.saveGState()
ctx.setStrokeColor(CGColor(red: 0.22, green: 0.78, blue: 0.96, alpha: 0.95))
ctx.setLineCap(.round)
ctx.setLineWidth(14)
ctx.move(to: CGPoint(x: 425, y: 410))
ctx.addCurve(to: CGPoint(x: 615, y: 470), control1: CGPoint(x: 490, y: 540), control2: CGPoint(x: 540, y: 370))
ctx.strokePath()
ctx.restoreGState()

// Diagonal Wacom-style stylus hovering over the active area
ctx.saveGState()
ctx.translateBy(x: 645, y: 515)
ctx.rotate(by: -.pi / 4.2)

// Stylus body
let penBody = CGRect(x: -18, y: -18, width: 320, height: 36)
let penPath = CGPath(roundedRect: penBody, cornerWidth: 16, cornerHeight: 16, transform: nil)
ctx.addPath(penPath)
ctx.setFillColor(CGColor(red: 0.92, green: 0.94, blue: 0.98, alpha: 1.0))
ctx.fillPath()

// Stylus grip band + side switch
let gripRect = CGRect(x: 34, y: -20, width: 112, height: 40)
ctx.addPath(CGPath(roundedRect: gripRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
ctx.setFillColor(CGColor(red: 0.20, green: 0.23, blue: 0.30, alpha: 1.0))
ctx.fillPath()

let switchRect = CGRect(x: 64, y: -7, width: 52, height: 14)
ctx.addPath(CGPath(roundedRect: switchRect, cornerWidth: 6, cornerHeight: 6, transform: nil))
ctx.setFillColor(CGColor(red: 0.22, green: 0.78, blue: 0.96, alpha: 1.0))
ctx.fillPath()

// Stylus tip cone
ctx.move(to: CGPoint(x: -14, y: -15))
ctx.addLine(to: CGPoint(x: -64, y: 0))
ctx.addLine(to: CGPoint(x: -14, y: 15))
ctx.closePath()
ctx.setFillColor(CGColor(red: 0.22, green: 0.78, blue: 0.96, alpha: 1.0))
ctx.fillPath()

// Eraser cap
let eraserRect = CGRect(x: 288, y: -15, width: 22, height: 30)
ctx.addPath(CGPath(roundedRect: eraserRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
ctx.setFillColor(CGColor(red: 0.92, green: 0.42, blue: 0.56, alpha: 1.0))
ctx.fillPath()

ctx.restoreGState()

guard let cgImg = ctx.makeImage() else { fatalError("Failed to create image") }
let rep = NSBitmapImageRep(cgImage: cgImg)
guard let pngData = rep.representation(using: .png, properties: [:]) else { fatalError("Failed to encode PNG") }
try pngData.write(to: URL(fileURLWithPath: outPNG))
print("Generated icon PNG: \(outPNG)")
