// Draws the app icon and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift
// A dark glass USB stick with a polished connector on a deep blue squircle. Three glowing
// stripes on the stick are partitions: several systems on one drive.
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

    // Background: deep blue squircle, light from the top, a faint violet glow behind the stick.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = rounded(body, 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: rgb(0x000000, 0.35))
    ctx.addPath(squircle); ctx.setFillColor(rgb(0x0B1530)); ctx.fillPath()
    ctx.restoreGState()
    fill(ctx, squircle, [rgb(0x2B4C9B), rgb(0x16245A), rgb(0x0A1230)], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))
    ctx.saveGState(); ctx.addPath(squircle); ctx.clip()
    ctx.drawRadialGradient(gradient([rgb(0x8B5CF6, 0.45), rgb(0x8B5CF6, 0)]), startCenter: CGPoint(x: 512, y: 470), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 470), endRadius: 380, options: [])
    ctx.restoreGState()
    ctx.addPath(rounded(body.insetBy(dx: 1.5, dy: 1.5), 183.5)); ctx.setStrokeColor(rgb(0xFFFFFF, 0.14)); ctx.setLineWidth(3); ctx.strokePath()

    ctx.saveGState()
    ctx.translateBy(x: 512, y: 0)

    // Connector: brushed steel shell with a dark tongue and two contacts.
    let shell = rounded(CGRect(x: -96, y: 600, width: 192, height: 214), 18)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 10, color: rgb(0x000000, 0.3))
    ctx.addPath(shell); ctx.setFillColor(rgb(0xC7CED9)); ctx.fillPath()
    ctx.restoreGState()
    fill(ctx, shell, [rgb(0x8A94A6), rgb(0xE9EDF3), rgb(0xFFFFFF), rgb(0xC3CAD6), rgb(0x7D879A)],
         from: CGPoint(x: -96, y: 0), to: CGPoint(x: 96, y: 0))
    ctx.addPath(shell); ctx.setStrokeColor(rgb(0x5B6577, 0.6)); ctx.setLineWidth(2); ctx.strokePath()
    for x in [-56.0, 20.0] {
        let hole = rounded(CGRect(x: x, y: 722, width: 36, height: 40), 6)
        fill(ctx, hole, [rgb(0x1E2533), rgb(0x3A4458)], from: CGPoint(x: 0, y: 762), to: CGPoint(x: 0, y: 722))
    }

    // Body: dark glass with a soft sheen and a fine light rim.
    let stick = rounded(CGRect(x: -150, y: 170, width: 300, height: 470), 76)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -24), blur: 44, color: rgb(0x000000, 0.55))
    ctx.addPath(stick); ctx.setFillColor(rgb(0x1A1F33)); ctx.fillPath()
    ctx.restoreGState()
    fill(ctx, stick, [rgb(0x343B57), rgb(0x1B2036), rgb(0x10131F)], from: CGPoint(x: 0, y: 640), to: CGPoint(x: 0, y: 170))
    ctx.saveGState(); ctx.addPath(stick); ctx.clip()
    let sheen = CGMutablePath()
    sheen.move(to: CGPoint(x: -150, y: 640)); sheen.addLine(to: CGPoint(x: 150, y: 640))
    sheen.addLine(to: CGPoint(x: 150, y: 520)); sheen.addQuadCurve(to: CGPoint(x: -150, y: 420), control: CGPoint(x: 0, y: 440))
    sheen.closeSubpath()
    fill(ctx, sheen, [rgb(0xFFFFFF, 0.16), rgb(0xFFFFFF, 0.02)], from: CGPoint(x: 0, y: 640), to: CGPoint(x: 0, y: 420))
    ctx.restoreGState()
    ctx.addPath(rounded(CGRect(x: -148.5, y: 171.5, width: 297, height: 467), 74.5))
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.22)); ctx.setLineWidth(3); ctx.strokePath()

    // Three glowing partition stripes.
    let stripes: [(CGFloat, UInt32, UInt32)] = [(470, 0x67E8F9, 0x3B82F6), (380, 0xC4B5FD, 0x8B5CF6), (290, 0xF9A8D4, 0xEC4899)]
    for (y, a, b) in stripes {
        let bar = rounded(CGRect(x: -92, y: y, width: 184, height: 52), 26)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 26, color: rgb(b, 0.85))
        ctx.addPath(bar); ctx.setFillColor(rgb(b)); ctx.fillPath()
        ctx.restoreGState()
        fill(ctx, bar, [rgb(a), rgb(b)], from: CGPoint(x: -92, y: y + 52), to: CGPoint(x: 92, y: y))
        fill(ctx, rounded(CGRect(x: -84, y: y + 28, width: 168, height: 18), 9), [rgb(0xFFFFFF, 0.45), rgb(0xFFFFFF, 0)],
             from: CGPoint(x: 0, y: y + 46), to: CGPoint(x: 0, y: y + 28))
    }
    // Status light.
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 12, color: rgb(0x4ADE80, 0.9))
    ctx.addEllipse(in: CGRect(x: -11, y: 214, width: 22, height: 22)); ctx.setFillColor(rgb(0x4ADE80)); ctx.fillPath()
    ctx.restoreGState()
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
