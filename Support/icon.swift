// Draws the app icon: swift icon.swift <out.iconset>
import AppKit
let out = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(red: 0.10, green: 0.16, blue: 0.30, alpha: 1), ending: NSColor(red: 0.98, green: 0.55, blue: 0.32, alpha: 1))!.draw(in: body, angle: -90)
    for (i, a) in [(2, 0.45), (1, 0.7), (0, 1.0)] as [(CGFloat, CGFloat)] {
        ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        NSColor.white.withAlphaComponent(a).setFill()
        NSBezierPath(roundedRect: NSRect(x: 230 + i * 48, y: 400 + i * 62, width: 470, height: 300), xRadius: 48, yRadius: 48).fill()
    }
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    NSColor.black.withAlphaComponent(0.45).setFill()
    NSBezierPath(roundedRect: NSRect(x: 520, y: 220, width: 276, height: 110), xRadius: 55, yRadius: 55).fill()
    return rep.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] {
    try! draw(s).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s).png"))
    try! draw(s * 2).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s)@2x.png"))
}
