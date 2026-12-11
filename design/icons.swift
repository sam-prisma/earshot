// Earshot icon directions. Draws 1024px masters with CoreGraphics so every size stays crisp.
// Usage: swift icons.swift <outdir>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func hex(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((h >> 16) & 0xff) / 255, green: CGFloat((h >> 8) & 0xff) / 255, blue: CGFloat(h & 0xff) / 255, alpha: a)
}
let ink = hex(0x16171C), inkTop = hex(0x25262E), gold = hex(0xE0AA4C), goldDeep = hex(0xC98F2E), cream = hex(0xF2ECE1)

/// macOS app squircle (superellipse n=5), 824px inside a 1024 canvas.
func squircle(_ c: CGPoint = CGPoint(x: 512, y: 512), size: CGFloat = 824) -> CGPath {
    let p = CGMutablePath(), r = size / 2, n: CGFloat = 5
    for i in 0...720 {
        let t = CGFloat(i) / 720 * 2 * .pi
        let ct = cos(t), st = sin(t)
        let x = c.x + r * (ct < 0 ? -1 : 1) * pow(abs(ct), 2 / n)
        let y = c.y + r * (st < 0 ? -1 : 1) * pow(abs(st), 2 / n)
        i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
    }
    p.closeSubpath()
    return p
}

func canvas(_ size: Int = 1024, _ draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: CGFloat(size) / 1024, y: -CGFloat(size) / 1024)   // y down, 1024 units
    draw(ctx)
    return ctx.makeImage()!
}

/// Shadowed squircle with a vertical gradient ground and a faint top highlight.
func ground(_ ctx: CGContext, top: CGColor, bottom: CGColor, highlight: CGFloat = 0.06) {
    let shape = squircle()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: hex(0x000000, 0.35))
    ctx.addPath(shape); ctx.setFillColor(bottom); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    let g = CGGradient(colorsSpace: nil, colors: [top, bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    let hl = CGGradient(colorsSpace: nil, colors: [hex(0xFFFFFF, highlight), hex(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(hl, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 420), options: [])
    ctx.restoreGState()
    // hairline edge
    ctx.addPath(shape); ctx.setStrokeColor(hex(0xFFFFFF, highlight * 1.2)); ctx.setLineWidth(2); ctx.strokePath()
}

func stroke(_ ctx: CGContext, _ path: CGPath, _ color: CGColor, _ width: CGFloat) {
    ctx.addPath(path); ctx.setStrokeColor(color); ctx.setLineWidth(width); ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.strokePath()
}

func goldStroke(_ ctx: CGContext, _ path: CGPath, _ width: CGFloat, from: CGPoint, to: CGPoint) {
    ctx.saveGState()
    ctx.addPath(path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)); ctx.clip()
    let g = CGGradient(colorsSpace: nil, colors: [hex(0xF0C26A), goldDeep] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

// 1. Range: a point with three arcs reaching out, partial and quiet.
let d1 = canvas { ctx in
    ground(ctx, top: inkTop, bottom: ink)
    let o = CGPoint(x: 372, y: 652)
    ctx.addEllipse(in: CGRect(x: o.x - 44, y: o.y - 44, width: 88, height: 88)); ctx.setFillColor(gold); ctx.fillPath()
    for (i, r) in [CGFloat(168), 278, 388].enumerated() {
        let p = CGMutablePath()
        p.addArc(center: o, radius: r, startAngle: -.pi * 0.47, endAngle: -.pi * 0.03, clockwise: false)
        stroke(ctx, p, hex(0xE0AA4C, [1, 0.62, 0.32][i]), 44)
    }
}

// 2. Sound to words: the top line starts as a wave and settles into a line of text. (Chosen.)
func soundToWords(_ ctx: CGContext) {
    ground(ctx, top: inkTop, bottom: ink)
    let x0: CGFloat = 286, w: CGFloat = 452
    let wave = CGMutablePath()
    for i in 0...600 {
        let t = CGFloat(i) / 600
        let k = min(1, t / 0.66)
        let ease = 1 - (k * k * (3 - 2 * k))            // smoothstep down to flat
        let y = 400 - sin(t * .pi * 4.6) * 58 * ease
        let pt = CGPoint(x: x0 + t * w, y: y)
        i == 0 ? wave.move(to: pt) : wave.addLine(to: pt)
    }
    goldStroke(ctx, wave, 42, from: CGPoint(x: x0, y: 0), to: CGPoint(x: x0 + w, y: 0))
    for (y, len) in [(CGFloat(536), CGFloat(372)), (CGFloat(664), CGFloat(236))] {
        let p = CGMutablePath(); p.move(to: CGPoint(x: x0, y: y)); p.addLine(to: CGPoint(x: x0 + len, y: y))
        stroke(ctx, p, hex(0xF2ECE1, 0.86), 42)
    }
}
let d2 = canvas { soundToWords($0) }

// 3. Whorl: one open spiral stroke, an ear felt rather than drawn.
let d3 = canvas { ctx in
    ground(ctx, top: inkTop, bottom: ink)
    let c = CGPoint(x: 528, y: 500)
    let p = CGMutablePath()
    let turns: CGFloat = 1.72, a: CGFloat = 40, b: CGFloat = 268
    for i in 0...600 {
        let t = CGFloat(i) / 600
        let th = -.pi * 0.5 + t * turns * 2 * .pi
        let r = a + b * pow(t, 1.05)
        let pt = CGPoint(x: c.x + cos(th) * r, y: c.y + sin(th) * r * 1.08)
        i == 0 ? p.move(to: pt) : p.addLine(to: pt)
    }
    goldStroke(ctx, p, 46, from: CGPoint(x: 300, y: 260), to: CGPoint(x: 700, y: 820))
}

// 4. Aperture: warm paper ground, a dark listening disc, one gold arc around it.
let d4 = canvas { ctx in
    ground(ctx, top: hex(0xF6F1E8), bottom: hex(0xE4DACA), highlight: 0.25)
    let c = CGPoint(x: 512, y: 524)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 30, color: hex(0x3A2A10, 0.22))
    ctx.addEllipse(in: CGRect(x: c.x - 214, y: c.y - 214, width: 428, height: 428)); ctx.setFillColor(ink); ctx.fillPath()
    ctx.restoreGState()
    let arc = CGMutablePath()
    arc.addArc(center: c, radius: 290, startAngle: -.pi * 0.98, endAngle: .pi * 0.08, clockwise: false)
    goldStroke(ctx, arc, 30, from: CGPoint(x: 220, y: 300), to: CGPoint(x: 800, y: 600))
    ctx.addEllipse(in: CGRect(x: c.x - 30, y: c.y - 30, width: 60, height: 60)); ctx.setFillColor(gold); ctx.fillPath()
}

let directions = [d1, d2, d3, d4]
for (i, img) in directions.enumerated() {
    let rep = NSBitmapImageRep(cgImage: img)
    try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("direction-\(i + 1).png"))
}

// Comparison sheet: each direction large, then at Dock (64) and small (32) sizes, on a muted ground.
let W = 1800, H = 760
let sheet = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
sheet.setFillColor(hex(0xE9E5DE)); sheet.fill(CGRect(x: 0, y: 0, width: W, height: H))
let gc = NSGraphicsContext(cgContext: sheet, flipped: false)
NSGraphicsContext.current = gc
for (i, img) in directions.enumerated() {
    let x = CGFloat(60 + i * 435)
    sheet.draw(img, in: CGRect(x: x, y: 260, width: 400, height: 400))
    sheet.draw(img, in: CGRect(x: x + 110, y: 140, width: 96, height: 96))
    sheet.draw(img, in: CGRect(x: x + 230, y: 172, width: 32, height: 32))
    let label = NSAttributedString(string: "\(i + 1)", attributes: [.font: NSFont.systemFont(ofSize: 40, weight: .medium), .foregroundColor: NSColor(white: 0.18, alpha: 1)])
    label.draw(at: CGPoint(x: x + 186, y: 60))
}
let rep = NSBitmapImageRep(cgImage: sheet.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("directions-sheet.png"))
// Final app icon: iconset at every size from the chosen direction, drawn natively per size.
let iconset = out.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let img = canvas(px) { soundToWords($0) }
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
try! NSBitmapImageRep(cgImage: canvas(1024) { soundToWords($0) }).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("app-icon-1024.png"))
print("ok")
