#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Generates a crisp Apple-HIG macOS AppIcon.iconset (16px to 1024px) for AsrCloner.
// Usage: swift scripts/generate_icon.swift <output_iconset_dir>

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output_iconset_dir>\n", stderr)
    exit(2)
}

let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> NSImage {
    let size = NSSize(width: pixelSize, height: pixelSize)
    let image = NSImage(size: size)
    image.lockFocus()

    guard let ctx = NSGraphicsContext.current?.cgContext else {
        image.unlockFocus()
        return image
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // Normalize coordinate system to 1024x1024 (origin bottom-left)
    let scale = CGFloat(pixelSize) / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    // 1. macOS Big Sur+ Squircle Base (824x824 centered inside 1024x1024)
    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tileRadius: CGFloat = 186
    let tilePath = CGPath(roundedRect: tileRect, cornerWidth: tileRadius, cornerHeight: tileRadius, transform: nil)

    // Outer ambient shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -22),
        blur: 42,
        color: NSColor(calibratedRed: 0.02, green: 0.08, blue: 0.22, alpha: 0.42).cgColor
    )
    ctx.addPath(tilePath)
    ctx.setFillColor(NSColor(calibratedRed: 0.06, green: 0.16, blue: 0.38, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle for background gradients
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()

    // Main deep sapphire -> vivid azure gradient
    let bgColors = [
        NSColor(calibratedRed: 0.05, green: 0.14, blue: 0.34, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.08, green: 0.30, blue: 0.64, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.11, green: 0.56, blue: 0.86, alpha: 1.0).cgColor
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.52, 1.0]) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: 512, y: 100),
            end: CGPoint(x: 512, y: 924),
            options: []
        )
    }

    // Subtle top-left cyan glow (startRadius = 0 so there is no inner circle artifact)
    let glowColors = [
        NSColor(calibratedRed: 0.36, green: 0.84, blue: 1.0, alpha: 0.30).cgColor,
        NSColor(calibratedRed: 0.36, green: 0.84, blue: 1.0, alpha: 0.0).cgColor
    ] as CFArray
    if let glowGrad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glowGrad,
            startCenter: CGPoint(x: 340, y: 810),
            startRadius: 0,
            endCenter: CGPoint(x: 340, y: 810),
            endRadius: 540,
            options: []
        )
    }

    // Subtle geometric grid lines for precision engineering feel
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.05).cgColor)
    ctx.setLineWidth(2)
    for offset in stride(from: 180.0, through: 860.0, by: 110.0) {
        ctx.move(to: CGPoint(x: 100, y: offset))
        ctx.addLine(to: CGPoint(x: 924, y: offset))
        ctx.move(to: CGPoint(x: offset, y: 100))
        ctx.addLine(to: CGPoint(x: offset, y: 924))
    }
    ctx.strokePath()

    ctx.restoreGState()

    // Crisp inner glass rim highlight
    ctx.saveGState()
    let rimRect = tileRect.insetBy(dx: 3, dy: 3)
    let rimPath = CGPath(roundedRect: rimRect, cornerWidth: tileRadius - 3, cornerHeight: tileRadius - 3, transform: nil)
    ctx.addPath(rimPath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.24).cgColor)
    ctx.setLineWidth(4)
    ctx.strokePath()
    ctx.restoreGState()

    // 2. Back Drive Silhouette (Represents Cloned Target Volume)
    let backDriveRect = CGRect(x: 274, y: 406, width: 492, height: 320)
    let backDrivePath = CGPath(roundedRect: backDriveRect, cornerWidth: 54, cornerHeight: 54, transform: nil)
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -14),
        blur: 24,
        color: NSColor(calibratedRed: 0.01, green: 0.07, blue: 0.20, alpha: 0.35).cgColor
    )
    ctx.addPath(backDrivePath)
    ctx.setFillColor(NSColor(calibratedRed: 0.72, green: 0.87, blue: 0.98, alpha: 0.34).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(backDrivePath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.42).cgColor)
    ctx.setLineWidth(4)
    ctx.strokePath()
    ctx.restoreGState()

    // 3. Front Machined Silver/White SSD Drive (Represents Source / Bootable Volume)
    let frontDriveRect = CGRect(x: 224, y: 292, width: 520, height: 344)
    let frontDrivePath = CGPath(roundedRect: frontDriveRect, cornerWidth: 58, cornerHeight: 58, transform: nil)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -20),
        blur: 32,
        color: NSColor(calibratedRed: 0.01, green: 0.06, blue: 0.18, alpha: 0.45).cgColor
    )
    ctx.addPath(frontDrivePath)
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Gradient metallic body for front SSD
    ctx.saveGState()
    ctx.addPath(frontDrivePath)
    ctx.clip()

    let bodyColors = [
        NSColor(calibratedRed: 0.84, green: 0.89, blue: 0.95, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.95, green: 0.97, blue: 0.99, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 1.00, green: 1.00, blue: 1.00, alpha: 1.0).cgColor
    ] as CFArray
    if let bodyGrad = CGGradient(colorsSpace: colorSpace, colors: bodyColors, locations: [0.0, 0.48, 1.0]) {
        ctx.drawLinearGradient(
            bodyGrad,
            start: CGPoint(x: 484, y: 292),
            end: CGPoint(x: 484, y: 636),
            options: []
        )
    }

    // Bottom dark metallic bezel strip of the SSD
    let bezelRect = CGRect(x: 224, y: 292, width: 520, height: 92)
    let bezelColors = [
        NSColor(calibratedRed: 0.10, green: 0.18, blue: 0.30, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.17, green: 0.27, blue: 0.42, alpha: 1.0).cgColor
    ] as CFArray
    if let bezelGrad = CGGradient(colorsSpace: colorSpace, colors: bezelColors, locations: [0.0, 1.0]) {
        ctx.saveGState()
        ctx.clip(to: bezelRect)
        ctx.drawLinearGradient(
            bezelGrad,
            start: CGPoint(x: 484, y: 292),
            end: CGPoint(x: 484, y: 384),
            options: []
        )
        ctx.restoreGState()
    }

    // Drive slot accent on bezel
    let slotRect = CGRect(x: 282, y: 330, width: 220, height: 18)
    let slotPath = CGPath(roundedRect: slotRect, cornerWidth: 9, cornerHeight: 9, transform: nil)
    ctx.addPath(slotPath)
    ctx.setFillColor(NSColor(calibratedRed: 0.05, green: 0.10, blue: 0.18, alpha: 0.9).cgColor)
    ctx.fillPath()

    // Glowing cyan LED dot on SSD bezel (clear of the bottom-right checkmark badge)
    let ledRect = CGRect(x: 586, y: 328, width: 22, height: 22)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 12, color: NSColor(calibratedRed: 0.20, green: 0.92, blue: 0.72, alpha: 0.95).cgColor)
    ctx.setFillColor(NSColor(calibratedRed: 0.22, green: 0.94, blue: 0.68, alpha: 1.0).cgColor)
    ctx.fillEllipse(in: ledRect)
    ctx.restoreGState()

    ctx.restoreGState()

    // 4. Center Dual Replication Arcs (Symbolizing Block-Level Cloning)
    let center = CGPoint(x: 484, y: 508)
    let arcRadius: CGFloat = 78
    let strokeWidth: CGFloat = 24

    func drawCurvedArrow(startAngle: CGFloat, endAngle: CGFloat, color: NSColor) {
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(strokeWidth)
        ctx.setLineCap(.round)

        // End the arc stroke slightly before the arrowhead tip so the triangle meets seamlessly
        let strokeEnd = endAngle + 0.14
        ctx.addArc(center: center, radius: arcRadius, startAngle: startAngle, endAngle: strokeEnd, clockwise: true)
        ctx.strokePath()

        // Crisp symmetric arrowhead aligned with clockwise tangent at endAngle
        let baseCenter = CGPoint(
            x: center.x + arcRadius * cos(strokeEnd),
            y: center.y + arcRadius * sin(strokeEnd)
        )
        let tx = sin(endAngle)
        let ty = -cos(endAngle)
        let nx = cos(endAngle)
        let ny = sin(endAngle)

        let tipLen: CGFloat = 34
        let backLen: CGFloat = 12
        let wing: CGFloat = 29

        let pTip = CGPoint(x: baseCenter.x + tx * tipLen, y: baseCenter.y + ty * tipLen)
        let pLeft = CGPoint(x: baseCenter.x - tx * backLen + nx * wing, y: baseCenter.y - ty * backLen + ny * wing)
        let pRight = CGPoint(x: baseCenter.x - tx * backLen - nx * wing, y: baseCenter.y - ty * backLen - ny * wing)

        ctx.setFillColor(color.cgColor)
        ctx.beginPath()
        ctx.move(to: pTip)
        ctx.addLine(to: pLeft)
        ctx.addLine(to: pRight)
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
    }

    drawCurvedArrow(
        startAngle: CGFloat.pi * 0.88,
        endAngle: CGFloat.pi * 0.14,
        color: NSColor(calibratedRed: 0.08, green: 0.44, blue: 0.88, alpha: 1.0)
    )
    drawCurvedArrow(
        startAngle: -CGFloat.pi * 0.12,
        endAngle: -CGFloat.pi * 0.86,
        color: NSColor(calibratedRed: 0.07, green: 0.64, blue: 0.78, alpha: 1.0)
    )

    // 5. Verified Bootable Checkmark Badge (Bottom-Right)
    let badgeCenter = CGPoint(x: 738, y: 274)
    let badgeRadius: CGFloat = 96
    let badgeRect = CGRect(
        x: badgeCenter.x - badgeRadius,
        y: badgeCenter.y - badgeRadius,
        width: badgeRadius * 2,
        height: badgeRadius * 2
    )

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -10),
        blur: 22,
        color: NSColor(calibratedRed: 0.02, green: 0.14, blue: 0.10, alpha: 0.45).cgColor
    )
    let badgePath = CGPath(ellipseIn: badgeRect, transform: nil)
    ctx.addPath(badgePath)
    ctx.clip()

    let badgeColors = [
        NSColor(calibratedRed: 0.07, green: 0.64, blue: 0.42, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.16, green: 0.82, blue: 0.54, alpha: 1.0).cgColor
    ] as CFArray
    if let badgeGrad = CGGradient(colorsSpace: colorSpace, colors: badgeColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            badgeGrad,
            start: CGPoint(x: badgeCenter.x, y: badgeRect.minY),
            end: CGPoint(x: badgeCenter.x, y: badgeRect.maxY),
            options: []
        )
    }
    ctx.restoreGState()

    // White ring around badge
    ctx.saveGState()
    ctx.addPath(CGPath(ellipseIn: badgeRect.insetBy(dx: 4, dy: 4), transform: nil))
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
    ctx.setLineWidth(8)
    ctx.strokePath()
    ctx.restoreGState()

    // Crisp white checkmark inside badge
    ctx.saveGState()
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineWidth(24)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: badgeCenter.x - 42, y: badgeCenter.y - 2))
    ctx.addLine(to: CGPoint(x: badgeCenter.x - 10, y: badgeCenter.y - 34))
    ctx.addLine(to: CGPoint(x: badgeCenter.x + 48, y: badgeCenter.y + 34))
    ctx.strokePath()
    ctx.restoreGState()

    image.unlockFocus()
    return image
}

func savePNG(_ image: NSImage, pixelSize: Int, to url: URL) throws {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "IconGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
    }
    rep.size = NSSize(width: pixelSize, height: pixelSize)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try pngData.write(to: url)
}

let specs: [(filename: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for spec in specs {
    let img = renderIcon(pixelSize: spec.pixels)
    let dest = iconsetURL.appendingPathComponent(spec.filename)
    try savePNG(img, pixelSize: spec.pixels, to: dest)
}

print("Generated iconset at \(iconsetURL.path)")
