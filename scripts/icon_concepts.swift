// Draws 10 NETORA app icon concepts (1024 × 1024 PNG each) plus a comparison sheet.
// Usage: swift scripts/icon_concepts.swift <output-dir>
import AppKit

let S: CGFloat = 1024
let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-concepts"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

// macOS icon grid: 824 × 824 rounded square centred on the 1024 canvas.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let C = CGPoint(x: 512, y: 512)

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: a)
}
var ctx: CGContext { NSGraphicsContext.current!.cgContext }

func squircle() -> NSBezierPath { NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185) }

/// Shadowed tile filled with a gradient, then clipped to it for the artwork.
func base(_ colors: [NSColor], angle: CGFloat = -90, gloss: CGFloat = 0.10) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: NSColor.black.withAlphaComponent(0.33).cgColor)
    colors.last!.setFill(); squircle().fill()
    ctx.restoreGState()
    squircle().addClip()
    NSGradient(colors: colors)!.draw(in: tile, angle: angle)
    if gloss > 0 {
        NSGradient(colors: [NSColor(white: 1, alpha: gloss), NSColor(white: 1, alpha: 0)])!
            .draw(in: CGRect(x: tile.minX, y: tile.midY, width: tile.width, height: tile.height / 2), angle: -90)
    }
}

func glow(_ color: NSColor, _ blur: CGFloat, _ body: () -> Void) {
    ctx.saveGState(); ctx.setShadow(offset: .zero, blur: blur, color: color.cgColor); body(); ctx.restoreGState()
}

func stroke(_ p: NSBezierPath, _ color: NSColor, _ w: CGFloat, cap: NSBezierPath.LineCapStyle = .round) {
    p.lineWidth = w; p.lineCapStyle = cap; p.lineJoinStyle = .round; color.setStroke(); p.stroke()
}

/// Rounded arrow: a shaft plus a chevron head, drawn as one stroke.
func arrow(from a: CGPoint, to b: CGPoint, width: CGFloat, head: CGFloat, color: NSColor) {
    let dx = b.x - a.x, dy = b.y - a.y, len = hypot(dx, dy), ux = dx / len, uy = dy / len
    let p = NSBezierPath(); p.move(to: a); p.line(to: b)
    let back = CGPoint(x: b.x - ux * head, y: b.y - uy * head)
    p.move(to: CGPoint(x: back.x - uy * head * 0.85, y: back.y + ux * head * 0.85)); p.line(to: b)
    p.line(to: CGPoint(x: back.x + uy * head * 0.85, y: back.y - ux * head * 0.85))
    stroke(p, color, width)
}

func arc(_ r: CGFloat, _ from: CGFloat, _ to: CGFloat, clockwise: Bool = true, center: CGPoint = C) -> NSBezierPath {
    let p = NSBezierPath(); p.appendArc(withCenter: center, radius: r, startAngle: from, endAngle: to, clockwise: clockwise); return p
}

/// Strokes `path` with a linear gradient between two colours.
func gradientStroke(_ path: NSBezierPath, width: CGFloat, _ c1: NSColor, _ c2: NSColor, angle: CGFloat = 0) {
    ctx.saveGState()
    let cg = path.cgPathCompat
    ctx.addPath(cg); ctx.setLineWidth(width); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.replacePathWithStrokedPath(); ctx.clip()
    NSGradient(colors: [c1, c2])!.draw(in: tile.insetBy(dx: -100, dy: -100), angle: angle)
    ctx.restoreGState()
}

extension NSBezierPath {
    var cgPathCompat: CGPath {
        let p = CGMutablePath(); var pts = [NSPoint](repeating: .zero, count: 3)
        for i in 0..<elementCount {
            switch element(at: i, associatedPoints: &pts) {
            case .moveTo: p.move(to: pts[0])
            case .lineTo: p.addLine(to: pts[0])
            case .curveTo, .cubicCurveTo: p.addCurve(to: pts[2], control1: pts[0], control2: pts[1])
            case .quadraticCurveTo: p.addQuadCurve(to: pts[1], control: pts[0])
            case .closePath: p.closeSubpath()
            @unknown default: break
            }
        }
        return p
    }
}

// MARK: - The 10 concepts

let teal = rgb(0x2EE6C5), violet = rgb(0x8B5CF6), white = NSColor.white

let concepts: [(String, () -> Void)] = [
    ("Aurora Gauge", {
        base([rgb(0x0F766E), rgb(0x312E81)], angle: -60)
        stroke(arc(255, 225, -45), NSColor(white: 1, alpha: 0.18), 58)
        glow(NSColor(white: 1, alpha: 0.6), 24) { stroke(arc(255, 225, 20), white, 58) }
        arrow(from: CGPoint(x: 455, y: 610), to: CGPoint(x: 455, y: 400), width: 40, head: 62, color: teal)
        arrow(from: CGPoint(x: 570, y: 415), to: CGPoint(x: 570, y: 625), width: 40, head: 62, color: rgb(0xC4B5FD))
    }),
    ("Twin Arrows", {
        base([rgb(0x1E293B), rgb(0x020617)])
        glow(teal.withAlphaComponent(0.8), 40) {
            arrow(from: CGPoint(x: 410, y: 730), to: CGPoint(x: 410, y: 300), width: 92, head: 125, color: teal)
        }
        glow(violet.withAlphaComponent(0.8), 40) {
            arrow(from: CGPoint(x: 614, y: 294), to: CGPoint(x: 614, y: 724), width: 92, head: 125, color: violet)
        }
    }),
    ("Signal Waves", {
        base([rgb(0x38BDF8), rgb(0x1D4ED8)], angle: -70)
        let c = CGPoint(x: 512, y: 330)
        for (i, r) in [CGFloat(130), 250, 370].enumerated() {
            stroke(arc(r, 140, 40, center: c), NSColor(white: 1, alpha: 1 - CGFloat(i) * 0.25), 62)
        }
        white.setFill(); NSBezierPath(ovalIn: CGRect(x: c.x - 48, y: c.y - 48, width: 96, height: 96)).fill()
    }),
    ("Data Drop", {
        base([rgb(0xECFEFF), rgb(0xBAE6FD)], gloss: 0)
        let drop = NSBezierPath()
        drop.move(to: CGPoint(x: 512, y: 830))
        drop.curve(to: CGPoint(x: 290, y: 400), controlPoint1: CGPoint(x: 430, y: 700), controlPoint2: CGPoint(x: 290, y: 560))
        drop.curve(to: CGPoint(x: 734, y: 400), controlPoint1: CGPoint(x: 290, y: 150), controlPoint2: CGPoint(x: 734, y: 150))
        drop.curve(to: CGPoint(x: 512, y: 830), controlPoint1: CGPoint(x: 734, y: 560), controlPoint2: CGPoint(x: 594, y: 700))
        drop.close()
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: rgb(0x0369A1, 0.35).cgColor)
        white.setFill(); drop.fill(); ctx.restoreGState()
        ctx.saveGState(); drop.addClip()
        let wave = NSBezierPath(); wave.move(to: CGPoint(x: 250, y: 470))
        wave.curve(to: CGPoint(x: 512, y: 470), controlPoint1: CGPoint(x: 330, y: 540), controlPoint2: CGPoint(x: 430, y: 400))
        wave.curve(to: CGPoint(x: 780, y: 470), controlPoint1: CGPoint(x: 600, y: 540), controlPoint2: CGPoint(x: 700, y: 400))
        wave.line(to: CGPoint(x: 780, y: 100)); wave.line(to: CGPoint(x: 250, y: 100)); wave.close()
        wave.addClip(); NSGradient(colors: [rgb(0x22D3EE), rgb(0x0284C7)])!.draw(in: tile, angle: -90)
        ctx.restoreGState()
        stroke(drop, rgb(0x0284C7), 18)
    }),
    ("Live Pulse", {
        base([rgb(0x27272A), rgb(0x09090B)])
        let grid = NSBezierPath()
        for y in stride(from: CGFloat(300), through: 720, by: 105) { grid.move(to: CGPoint(x: 190, y: y)); grid.line(to: CGPoint(x: 834, y: y)) }
        stroke(grid, NSColor(white: 1, alpha: 0.07), 4)
        let pts: [CGPoint] = [(190, 470), (300, 470), (360, 560), (430, 330), (510, 700), (585, 420), (640, 500), (720, 500), (834, 500)]
            .map { CGPoint(x: $0.0, y: $0.1) }
        let line = NSBezierPath(); line.move(to: pts[0]); pts.dropFirst().forEach { line.line(to: $0) }
        glow(rgb(0x4ADE80), 36) { stroke(line, rgb(0x4ADE80), 34) }
        stroke(line, rgb(0xBBF7D0), 12)
    }),
    ("Orbit Globe", {
        base([rgb(0x4338CA), rgb(0x1E1B4B)], angle: -60)
        let g = CGRect(x: 302, y: 302, width: 420, height: 420)
        NSGradient(colors: [rgb(0x60A5FA), rgb(0x2563EB)])!.draw(in: NSBezierPath(ovalIn: g), angle: -60)
        let lines = NSBezierPath(ovalIn: g.insetBy(dx: 120, dy: 0))
        lines.move(to: CGPoint(x: 302, y: 512)); lines.line(to: CGPoint(x: 722, y: 512))
        lines.append(NSBezierPath(ovalIn: CGRect(x: 302, y: 432, width: 420, height: 160)))
        ctx.saveGState(); NSBezierPath(ovalIn: g).addClip(); stroke(lines, NSColor(white: 1, alpha: 0.45), 10); ctx.restoreGState()
        ctx.saveGState(); ctx.translateBy(x: 512, y: 512); ctx.rotate(by: .pi / 9); ctx.translateBy(x: -512, y: -512)
        stroke(NSBezierPath(ovalIn: CGRect(x: 170, y: 420, width: 684, height: 184)), rgb(0xFDBA74), 20)
        glow(rgb(0xFB923C), 30) { rgb(0xFB923C).setFill(); NSBezierPath(ovalIn: CGRect(x: 790, y: 520, width: 76, height: 76)).fill() }
        ctx.restoreGState()
    }),
    ("Usage Donut", {
        base([rgb(0xFFFFFF), rgb(0xE5E7EB)], gloss: 0)
        let segs: [(CGFloat, NSColor)] = [(0.46, rgb(0x14B8A6)), (0.26, rgb(0x8B5CF6)), (0.16, rgb(0xF59E0B)), (0.12, rgb(0xE5E7EB))]
        var start: CGFloat = 90
        for (f, c) in segs {
            let end = start - 360 * f
            stroke(arc(250, start - 3, end + 3), c, 110, cap: .butt); start = end
        }
        arrow(from: CGPoint(x: 512, y: 590), to: CGPoint(x: 512, y: 430), width: 40, head: 58, color: rgb(0x111827))
    }),
    ("N Monogram", {
        base([rgb(0xFB923C), rgb(0xDB2777)], angle: -45)
        let n = NSBezierPath()
        n.move(to: CGPoint(x: 330, y: 300)); n.line(to: CGPoint(x: 330, y: 724))
        n.line(to: CGPoint(x: 694, y: 300)); n.line(to: CGPoint(x: 694, y: 724))
        glow(NSColor(white: 0, alpha: 0.25), 30) { stroke(n, white, 96) }
        // Arrow heads on the two uprights: down on the left, up on the right.
        let heads = NSBezierPath()
        heads.move(to: CGPoint(x: 250, y: 380)); heads.line(to: CGPoint(x: 330, y: 290)); heads.line(to: CGPoint(x: 410, y: 380))
        heads.move(to: CGPoint(x: 614, y: 644)); heads.line(to: CGPoint(x: 694, y: 734)); heads.line(to: CGPoint(x: 774, y: 644))
        stroke(heads, white, 70)
    }),
    ("Growth Bars", {
        base([rgb(0xD1FAE5), rgb(0x6EE7B7)], angle: -80, gloss: 0.2)
        let heights: [CGFloat] = [170, 270, 220, 380]
        for (i, h) in heights.enumerated() {
            let r = CGRect(x: 250 + CGFloat(i) * 140, y: 260, width: 104, height: h)
            ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: rgb(0x065F46, 0.3).cgColor)
            NSGradient(colors: [rgb(0x059669), rgb(0x047857)])!.draw(in: NSBezierPath(roundedRect: r, xRadius: 26, yRadius: 26), angle: -90)
            ctx.restoreGState()
        }
        arrow(from: CGPoint(x: 280, y: 560), to: CGPoint(x: 740, y: 770), width: 40, head: 70, color: rgb(0x064E3B))
    }),
    ("Neon Speedometer", {
        base([rgb(0x18181B), rgb(0x000000)])
        stroke(arc(280, 210, -30), NSColor(white: 1, alpha: 0.08), 54)
        glow(rgb(0xEC4899), 40) { gradientStroke(arc(280, 210, -30), width: 54, rgb(0x22D3EE), rgb(0xEC4899)) }
        for i in 0...8 {
            let a = (210 - CGFloat(i) * 30) * .pi / 180
            let t = NSBezierPath(); t.move(to: CGPoint(x: 512 + cos(a) * 200, y: 512 + sin(a) * 200))
            t.line(to: CGPoint(x: 512 + cos(a) * 225, y: 512 + sin(a) * 225)); stroke(t, NSColor(white: 1, alpha: 0.5), 10)
        }
        let na = CGFloat(35) * .pi / 180
        let needle = NSBezierPath(); needle.move(to: C); needle.line(to: CGPoint(x: 512 + cos(na) * 215, y: 512 + sin(na) * 215))
        glow(NSColor(white: 1, alpha: 0.7), 20) { stroke(needle, white, 26) }
        white.setFill(); NSBezierPath(ovalIn: CGRect(x: 470, y: 470, width: 84, height: 84)).fill()
    }),
]

// MARK: - Render

func render(_ draw: () -> Void, size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    ctx.scaleBy(x: size / S, y: size / S)
    ctx.saveGState(); draw(); ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

var images: [NSBitmapImageRep] = []
for (i, (name, draw)) in concepts.enumerated() {
    let rep = render(draw, size: S)
    images.append(rep)
    let file = "\(outDir)/\(String(format: "%02d", i + 1))-\(name.lowercased().replacingOccurrences(of: " ", with: "-")).png"
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
}

// Comparison sheet: 5 × 2 grid, numbered, on a neutral background.
let cell: CGFloat = 300, cols = 5, rows = 2, pad: CGFloat = 40, label: CGFloat = 56
let W = CGFloat(cols) * cell + pad * 2, H = CGFloat(rows) * (cell + label) + pad * 2 + 70
let sheet = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W), pixelsHigh: Int(H), bitsPerSample: 8,
                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                             bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: sheet)
rgb(0xF4F4F5).setFill(); NSRect(x: 0, y: 0, width: W, height: H).fill()
let title: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 30, weight: .bold), .foregroundColor: rgb(0x18181B)]
("NETORA — new icon concepts" as NSString).draw(at: CGPoint(x: pad, y: H - pad - 36), withAttributes: title)
let para = NSMutableParagraphStyle(); para.alignment = .center
let lab: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 19, weight: .semibold), .foregroundColor: rgb(0x27272A), .paragraphStyle: para]
for (i, rep) in images.enumerated() {
    let col = CGFloat(i % cols), row = CGFloat(i / cols)
    let x = pad + col * cell, y = H - pad - 70 - (row + 1) * (cell + label) + label
    rep.draw(in: NSRect(x: x + 10, y: y, width: cell - 20, height: cell - 20))
    ("\(i + 1). \(concepts[i].0)" as NSString).draw(in: NSRect(x: x, y: y - label + 8, width: cell, height: 30), withAttributes: lab)
}
NSGraphicsContext.restoreGraphicsState()
try! sheet.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(outDir)/00-comparison-sheet.png"))
print("wrote \(images.count) icons + sheet to \(outDir)")
