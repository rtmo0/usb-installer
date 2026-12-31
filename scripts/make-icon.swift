// Draws the app icon and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift
// An aluminium USB stick in front of a fan of three colored layers (several systems on one
// drive) on a midnight squircle.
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

    // Background: midnight-to-indigo squircle with a soft aurora.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = rounded(body, 186)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0x000000, 0.4))
    ctx.addPath(squircle); ctx.setFillColor(rgb(0x0F1029)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(squircle); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0x1E1B4B), rgb(0x111827)]), start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    for (c, x, y, r) in [(0x7C3AED, 300.0, 760.0, 460.0), (0x0EA5E9, 780.0, 300.0, 440.0), (0xEC4899, 820.0, 820.0, 300.0)] {
        ctx.drawRadialGradient(gradient([rgb(UInt32(c), 0.55), rgb(UInt32(c), 0)]), startCenter: CGPoint(x: x, y: y), startRadius: 0,
                               endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
    }
    ctx.restoreGState()
    // Hairline rim.
    ctx.addPath(rounded(body.insetBy(dx: 2, dy: 2), 184)); ctx.setStrokeColor(rgb(0xFFFFFF, 0.12)); ctx.setLineWidth(4); ctx.strokePath()

    // Fan of three translucent layers behind the stick: several systems on one drive.
    let cards: [(CGFloat, UInt32, UInt32)] = [(-0.42, 0x38BDF8, 0x2563EB), (0.42, 0xF472B6, 0xDB2777), (0, 0xA78BFA, 0x7C3AED)]
    for (angle, a, b) in cards {
        ctx.saveGState()
        ctx.translateBy(x: 512, y: 380); ctx.rotate(by: angle)
        let card = rounded(CGRect(x: -150, y: -40, width: 300, height: 400), 56)
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: rgb(0x000000, 0.35))
        ctx.addPath(card); ctx.setFillColor(rgb(b)); ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        fill(ctx, card, [rgb(a), rgb(b)], from: CGPoint(x: 0, y: 360), to: CGPoint(x: 0, y: -40))
        fill(ctx, card, [rgb(0xFFFFFF, 0.28), rgb(0xFFFFFF, 0)], from: CGPoint(x: 0, y: 360), to: CGPoint(x: 0, y: 200))
        ctx.addPath(card); ctx.setStrokeColor(rgb(0xFFFFFF, 0.25)); ctx.setLineWidth(3); ctx.strokePath()
        ctx.restoreGState()
    }

    // Upright aluminium USB stick in front.
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 0)
    let plug = rounded(CGRect(x: -78, y: 640, width: 156, height: 150), 16)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: rgb(0x000000, 0.35))
    ctx.addPath(plug); ctx.setFillColor(rgb(0xCBD5E1)); ctx.fillPath()
    ctx.restoreGState()
    fill(ctx, plug, [rgb(0x94A3B8), rgb(0xF8FAFC), rgb(0xCBD5E1), rgb(0x94A3B8)], from: CGPoint(x: -78, y: 0), to: CGPoint(x: 78, y: 0))
    for x in [-44.0, 14.0] {
        ctx.addPath(rounded(CGRect(x: x, y: 712, width: 30, height: 34), 5)); ctx.setFillColor(rgb(0x334155)); ctx.fillPath()
    }
    let stick = rounded(CGRect(x: -128, y: 190, width: 256, height: 470), 64)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -26), blur: 46, color: rgb(0x000000, 0.55))
    ctx.addPath(stick); ctx.setFillColor(rgb(0xE5E7EB)); ctx.fillPath()
    ctx.restoreGState()
    fill(ctx, stick, [rgb(0x9CA3AF), rgb(0xF9FAFB), rgb(0xE5E7EB), rgb(0xA1A1AA)], from: CGPoint(x: -128, y: 0), to: CGPoint(x: 128, y: 0))
    fill(ctx, stick, [rgb(0xFFFFFF, 0.5), rgb(0xFFFFFF, 0)], from: CGPoint(x: 0, y: 660), to: CGPoint(x: 0, y: 540))
    // Glowing light strip.
    let strip = rounded(CGRect(x: -22, y: 260, width: 44, height: 300), 22)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 30, color: rgb(0xA78BFA, 0.9))
    ctx.addPath(strip); ctx.setFillColor(rgb(0xA78BFA)); ctx.fillPath()
    ctx.restoreGState()
    fill(ctx, strip, [rgb(0x38BDF8), rgb(0xA78BFA), rgb(0xF472B6)], from: CGPoint(x: 0, y: 560), to: CGPoint(x: 0, y: 260))
    ctx.addPath(stick); ctx.setStrokeColor(rgb(0xFFFFFF, 0.6)); ctx.setLineWidth(3); ctx.strokePath()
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
