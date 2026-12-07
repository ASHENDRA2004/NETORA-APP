// Generates NETORA's original app icon (monochrome gauge + transfer arrows).
// Usage: swift scripts/make_icon.swift <output-1024.png>
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"

let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// macOS icon grid: 824×824 rounded square centred in 1024 canvas.
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let squircle = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)

// Soft drop shadow.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: NSColor.black.withAlphaComponent(0.35).cgColor)
NSColor.black.setFill()
squircle.fill()
ctx.restoreGState()

// Background: near-black vertical gradient.
squircle.addClip()
let bg = NSGradient(colors: [NSColor(white: 0.17, alpha: 1), NSColor(white: 0.03, alpha: 1)])!
bg.draw(in: rect, angle: -90)

// Subtle top highlight.
let gloss = NSGradient(colors: [NSColor(white: 1, alpha: 0.07), NSColor(white: 1, alpha: 0)])!
gloss.draw(in: CGRect(x: rect.minX, y: rect.midY, width: rect.width, height: rect.height / 2), angle: -90)

let center = CGPoint(x: size / 2, y: size / 2 - 6)

// Gauge track (270°, opening at bottom).
func arc(radius: CGFloat, from: CGFloat, to: CGFloat, width: CGFloat, color: NSColor) {
    let p = NSBezierPath()
    p.appendArc(withCenter: center, radius: radius, startAngle: from, endAngle: to, clockwise: true)
    p.lineWidth = width
    p.lineCapStyle = .round
    color.setStroke()
    p.stroke()
}
arc(radius: 285, from: 225, to: -45, width: 46, color: NSColor(white: 1, alpha: 0.16))
// Gauge value (~68 %).
arc(radius: 285, from: 225, to: 225 - 270 * 0.68, width: 46, color: .white)
// Tick marks.
for i in 0...12 {
    let a = (225 - CGFloat(i) * 22.5) * .pi / 180
    let r1: CGFloat = 222, r2: CGFloat = i % 3 == 0 ? 196 : 208
    let p = NSBezierPath()
    p.move(to: CGPoint(x: center.x + cos(a) * r1, y: center.y + sin(a) * r1))
    p.line(to: CGPoint(x: center.x + cos(a) * r2, y: center.y + sin(a) * r2))
    p.lineWidth = i % 3 == 0 ? 9 : 5
    p.lineCapStyle = .round
    NSColor(white: 1, alpha: i % 3 == 0 ? 0.55 : 0.3).setStroke()
    p.stroke()
}

// Transfer arrows.
func arrow(down: Bool, x: CGFloat, alpha: CGFloat) {
    let h: CGFloat = 210, w: CGFloat = 34, head: CGFloat = 70
    let top = center.y + h / 2, bottom = center.y - h / 2
    let p = NSBezierPath()
    if down {
        p.move(to: CGPoint(x: x, y: top))
        p.line(to: CGPoint(x: x, y: bottom + 8))
        p.move(to: CGPoint(x: x - head, y: bottom + head))
        p.line(to: CGPoint(x: x, y: bottom))
        p.line(to: CGPoint(x: x + head, y: bottom + head))
    } else {
        p.move(to: CGPoint(x: x, y: bottom))
        p.line(to: CGPoint(x: x, y: top - 8))
        p.move(to: CGPoint(x: x - head, y: top - head))
        p.line(to: CGPoint(x: x, y: top))
        p.line(to: CGPoint(x: x + head, y: top - head))
    }
    p.lineWidth = w
    p.lineCapStyle = .round
    p.lineJoinStyle = .round
    NSColor(white: 1, alpha: alpha).setStroke()
    p.stroke()
}
arrow(down: true, x: center.x - 62, alpha: 1)
arrow(down: false, x: center.x + 62, alpha: 0.5)

image.unlockFocus()

guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else { fatalError("render failed") }
try! png.write(to: URL(fileURLWithPath: out))
print("Wrote \(out)")
