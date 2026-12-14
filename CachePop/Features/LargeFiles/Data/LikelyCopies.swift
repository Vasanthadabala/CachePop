import AppKit
import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import PDFKit

/// The deeper check that follows the byte-for-byte one: copies that aren't the same bytes but
/// are the same photo, video or document. A converted or re-saved photo, a video with changed
/// metadata, a PDF or Word file re-saved with a new author or date. Found by size, metadata,
/// text and a tiny picture of each, and only ever ticked by hand.
nonisolated enum LikelyCopies {
    static let glanceSide = 64
    /// Out of 255: the average difference two glances may have and still be the same picture.
    /// A photo saved again as JPEG or PNG, or smaller, stays well under it.
    static let averageTolerance = 2.5
    /// A pixel this much brighter or darker than the other's counts as different…
    static let pixelTolerance = 12
    /// …and no more than 1 in 100 may. Another shot of the same scene, even a second later,
    /// moves edges, hands and faces further than that. At 16 × 16 with a looser limit, shots
    /// taken one after the other (IMG_5243 and IMG_5244) were wrongly listed as the same photo.
    static let differentPixelsAllowed = 0.01
    /// Text shorter than this says too little to tell two documents apart.
    static let minimumTextLength = 40

    /// A small grey picture of a photo or a video frame: 64 × 64 brightness values.
    struct Glance: Sendable, Equatable {
        let values: [UInt8]
        /// Width over height of the full picture.
        let aspect: Double
        let mean: Double

        /// The same picture: the same shape, nearly the same brightness on average, and hardly
        /// a pixel that differs.
        func looksLike(_ other: Glance) -> Bool {
            guard values.count == other.values.count, !values.isEmpty,
                  abs(aspect - other.aspect) <= 0.02 * max(aspect, other.aspect),
                  abs(mean - other.mean) <= LikelyCopies.averageTolerance else { return false }
            var total = 0
            var different = 0
            for index in values.indices {
                let difference = abs(Int(values[index]) - Int(other.values[index]))
                total += difference
                if difference > LikelyCopies.pixelTolerance { different += 1 }
            }
            return Double(total) / Double(values.count) <= LikelyCopies.averageTolerance
                && Double(different) <= LikelyCopies.differentPixelsAllowed * Double(values.count)
        }
    }

    /// Sets of likely copies among `candidates`. Extra copies in `identical` sets are listed
    /// already, so only the copy each keeps takes part.
    static func find(in candidates: [FoundFile], identical: [DuplicateSet],
                     progress: @Sendable (String) -> Void = { _ in }) async -> [DuplicateSet] {
        let extras = Set(identical.flatMap { $0.files.dropFirst().map(\.id) })
        var seenStorage = Set<FileReviewIdentity.Storage>()
        var photos: [FoundFile] = [], videos: [FoundFile] = [], pdfs: [FoundFile] = [], words: [FoundFile] = []
        for file in candidates where !extras.contains(file.id) {
            // Hard links are one file. Online-only files would be downloaded just to look at them.
            if let storage = file.identity?.storage, !seenStorage.insert(storage).inserted { continue }
            if isOnlineOnly(file.url) { continue }
            let ext = file.url.pathExtension.lowercased()
            if PhotoScanner.imageExtensions.contains(ext) {
                photos.append(file)
            } else if ext == "pdf" {
                pdfs.append(file)
            } else if ext == "doc" || ext == "docx" {
                words.append(file)
            } else if FileKind.of(file.url) == .videos {
                videos.append(file)
            }
        }

        var sets: [DuplicateSet] = []
        if photos.count > 1 {
            progress("Comparing photos…")
            sets += photoSets(photos)
        }
        if videos.count > 1, !Task.isCancelled {
            progress("Comparing videos…")
            sets += await videoSets(videos)
        }
        if pdfs.count > 1, !Task.isCancelled {
            progress("Comparing PDFs…")
            sets += pdfSets(pdfs)
        }
        if words.count > 1, !Task.isCancelled {
            progress("Comparing Word documents…")
            sets += wordSets(words)
        }
        guard !Task.isCancelled else { return [] }
        return sets.sorted { $0.extraBytes > $1.extraBytes }
    }

    // MARK: Photos

    static func photoSets(_ files: [FoundFile]) -> [DuplicateSet] {
        var looks: [(file: FoundFile, glance: Glance, taken: String?)] = []
        for file in files {
            if Task.isCancelled { return [] }
            autoreleasepool {
                if let look = photoLook(file.url) { looks.append((file, look.glance, look.taken)) }
            }
        }
        return groups(looks, aspect: \.glance.aspect) { first, second in
            mayBeSameShot(first.file.url, second.file.url)
                && sameOrUnknown(first.taken, second.taken)
                && first.glance.looksLike(second.glance)
        }
        .map { makeSet($0.map(\.file), match: .samePhoto) }
    }

    /// A photo's glance, and when it was taken to the fraction of a second, where it says.
    static func photoLook(_ url: URL) -> (glance: Glance, taken: String?)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        var taken = exif?[kCGImagePropertyExifDateTimeOriginal] as? String
        if let date = taken, let fraction = exif?[kCGImagePropertyExifSubsecTimeOriginal] as? String {
            taken = date + "." + fraction
        }

        // Always made from the photo itself, never from a small picture saved inside the file:
        // those are made differently from file to file, and some are cropped.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let glance = glance(of: image) else { return nil }
        return (glance, taken)
    }

    // MARK: Videos

    static func videoSets(_ files: [FoundFile]) async -> [DuplicateSet] {
        var looks: [(file: FoundFile, duration: Double, glances: [Glance], created: Date?)] = []
        for file in files {
            if Task.isCancelled { return [] }
            if let look = await videoLook(file.url) {
                looks.append((file, look.duration, look.glances, look.created))
            }
        }
        return groups(looks, aspect: { $0.glances[0].aspect }) { first, second in
            mayBeSameShot(first.file.url, second.file.url)
                && abs(first.duration - second.duration) <= max(0.1, 0.002 * max(first.duration, second.duration))
                && sameOrUnknown(first.created, second.created)
                && zip(first.glances, second.glances).allSatisfy { $0.looksLike($1) }
        }
        .map { makeSet($0.map(\.file), match: .sameVideo) }
    }

    /// A video's length, glances at the frames a third and two thirds of the way through, and
    /// when it was recorded.
    static func videoLook(_ url: URL) async -> (duration: Double, glances: [Glance], created: Date?)? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration), duration.seconds.isFinite, duration.seconds > 0 else { return nil }
        var created: Date?
        if let item = try? await asset.load(.creationDate) {
            created = try? await item.load(.dateValue)
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 256, height: 256)
        // The exact frame: copies saved differently have their key frames in different places.
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var glances: [Glance] = []
        for fraction in [1.0 / 3, 2.0 / 3] {
            let time = CMTime(seconds: duration.seconds * fraction, preferredTimescale: 600)
            guard let frame = try? await generator.image(at: time).image, let glance = glance(of: frame) else { return nil }
            glances.append(glance)
        }
        return (duration.seconds, glances, created)
    }

    // MARK: Documents

    /// PDFs with the same number of pages and the same text on the first, middle and last page.
    /// Scans with no text are only ever matched byte for byte: forms filled in by hand look
    /// alike from a distance.
    static func pdfSets(_ files: [FoundFile]) -> [DuplicateSet] {
        var byText: [String: [FoundFile]] = [:]
        for file in files {
            if Task.isCancelled { return [] }
            autoreleasepool {
                guard let document = PDFDocument(url: file.url), !document.isLocked, document.pageCount > 0 else { return }
                let count = document.pageCount
                let text = Set([0, count / 2, count - 1]).sorted()
                    .compactMap { document.page(at: $0)?.string }
                    .joined(separator: "\n")
                let normalized = normalize(text)
                if normalized.count >= minimumTextLength {
                    byText["\(count)|\(fingerprint(normalized))", default: []].append(file)
                }
            }
        }
        return byText.values.filter { $0.count > 1 }.map { makeSet($0, match: .sameDocument) }
    }

    /// Word documents with the same text, whatever their author, dates or format (.doc or .docx).
    static func wordSets(_ files: [FoundFile]) -> [DuplicateSet] {
        var byText: [String: [FoundFile]] = [:]
        for file in files {
            if Task.isCancelled { return [] }
            autoreleasepool {
                let type: NSAttributedString.DocumentType = file.url.pathExtension.lowercased() == "doc" ? .docFormat : .officeOpenXML
                guard let text = try? NSAttributedString(url: file.url, options: [.documentType: type], documentAttributes: nil).string
                else { return }
                let normalized = normalize(text)
                guard normalized.count >= minimumTextLength else { return }
                byText[fingerprint(normalized), default: []].append(file)
            }
        }
        return byText.values.filter { $0.count > 1 }.map { makeSet($0, match: .sameDocument) }
    }

    // MARK: Helpers

    /// Items in groups of two or more, each linked to another of its group by `same`. Only items
    /// of about the same shape are compared, so a folder of thousands stays quick.
    static func groups<Item>(_ items: [Item], aspect: (Item) -> Double, same: (Item, Item) -> Bool) -> [[Item]] {
        guard items.count > 1 else { return [] }
        let order = items.indices.sorted { aspect(items[$0]) < aspect(items[$1]) }
        var parent = Array(items.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while parent[index] != index {
                parent[index] = parent[parent[index]]
                index = parent[index]
            }
            return index
        }
        for (position, first) in order.enumerated() {
            if Task.isCancelled { return [] }
            let limit = aspect(items[first]) * 1.02
            for second in order[(position + 1)...] {
                guard aspect(items[second]) <= limit else { break }
                if root(first) != root(second), same(items[first], items[second]) {
                    parent[root(second)] = root(first)
                }
            }
        }
        return Dictionary(grouping: items.indices, by: root).values
            .filter { $0.count > 1 }
            .map { $0.sorted().map { items[$0] } }
    }

    /// A set of likely copies. For photos and videos the largest comes first, as it's likely
    /// the best; for documents the newest, as for identical copies.
    static func makeSet(_ files: [FoundFile], match: DuplicateMatch) -> DuplicateSet {
        let sorted = files.sorted { first, second in
            if match != .sameDocument, first.size != second.size { return first.size > second.size }
            return LargeFilesScanner.isKeptBefore(first, second)
        }
        let id = "likely-" + fingerprint(sorted.map(\.id).sorted().joined(separator: "\n"))
        return DuplicateSet(id: id, files: sorted, match: match)
    }

    static func glance(of image: CGImage) -> Glance? {
        guard image.width > 0, image.height > 0 else { return nil }
        let aspect = Double(image.width) / Double(image.height)
        return drawGlance(aspect: aspect) { context, rect in
            context.interpolationQuality = .high
            context.draw(image, in: rect)
        }
    }

    /// Draws a picture on white into 64 × 64 grey pixels.
    private static func drawGlance(aspect: Double, draw: (CGContext, CGRect) -> Void) -> Glance? {
        let side = glanceSide
        var values = [UInt8](repeating: 0, count: side * side)
        let drawn = values.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(rect)
            draw(context, rect)
            return true
        }
        guard drawn else { return nil }
        let mean = Double(values.reduce(0) { $0 + Int($1) }) / Double(values.count)
        return Glance(values: values, aspect: aspect, mean: mean)
    }

    /// Lower case, with every run of spaces and line breaks as one space.
    static func normalize(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func fingerprint(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// False for two different shots by their camera names: IMG_5243 and IMG_5244 were taken
    /// one after the other, however alike they look. "IMG_5243.png" and "IMG_5243 copy.jpg"
    /// may be the same shot, and names without a shot number say nothing.
    static func mayBeSameShot(_ first: URL, _ second: URL) -> Bool {
        guard let one = shotNumber(first), let other = shotNumber(second), one.prefix == other.prefix else { return true }
        return one.number == other.number
    }

    /// "IMG_5243.JPG" → ("img", "5243"); "DSC01234.ARW" → ("dsc", "01234"). A Finder copy
    /// suffix ("IMG_5243 copy", "IMG_5243 (1)") is ignored.
    static func shotNumber(_ url: URL) -> (prefix: String, number: String)? {
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
            .replacingOccurrences(of: "( copy( [0-9]+)?| \\([0-9]+\\)| [0-9]+)$", with: "", options: .regularExpression)
        guard let match = name.wholeMatch(of: #/([a-z]+)[_-]?([0-9]{3,})/#) else { return nil }
        return (String(match.1), String(match.2))
    }

    private static func sameOrUnknown<Value: Equatable>(_ first: Value?, _ second: Value?) -> Bool {
        first == nil || second == nil || first == second
    }

    /// True for a cloud file whose contents aren't on this Mac: reading it would download it.
    static func isOnlineOnly(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return true }
        // SF_DATALESS
        return info.st_flags & 0x4000_0000 != 0
    }
}
