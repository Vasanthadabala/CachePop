import AppKit
import Darwin
import Synchronization
import UniformTypeIdentifiers

/// File and app icons, drawn once as small bitmaps and kept.
///
/// macOS hands back icons with every size up to 1024 px; drawing one of those into a 30 pt row
/// on each redraw is what made lists of apps stutter. A bitmap at twice the shown size looks the
/// same on Retina screens and costs next to nothing to draw. Safe to call off the main thread.
///
/// A plain file shows its type's icon, so those are kept by type: one bitmap serves every row of
/// that type. Kept by path, each file in a list of hundreds was drawn again for itself (0.2 to
/// 0.45 ms of CPU, here and in macOS's icon service), and 128 of them filled the cache, so
/// scrolling back drew them again.
nonisolated enum IconCache {
    private static let revision = Mutex<Int>(0)
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        cache.totalCostLimit = 4 * 1_024 * 1_024
        return cache
    }()

    @concurrent
    static func load(forFile path: String, points: CGFloat, fallback: UTType = .item) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        let image = autoreleasepool { icon(forFile: path, points: points, fallback: fallback) }
        return Task.isCancelled ? nil : image
    }

    /// The icon Finder shows for `path`, sized for `points`. A missing file gets `fallback`'s icon.
    static func icon(forFile path: String, points: CGFloat, fallback: UTType = .item) -> NSImage {
        let generation = revision.withLock { $0 }
        let size = Int(points.rounded(.up))
        let pathKey = "\(generation)|\(path)|\(size)|\(fallback.identifier)" as NSString
        if let cached = cache.object(forKey: pathKey) { return cached }
        let type = typeIcon(forFile: path, fallback: fallback)
        let key = type.map { "\(generation)|type:\($0.identifier)|\(size)" as NSString } ?? pathKey
        if type != nil, let cached = cache.object(forKey: key) { return cached }
        let source = if let type {
            NSWorkspace.shared.icon(for: type)
        } else {
            FileManager.default.fileExists(atPath: path)
                ? NSWorkspace.shared.icon(forFile: path)
                : NSWorkspace.shared.icon(for: fallback)
        }
        let image = thumbnail(of: source, points: points)
        let cost = image.representations.reduce(0) { $0 + max($1.pixelsWide, 0) * max($1.pixelsHigh, 0) * 4 }
        revision.withLock {
            if $0 == generation { cache.setObject(image, forKey: key, cost: cost) }
        }
        return image
    }

    /// The type whose icon is all Finder shows for `path`: a plain file's own type, or
    /// `fallback` for a missing one. nil for anything with an icon of its own: folders and
    /// packages (apps among them), links, aliases, locked files and files given a custom icon.
    static func typeIcon(forFile path: String, fallback: UTType) -> UTType? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isAliasFileKey, .isUserImmutableKey, .contentTypeKey]
        guard let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys) else {
            return FileManager.default.fileExists(atPath: path) ? nil : fallback
        }
        guard values.isRegularFile == true, values.isAliasFile != true, values.isUserImmutable != true,
              let type = values.contentType, !hasCustomIcon(path) else { return nil }
        return type
    }

    /// Finder's "has a custom icon" flag, in the file's Finder info.
    static func hasCustomIcon(_ path: String) -> Bool {
        var info = [UInt8](repeating: 0, count: 32)
        guard getxattr(path, "com.apple.FinderInfo", &info, 32, 0, XATTR_NOFOLLOW) >= 10 else { return false }
        return info[8] & 0x04 != 0
    }

    static func clear() { revision.withLock { $0 &+= 1; cache.removeAllObjects() } }

    /// `image` drawn once into a bitmap at twice `points`, for Retina screens.
    static func thumbnail(of image: NSImage, points: CGFloat) -> NSImage {
        let pixels = max(1, Int((points * 2).rounded(.up)))
        var proposed = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        guard let source = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        guard let bitmap = context.makeImage() else { return image }
        return NSImage(cgImage: bitmap, size: NSSize(width: points, height: points))
    }
}
