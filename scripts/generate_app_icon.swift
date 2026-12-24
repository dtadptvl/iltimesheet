#!/usr/bin/env swift
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Generates a flat, minimal, razor-sharp 1024x1024 iOS app icon for IL Timesheet:
// Deep navy background (#0E2744), clean white clock face combined with a checkmark, no text.

let outputPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "App/ILTimesheet/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"

let size = 1024
let width = size
let height = size

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
guard let ctx = CGContext(
    data: nil,
    width: width,
    height: height,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fputs("Failed to create CGContext\n", stderr)
    exit(1)
}

ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

// 1. Flat deep navy background (#0E2744) — iOS applies its own squircle mask
ctx.setFillColor(CGColor(srgbRed: 14.0/255.0, green: 39.0/255.0, blue: 68.0/255.0, alpha: 1.0))
ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

// Center of clock slightly shifted up-left for visual balance with the checkmark badge
let cx: CGFloat = 512
let cy: CGFloat = 520
let radius: CGFloat = 290
let strokeWidth: CGFloat = 54

let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
let navy = CGColor(srgbRed: 14.0/255.0, green: 39.0/255.0, blue: 68.0/255.0, alpha: 1)

// 2. Clock ring with a clean open arc on the bottom-right (for integrated checkmark)
// In CoreGraphics (origin bottom-left): 0 rad is 3 o'clock, +pi/2 is 12 o'clock, -pi/4 is 4:30.
ctx.saveGState()
ctx.setStrokeColor(white)
ctx.setLineWidth(strokeWidth)
ctx.setLineCap(.round)
// Draw arc from -15 deg counter-clockwise around to -78 deg (leaving bottom-right open)
let startAngle: CGFloat = -12.0 * .pi / 180.0
let endAngle: CGFloat = 278.0 * .pi / 180.0
ctx.addArc(center: CGPoint(x: cx, y: cy), radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
ctx.strokePath()

// 3. Clock hands (12 o'clock vertical minute hand + ~2:15 hour hand, rounded caps)
ctx.setStrokeColor(white)
ctx.setLineWidth(strokeWidth)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)

ctx.move(to: CGPoint(x: cx, y: cy + 168)) // 12 o'clock
ctx.addLine(to: CGPoint(x: cx, y: cy))    // center pivot
ctx.addLine(to: CGPoint(x: cx + 118, y: cy + 62)) // ~2 o'clock
ctx.strokePath()

// Center pivot dot
ctx.setFillColor(white)
ctx.fillEllipse(in: CGRect(x: cx - 28, y: cy - 28, width: 56, height: 56))
ctx.restoreGState()

// 4. Clean bold white checkmark integrated into the lower-right break of the clock ring
ctx.saveGState()
// Subtle navy knockout around checkmark for crisp separation
let checkP1 = CGPoint(x: cx + 78, y: cy - 175)
let checkP2 = CGPoint(x: cx + 158, y: cy - 252)
let checkP3 = CGPoint(x: cx + 312, y: cy - 88)

ctx.setStrokeColor(navy)
ctx.setLineWidth(strokeWidth + 46)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.move(to: checkP1)
ctx.addLine(to: checkP2)
ctx.addLine(to: checkP3)
ctx.strokePath()

ctx.setStrokeColor(white)
ctx.setLineWidth(strokeWidth)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.move(to: checkP1)
ctx.addLine(to: checkP2)
ctx.addLine(to: checkP3)
ctx.strokePath()
ctx.restoreGState()

guard let cgImage = ctx.makeImage() else {
    fputs("Failed to render CGImage\n", stderr)
    exit(1)
}

let outURL = URL(fileURLWithPath: outputPath)
try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

guard let dest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    fputs("Failed to create image destination\n", stderr)
    exit(1)
}
CGImageDestinationAddImage(dest, cgImage, nil)
if !CGImageDestinationFinalize(dest) {
    fputs("Failed to write PNG\n", stderr)
    exit(1)
}
print("Generated app icon at \(outURL.path)")
