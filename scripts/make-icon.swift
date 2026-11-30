// Draws the Headroom app icon into an .iconset: three accounts' bars under a ceiling —
// the gap above them is the headroom. Same tile style as Pulse (gradient squircle, 10% inset).
// Usage: swift scripts/make-icon.swift <out.iconset>
import AppKit

let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = s * 0.1
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let bg = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    NSGradient(colors: [NSColor(red: 0.09, green: 0.21, blue: 0.19, alpha: 1),
                        NSColor(red: 0.06, green: 0.08, blue: 0.14, alpha: 1)])!.draw(in: bg, angle: -60)

    let W = rect.width, x0 = rect.minX, y0 = rect.minY
    // the ceiling
    let ceil = NSBezierPath()
    ceil.move(to: NSPoint(x: x0 + W * 0.22, y: y0 + W * 0.74))
    ceil.line(to: NSPoint(x: x0 + W * 0.78, y: y0 + W * 0.74))
    ceil.lineWidth = W * 0.05; ceil.lineCapStyle = .round
    NSColor.white.setStroke(); ceil.stroke()

    // three bars: a faint full-height track, filled in lime to each account's usage
    let lime = NSColor(red: 0.77, green: 0.94, blue: 0.29, alpha: 1)
    let bw = W * 0.12, base = y0 + W * 0.24, top = y0 + W * 0.64
    for (i, h) in [CGFloat(0.55), 0.85, 0.4].enumerated() {
        let cx = x0 + W * (0.32 + CGFloat(i) * 0.18)
        NSColor.white.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: NSRect(x: cx - bw / 2, y: base, width: bw, height: top - base),
                     xRadius: bw / 2, yRadius: bw / 2).fill()
        lime.setFill()
        NSBezierPath(roundedRect: NSRect(x: cx - bw / 2, y: base, width: bw, height: (top - base) * h),
                     xRadius: bw / 2, yRadius: bw / 2).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! draw(base).write(to: URL(fileURLWithPath: "\(out)/icon_\(base)x\(base).png"))
    try! draw(base * 2).write(to: URL(fileURLWithPath: "\(out)/icon_\(base)x\(base)@2x.png"))
}
