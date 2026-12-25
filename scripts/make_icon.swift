// Generates NETORA's app icon, "Twin Arrows": a glowing teal download arrow and violet upload arrow
// (the same colours the app uses for download/upload) on a dark navy rounded square.
// Usage: swift scripts/make_icon.swift <output-1024.png>
// Other concepts that were considered: scripts/icon_concepts.swift.
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: a)
}

// macOS icon grid: 824×824 rounded square centred in the 1024 canvas.
let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)

// Soft drop shadow, then a navy-to-near-black gradient with a faint top highlight.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: NSColor.black.withAlphaComponent(0.33).cgColor)
rgb(0x020617).setFill()
squircle.fill()
ctx.restoreGState()
squircle.addClip()
NSGradient(colors: [rgb(0x1E293B), rgb(0x020617)])!.draw(in: rect, angle: -90)
NSGradient(colors: [NSColor(white: 1, alpha: 0.10), NSColor(white: 1, alpha: 0)])!
    .draw(in: CGRect(x: rect.minX, y: rect.midY, width: rect.width, height: rect.height / 2), angle: -90)

/// Rounded arrow (shaft + chevron head) with a coloured glow.
func arrow(from a: CGPoint, to b: CGPoint, color: NSColor) {
    let width: CGFloat = 92, head: CGFloat = 125
    let dx = b.x - a.x, dy = b.y - a.y, len = hypot(dx, dy), ux = dx / len, uy = dy / len
    let back = CGPoint(x: b.x - ux * head, y: b.y - uy * head)
    let p = NSBezierPath()
    p.move(to: a); p.line(to: b)
    p.move(to: CGPoint(x: back.x - uy * head * 0.85, y: back.y + ux * head * 0.85)); p.line(to: b)
    p.line(to: CGPoint(x: back.x + uy * head * 0.85, y: back.y - ux * head * 0.85))
    p.lineWidth = width; p.lineCapStyle = .round; p.lineJoinStyle = .round
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 40, color: color.withAlphaComponent(0.8).cgColor)
    color.setStroke(); p.stroke()
    ctx.restoreGState()
}

arrow(from: CGPoint(x: 410, y: 730), to: CGPoint(x: 410, y: 300), color: rgb(0x2EE6C5)) // download
arrow(from: CGPoint(x: 614, y: 294), to: CGPoint(x: 614, y: 724), color: rgb(0x8B5CF6)) // upload

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
