import AppKit
import ImageIO

struct Shot: Identifiable, Hashable {
    let url: URL
    let date: Date          // when it landed in the folder, not when it was taken
    let size: CGSize        // pixels, orientation applied
    var id: String { url.path }
    var aspect: CGFloat { size.height > 0 ? size.width / size.height : 1.6 }
}

struct ShotGroup: Identifiable {
    var title: String
    var shots: [Shot]                       // newest first
    var id: String { shots.last?.id ?? title }   // the oldest shot, so a group keeps its identity as it grows

    /// Shots this close together are taken to be about the same thing.
    static let gap: TimeInterval = 15 * 60
    static let longest: TimeInterval = 60 * 60

    /// Today and yesterday split into bursts of activity; older shots by day, then by month. Expects newest first.
    static func make(_ shots: [Shot], now: Date = Date(), calendar cal: Calendar = .current) -> [ShotGroup] {
        let style = Date.FormatStyle(locale: cal.locale ?? .current, calendar: cal, timeZone: cal.timeZone)
        func age(_ d: Date) -> Int { max(0, cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day ?? 0) }

        // Oldest to newest, so taking another shot never reshuffles the groups before it.
        var out: [ShotGroup] = []
        for s in shots.reversed() {
            let days = age(s.date)
            if days > 1 {
                let title = older(s.date, days, now, cal, style)
                if out.last?.title == title { out[out.count - 1].shots.insert(s, at: 0) } else { out.append(ShotGroup(title: title, shots: [s])) }
            } else if let g = out.last, let first = g.shots.last?.date, let last = g.shots.first?.date, age(last) == days,
                      s.date.timeIntervalSince(last) <= gap, s.date.timeIntervalSince(first) <= longest {
                out[out.count - 1].shots.insert(s, at: 0)
            } else { out.append(ShotGroup(title: "", shots: [s])) }
        }
        for i in out.indices where out[i].title.isEmpty {
            let from = out[i].shots.last!.date, to = out[i].shots.first!.date
            out[i].title = span(from, to, cal, style)
            if age(to) == 1 { out[i].title = "Yesterday, " + out[i].title }
            else if i == out.count - 1, now.timeIntervalSince(to) < 600 { out[i].title = "Just Now" }
        }
        return out.reversed()
    }

    private static func span(_ a: Date, _ b: Date, _ cal: Calendar, _ style: Date.FormatStyle) -> String {
        if cal.isDate(a, equalTo: b, toGranularity: .minute) { return b.formatted(style.hour().minute()) }
        return (a..<b).formatted(Date.IntervalFormatStyle(locale: style.locale, calendar: cal, timeZone: cal.timeZone).hour().minute())
    }

    private static func older(_ d: Date, _ days: Int, _ now: Date, _ cal: Calendar, _ style: Date.FormatStyle) -> String {
        if days < 7 { return d.formatted(style.weekday(.wide)) }
        if days < 30 { return d.formatted(style.weekday(.abbreviated).month(.abbreviated).day()) }
        let month = style.month(.wide)
        return d.formatted(cal.isDate(d, equalTo: now, toGranularity: .year) ? month : month.year())
    }
}

enum ShotScanner {
    static let extensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tiff", "gif", "webp"]
    static let limit = 80

    /// Blocking: the first read of Desktop waits on a macOS permission prompt. Never call on main.
    /// Returns nil when the folder can't be read, so callers can tell "no access" from "empty".
    static func scan(_ folder: URL, reusing old: [String: Shot]) -> [Shot]? {
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .creationDateKey, .isRegularFileKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return nil }

        let dated: [(URL, Date)] = files.compactMap { url in
            guard extensions.contains(url.pathExtension.lowercased()),
                  let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true,
                  let date = v.addedToDirectoryDate ?? v.creationDate else { return nil }
            return (url, date)
        }.sorted { $0.1 > $1.1 }

        // A dedicated screenshots folder is taken whole; a shared one only for tagged captures.
        let shared = ["Desktop", "Documents", "Downloads"].contains(folder.lastPathComponent)
        var out: [Shot] = []
        for (url, date) in dated {
            if out.count >= limit { break }
            if let known = old[url.path], known.date == date { out.append(known); continue }
            if shared && !hasAttribute("com.apple.metadata:kMDItemIsScreenCapture", url) { continue }
            guard let size = pixelSize(url) else { continue }   // still being written, or not an image
            out.append(Shot(url: url, date: date, size: size))
        }
        return out
    }

    static func hasAttribute(_ name: String, _ url: URL) -> Bool { getxattr(url.path, name, nil, 0, 0, 0) >= 0 }

    static func pixelSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetStatus(src) == .statusComplete,
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? CGFloat,
              let h = p[kCGImagePropertyPixelHeight] as? CGFloat, w > 0, h > 0 else { return nil }
        let rotated = (p[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        return rotated ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }
}

enum Thumbnails {
    private static let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 250; return c }()
    private static let queue = DispatchQueue(label: "perch.thumbs", qos: .userInitiated, attributes: .concurrent)

    static func cached(_ shot: Shot) -> NSImage? { cache.object(forKey: key(shot)) }
    private static func key(_ s: Shot) -> NSString { "\(s.id)|\(s.date.timeIntervalSince1970)" as NSString }

    static func load(_ shot: Shot) async -> NSImage? {
        if let hit = cached(shot) { return hit }
        return await withCheckedContinuation { done in
            queue.async {
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 640,
                ]
                guard let src = CGImageSourceCreateWithURL(shot.url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
                else { return done.resume(returning: nil) }
                let img = NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
                cache.setObject(img, forKey: key(shot))
                done.resume(returning: img)
            }
        }
    }
}

enum Clipboard {
    /// One pasteboard item per shot, carrying the file and, where cheap, the pixels, so it pastes
    /// into Finder and chat apps (file) as well as editors, browsers and terminals (image data).
    static func items(for shots: [Shot]) -> [NSPasteboardItem] {
        shots.map { shot in
            let item = NSPasteboardItem()
            item.setString(shot.url.absoluteString, forType: .fileURL)
            if shot.url.pathExtension.lowercased() == "png" {
                if let d = try? Data(contentsOf: shot.url) { item.setData(d, forType: .png) }
            } else if shots.count == 1, let img = NSImage(contentsOf: shot.url), let tiff = img.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                item.setData(png, forType: .png)
            }
            return item
        }
    }

    @discardableResult
    static func copy(_ shots: [Shot], to pb: NSPasteboard = .general) -> Bool {
        pb.clearContents()
        return pb.writeObjects(items(for: shots))
    }
}
