import AppKit
import CoreImage.CIFilterBuiltins
import UniformTypeIdentifiers

enum Tool: String, CaseIterable {
    case select, arrow, line, rect, ellipse, text, counter, highlight, pen, blur, crop

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rect: "rectangle"
        case .ellipse: "circle"
        case .text: "textformat"
        case .counter: "1.circle.fill"
        case .highlight: "highlighter"
        case .pen: "pencil.and.scribble"
        case .blur: "checkerboard.rectangle"
        case .crop: "crop"
        }
    }
    var title: String {
        switch self {
        case .rect: "Rectangle"
        case .counter: "Number"
        case .blur: "Pixelate"
        default: rawValue.capitalized
        }
    }
    var key: String {
        switch self {
        case .select: "v"
        case .ellipse: "o"
        case .counter: "n"
        default: String(rawValue.first!)
        }
    }
    var isBox: Bool { self == .rect || self == .ellipse || self == .blur }
    var isLine: Bool { self == .arrow || self == .line }
    var isStroke: Bool { self == .pen || self == .highlight }
}

enum Paint: Int, CaseIterable {
    case red, orange, yellow, green, blue, purple, black, white
    var name: String { ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Black", "White"][rawValue] }
    var color: NSColor {
        let hex = [0xFF3B30, 0xFF9500, 0xFFD60A, 0x30C04F, 0x0A84FF, 0xAF52DE, 0x111111, 0xFFFFFF][rawValue]
        return NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    var isLight: Bool { self == .yellow || self == .white }
}

/// One annotation, in image pixels with the origin at the top left.
struct Mark: Identifiable, Equatable {
    let id = UUID()
    let tool: Tool
    var a: CGPoint
    var b: CGPoint
    var points: [CGPoint] = []
    var paint: Paint
    var width: CGFloat
    var text = ""
    var number = 0

    var box: CGRect { CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)) }
    var radius: CGFloat { width * 3.4 }
    var font: NSFont { Self.font(width * 5) }
    static func font(_ size: CGFloat) -> NSFont {
        let f = NSFont.systemFont(ofSize: size, weight: .bold)
        return f.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? f
    }

    var bounds: CGRect {
        switch tool {
        case .text: return CGRect(origin: a, size: (text as NSString).size(withAttributes: [.font: font]))
        case .counter: return CGRect(x: a.x - radius, y: a.y - radius, width: radius * 2, height: radius * 2)
        case .pen, .highlight:
            let xs = points.map(\.x), ys = points.map(\.y)
            guard let x = xs.min(), let y = ys.min() else { return .zero }
            return CGRect(x: x, y: y, width: xs.max()! - x, height: ys.max()! - y)
        default: return box
        }
    }

    var handles: [CGPoint] {
        if tool.isLine { return [a, b] }
        if tool.isBox { return [a, CGPoint(x: b.x, y: a.y), b, CGPoint(x: a.x, y: b.y)] }
        return []
    }

    mutating func moveHandle(_ i: Int, to p: CGPoint) {
        if tool.isLine { if i == 0 { a = p } else { b = p }; return }
        switch i {
        case 0: a = p
        case 1: b.x = p.x; a.y = p.y
        case 2: b = p
        default: a.x = p.x; b.y = p.y
        }
    }

    mutating func offset(_ d: CGPoint) {
        func m(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + d.x, y: p.y + d.y) }
        a = m(a); b = m(b); points = points.map(m)
    }

    /// `inside` also accepts clicks in the empty middle of a shape.
    func hit(_ p: CGPoint, _ slop: CGFloat, inside: Bool) -> Bool {
        let reach = width / 2 + slop
        switch tool {
        case .arrow, .line: return Self.distance(p, a, b) < reach + (tool == .arrow ? width / 2 : 0)
        case .pen, .highlight:
            let r = tool == .highlight ? width * 2.5 + slop : reach
            if points.count == 1 { return hypot(points[0].x - p.x, points[0].y - p.y) < r }
            return zip(points, points.dropFirst()).contains { Self.distance(p, $0, $1) < r }
        case .rect, .ellipse:
            let outer = box.insetBy(dx: -reach, dy: -reach).contains(p)
            return outer && (inside || !box.insetBy(dx: reach, dy: reach).contains(p))
        default: return bounds.insetBy(dx: -slop, dy: -slop).contains(p)
        }
    }

    static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y, l = dx * dx + dy * dy
        let t = l == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l))
        return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
    }
}

/// The picture being annotated, plus the drawing shared by the editor and the exported file.
final class Picture {
    let base: CGImage
    let dpi: CGFloat?
    var size: CGSize { CGSize(width: base.width, height: base.height) }
    var rect: CGRect { CGRect(origin: .zero, size: size) }
    /// Stroke unit, so marks look the same on a small crop and a full display.
    var unit: CGFloat { max(1.5, max(size.width, size.height) / 900) }

    init?(_ url: URL) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        dpi = p?[kCGImagePropertyDPIWidth] as? CGFloat
        let img: CGImage?
        if (p?[kCGImagePropertyOrientation] as? Int ?? 1) == 1 { img = CGImageSourceCreateImageAtIndex(src, 0, nil) }
        else {
            let longest = max(p?[kCGImagePropertyPixelWidth] as? Int ?? 0, p?[kCGImagePropertyPixelHeight] as? Int ?? 0)
            img = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: longest] as CFDictionary)
        }
        guard let img else { return nil }
        base = img
    }

    private var mosaics: [Int: CGImage] = [:]
    /// The whole picture in blocks; the size control sets how coarse.
    private func mosaic(_ block: Int) -> CGImage? {
        if let hit = mosaics[block] { return hit }
        let f = CIFilter.pixellate()
        let input = CIImage(cgImage: base)
        f.inputImage = input.clampedToExtent()
        f.scale = Float(block)
        f.center = .zero
        let out = f.outputImage.flatMap { CIContext().createCGImage($0, from: input.extent, format: .RGBA8, colorSpace: colorSpace) }
        mosaics[block] = out
        return out
    }

    private var colorSpace: CGColorSpace {
        if let c = base.colorSpace, c.model == .rgb, c.supportsOutput { return c }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }

    /// `ctx` must be top-left origin, scaled to image pixels. `scale` is device pixels per image pixel, for shadows.
    func draw(_ marks: [Mark], in ctx: CGContext, scale: CGFloat) {
        ctx.interpolationQuality = .high
        image(base, ctx)
        for m in marks { draw(m, ctx, scale) }
    }

    private func image(_ img: CGImage, _ ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: size.height); ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: rect)
        ctx.restoreGState()
    }

    private func draw(_ m: Mark, _ ctx: CGContext, _ scale: CGFloat) {
        ctx.saveGState(); defer { ctx.restoreGState() }
        let color = m.paint.color.cgColor, w = m.width
        ctx.setStrokeColor(color); ctx.setFillColor(color)
        ctx.setLineWidth(w); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        if m.tool != .blur && m.tool != .highlight {
            ctx.setShadow(offset: .zero, blur: 0.9 * w * scale, color: CGColor(gray: 0, alpha: 0.35))
        }
        switch m.tool {
        case .arrow: arrow(m, ctx)
        case .line: ctx.move(to: m.a); ctx.addLine(to: m.b); ctx.strokePath()
        case .rect:
            let r = min(w * 1.2, m.box.width / 2, m.box.height / 2)
            ctx.addPath(CGPath(roundedRect: m.box, cornerWidth: r, cornerHeight: r, transform: nil)); ctx.strokePath()
        case .ellipse: ctx.strokeEllipse(in: m.box)
        case .pen: ctx.addPath(smooth(m.points)); ctx.strokePath()
        case .highlight:
            ctx.setBlendMode(.multiply); ctx.setAlpha(0.55)
            ctx.setLineWidth(w * 5); ctx.addPath(smooth(m.points)); ctx.strokePath()
        case .blur:
            guard let p = mosaic(max(12, Int(w * 4))) else { return }
            ctx.clip(to: m.box); ctx.interpolationQuality = .none; image(p, ctx)
        case .counter:
            ctx.fillEllipse(in: m.bounds)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            let s = NSAttributedString(string: "\(m.number)", attributes: [
                .font: Mark.font(m.radius * (m.number > 9 ? 0.95 : 1.2)), .foregroundColor: m.paint.isLight ? NSColor.black : .white])
            let sz = s.size()
            string(s, CGPoint(x: m.a.x - sz.width / 2, y: m.a.y - sz.height / 2), ctx)
        case .text: string(NSAttributedString(string: m.text, attributes: [.font: m.font, .foregroundColor: m.paint.color]), m.a, ctx)
        case .select, .crop: break
        }
    }

    private func string(_ s: NSAttributedString, _ p: CGPoint, _ ctx: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        s.draw(at: p)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// One tapered, filled shape: thin at the tail, broad at the head.
    private func arrow(_ m: Mark, _ ctx: CGContext) {
        let len = hypot(m.b.x - m.a.x, m.b.y - m.a.y)
        guard len > 0.5 else { return }
        let w = min(m.width, len / 5), head = w * 5
        ctx.translateBy(x: m.a.x, y: m.a.y)
        ctx.rotate(by: atan2(m.b.y - m.a.y, m.b.x - m.a.x))
        let neck = len - head * 0.8
        let p = CGMutablePath()
        p.addLines(between: [CGPoint(x: 0, y: -w * 0.2), CGPoint(x: neck, y: -w * 0.95), CGPoint(x: len - head, y: -w * 2.4), CGPoint(x: len, y: 0),
                             CGPoint(x: len - head, y: w * 2.4), CGPoint(x: neck, y: w * 0.95), CGPoint(x: 0, y: w * 0.2)])
        p.closeSubpath()
        ctx.setLineWidth(w * 0.55)
        // As one layer, or the outline would cast its shadow onto the fill.
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addPath(p); ctx.drawPath(using: .fillStroke)
        ctx.endTransparencyLayer()
    }

    private func smooth(_ pts: [CGPoint]) -> CGPath {
        let p = CGMutablePath()
        guard let first = pts.first else { return p }
        p.move(to: first)
        if pts.count < 3 { p.addLine(to: pts.last!); return p }
        for i in 1..<pts.count - 1 {
            p.addQuadCurve(to: CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2), control: pts[i])
        }
        p.addLine(to: pts.last!)
        return p
    }

    func png(_ marks: [Mark], crop: CGRect?) -> Data? {
        let r = (crop ?? rect).integral.intersection(rect)
        guard r.width >= 1, r.height >= 1,
              let ctx = CGContext(data: nil, width: Int(r.width), height: Int(r.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: r.height); ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -r.minX, y: -r.minY)
        draw(marks, in: ctx, scale: 1)
        let out = NSMutableData()
        guard let img = ctx.makeImage(), let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        let props = dpi.map { [kCGImagePropertyDPIWidth: $0, kCGImagePropertyDPIHeight: $0] as CFDictionary }
        CGImageDestinationAddImage(dest, img, props)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}
