// Draws the app icon and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift
// A diagonal USB stick with a vivid blue-violet body and a polished connector on a light
// squircle. Three colour bands on the body stand for several systems on one drive.
import AppKit
import CoreGraphics

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let out = root.appendingPathComponent("Resources")
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
}

func rounded(_ r: CGRect, _ c: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: c, cornerHeight: c, transform: nil) }

func fill(_ ctx: CGContext, _ path: CGPath, _ colors: [CGColor], from a: CGPoint, to b: CGPoint) {
    ctx.saveGState(); ctx.addPath(path); ctx.clip()
    ctx.drawLinearGradient(gradient(colors), start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

func draw(_ ctx: CGContext, _ s: CGFloat) {
    ctx.scaleBy(x: s / 1024, y: s / 1024)

    // Background: light squircle, white at the top fading to a cool grey.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = rounded(body, 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: rgb(0x000000, 0.3))
    ctx.addPath(squircle); ctx.setFillColor(rgb(0xF1F4F9)); ctx.fillPath()
    ctx.restoreGState()
    fill(ctx, squircle, [rgb(0xFFFFFF), rgb(0xE6EBF3)], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))
    ctx.addPath(rounded(body.insetBy(dx: 1, dy: 1), 184)); ctx.setStrokeColor(rgb(0x000000, 0.08)); ctx.setLineWidth(2); ctx.strokePath()

    // The stick, rotated 45° with its connector to the top right.
    ctx.saveGState()
    ctx.translateBy(x: 500, y: 500); ctx.rotate(by: -.pi / 4)

    // Connector.
    let shell = rounded(CGRect(x: -92, y: 190, width: 184, height: 190), 16)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 8, height: -14), blur: 22, color: rgb(0x1E293B, 0.3))
    ctx.addPath(shell); ctx.setFillColor(rgb(0xC9D0DB)); ctx.fillPath()
    ctx.restoreGState()
    fill(ctx, shell, [rgb(0x8C96A8), rgb(0xDDE2EA), rgb(0xFFFFFF), rgb(0xC5CCD8), rgb(0x7F899C)],
         from: CGPoint(x: -92, y: 0), to: CGPoint(x: 92, y: 0))
    ctx.addPath(shell); ctx.setStrokeColor(rgb(0x5B6577, 0.5)); ctx.setLineWidth(2); ctx.strokePath()
    for x in [-54.0, 18.0] {
        fill(ctx, rounded(CGRect(x: x, y: 290, width: 36, height: 40), 6), [rgb(0x1E2533), rgb(0x3A4458)],
             from: CGPoint(x: 0, y: 330), to: CGPoint(x: 0, y: 290))
    }

    // Body.
    let stick = rounded(CGRect(x: -140, y: -330, width: 280, height: 540), 80)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 14, height: -26), blur: 44, color: rgb(0x312E81, 0.4))
    ctx.addPath(stick); ctx.setFillColor(rgb(0x4F46E5)); ctx.fillPath()
    ctx.restoreGState()
    fill(ctx, stick, [rgb(0x38BDF8), rgb(0x6366F1), rgb(0x9333EA)], from: CGPoint(x: -140, y: 210), to: CGPoint(x: 140, y: -330))
    // Sheen along the left edge and a soft top highlight.
    fill(ctx, stick, [rgb(0xFFFFFF, 0.35), rgb(0xFFFFFF, 0), rgb(0xFFFFFF, 0), rgb(0x000000, 0.12)],
         from: CGPoint(x: -140, y: 0), to: CGPoint(x: 140, y: 0))
    ctx.addPath(rounded(CGRect(x: -138.5, y: -328.5, width: 277, height: 537), 78.5))
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.35)); ctx.setLineWidth(3); ctx.strokePath()

    // Three white bands: partitions.
    for (i, y) in [70.0, -20.0, -110.0].enumerated() {
        let band = rounded(CGRect(x: -84, y: y, width: 168, height: 46), 23)
        ctx.addPath(band); ctx.setFillColor(rgb(0xFFFFFF, [0.95, 0.75, 0.55][i])); ctx.fillPath()
    }
    // Lanyard hole.
    ctx.addEllipse(in: CGRect(x: -26, y: -280, width: 52, height: 52)); ctx.setFillColor(rgb(0x000000, 0.18)); ctx.fillPath()
    ctx.addEllipse(in: CGRect(x: -26, y: -280, width: 52, height: 52)); ctx.setStrokeColor(rgb(0xFFFFFF, 0.4)); ctx.setLineWidth(3); ctx.strokePath()
    ctx.restoreGState()
}

func png(_ size: Int) -> Data {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    draw(ctx, CGFloat(size))
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try png(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try png(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try png(1024).write(to: out.appendingPathComponent("AppIcon.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.appendingPathComponent("AppIcon.icns").path]
try p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
