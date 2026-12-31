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
    /// The larger grey picture a match is checked with, and the blocks it's compared in.
    static let closeupSide = 512
    static let closeupBlock = 8
    /// The most any one block may differ, out of 255 on average. Two screenshots of one app that
    /// differ in a single digit reach 45 there, and at 64 × 64 looked the same; a picture saved
    /// again as a small, poor JPEG stays under 31.
    static let blockTolerance = 38.0
    /// Below this difference between its lightest and darkest parts, a picture is one flat shade:
    /// white drawing on a clear background, or a black frame. All of those look alike.
    static let minimumContrast = 24
    /// A Word file bigger than this is mostly pictures, and reading it takes about its size in memory.
    static let maximumWordSize: Int64 = 50_000_000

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
                     progress: @escaping @Sendable (FileScanProgress) -> Void = { _ in }) async -> [DuplicateSet] {
        let extras = Set(identical.flatMap { $0.files.dropFirst().map(\.id) })
        var seenStorage = Set<FileReviewIdentity.Storage>()
        var photos: [FoundFile] = [], videos: [FoundFile] = [], pdfs: [FoundFile] = [], words: [FoundFile] = []
        for (index, file) in candidates.enumerated() {
            if Task.isCancelled { return [] }
            if index.isMultiple(of: max(candidates.count / 100, 1)) {
                progress(FileScanProgress.counted("Preparing similar-copy checks…", completed: index, total: candidates.count)
                    .scaled(to: 0...0.05))
            }
            guard !extras.contains(file.id) else { continue }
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

        // Only types with at least two candidates will be compared. Each gets a share of the
        // remaining progress based on how many files are in that type.
        let total = max([photos, videos, pdfs, words].filter { $0.count > 1 }.reduce(0) { $0 + $1.count }, 1)
        func categoryProgress(start: Int, count: Int) -> @Sendable (FileScanProgress) -> Void {
            let lower = 0.05 + 0.95 * (Double(start) / Double(total))
            let upper = 0.05 + 0.95 * (Double(start + count) / Double(total))
            return { progress($0.scaled(to: lower...upper)) }
        }

        var completed = 0
        var sets: [DuplicateSet] = []
        if photos.count > 1 {
            sets += photoSets(photos, progress: categoryProgress(start: completed, count: photos.count))
            completed += photos.count
        }
        if videos.count > 1, !Task.isCancelled {
            sets += await videoSets(videos, progress: categoryProgress(start: completed, count: videos.count))
            completed += videos.count
        }
        if pdfs.count > 1, !Task.isCancelled {
            sets += pdfSets(pdfs, progress: categoryProgress(start: completed, count: pdfs.count))
            completed += pdfs.count
        }
        if words.count > 1, !Task.isCancelled {
            sets += wordSets(words, progress: categoryProgress(start: completed, count: words.count))
        }
        guard !Task.isCancelled else { return [] }
        progress(FileScanProgress(detail: "Finished checking similar copies", fraction: 1))
        return sets.sorted { $0.extraBytes > $1.extraBytes }
    }

    // MARK: Photos

    static func photoSets(_ files: [FoundFile], progress: @Sendable (FileScanProgress) -> Void = { _ in }) -> [DuplicateSet] {
        // What the files say about themselves takes under a millisecond each. Making a glance
        // takes up to 300, so only a photo that something could be a copy of gets one.
        var facts: [PhotoFacts] = []
        for (index, file) in files.enumerated() {
            if Task.isCancelled { return [] }
            if index.isMultiple(of: 25) {
                progress(FileScanProgress.counted("Reading photo details…", completed: index, total: files.count).scaled(to: 0...0.2))
            }
            autoreleasepool {
                if let fact = photoFacts(file) { facts.append(fact) }
            }
        }
        facts = withPossiblePartner(facts, by: \.aspect, reach: { $0 * 1.03 }) { $0.mayBeCopy(of: $1) }

        var looks: [(facts: PhotoFacts, glance: Glance)] = []
        for (index, fact) in facts.enumerated() {
            if Task.isCancelled { return [] }
            if index.isMultiple(of: 5) {
                progress(FileScanProgress.counted("Comparing photos…", completed: index, total: facts.count).scaled(to: 0.2...0.75))
            }
            autoreleasepool {
                if let image = thumbnail(of: fact.file.url, side: 256), let glance = glance(of: image) { looks.append((fact, glance)) }
            }
        }
        let closeups = Closeups()
        return groups(looks, by: \.glance.aspect, reach: { $0 * 1.02 }, mayMatch: { $0.facts.mayBeCopy(of: $1.facts) },
                      progress: { progress(FileScanProgress.counted("Checking matching photos…", completed: $0, total: $1).scaled(to: 0.75...1)) }) { first, second in
            first.glance.looksLike(second.glance) && closeups.match(first.facts, second.facts)
        }
        .map { makeSet($0.map(\.facts.file), match: .samePhoto) }
    }

    /// What a photo's file says without reading the picture itself.
    struct PhotoFacts {
        let file: FoundFile
        /// Width over height, the way up it's shown.
        let aspect: Double
        /// The shorter side, in pixels.
        let shortSide: Int
        /// Pages of a TIFF, or frames of a GIF: only the first is compared.
        let pages: Int
        /// When it was taken, to the fraction of a second, where it says.
        let taken: String?
        let shot: Shot?

        func mayBeCopy(of other: PhotoFacts) -> Bool {
            pages == other.pages && sameOrUnknown(taken, other.taken) && !Shot.differ(shot, other.shot)
        }
    }

    static func photoFacts(_ file: FoundFile) -> PhotoFacts? {
        guard let source = CGImageSourceCreateWithURL(file.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        var taken = exif?[kCGImagePropertyExifDateTimeOriginal] as? String
        if let date = taken, let fraction = exif?[kCGImagePropertyExifSubsecTimeOriginal] as? String {
            taken = date + "." + fraction
        }
        // Orientations 5 to 8 are turned on their side.
        let isTurned = (properties[kCGImagePropertyOrientation] as? Int).map { $0 >= 5 } ?? false
        return PhotoFacts(file: file, aspect: isTurned ? Double(height) / Double(width) : Double(width) / Double(height),
                          shortSide: min(width, height), pages: CGImageSourceGetCount(source), taken: taken, shot: Shot(file.url))
    }

    /// Always made from the photo itself, never from a small picture saved inside the file: those
    /// are made differently from file to file, and some are cropped.
    private static func thumbnail(of url: URL, side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The closer look at photos whose glances match: a receipt, a form or a screenshot differs
    /// from the next one only in a line of text, which a glance is too small to show.
    private final class Closeups {
        private struct Key: Hashable { let id: String; let side: Int }
        private var made: [Key: [UInt8]] = [:]
        /// 256 KB each.
        private static let limit = 48

        func match(_ first: PhotoFacts, _ second: PhotoFacts) -> Bool {
            // No larger than the smaller of the two, which has no more detail to compare.
            let side = min(LikelyCopies.closeupSide, max(64, min(first.shortSide, second.shortSide) / 8 * 8))
            guard let one = closeup(first, side: side), let other = closeup(second, side: side) else { return false }
            return LikelyCopies.sameUpClose(one, other, side: side)
        }

        private func closeup(_ photo: PhotoFacts, side: Int) -> [UInt8]? {
            let key = Key(id: photo.file.id, side: side)
            if let known = made[key] { return known }
            guard let image = LikelyCopies.thumbnail(of: photo.file.url, side: side * 2),
                  let values = LikelyCopies.greyValues(side: side, draw: { $0.draw(image, in: $1) }) else { return nil }
            if made.count >= Self.limit { made.removeAll(keepingCapacity: true) }
            made[key] = values
            return values
        }
    }

    /// Whether no block of the two pictures differs by more than saving one again explains, and
    /// there's something in them to compare.
    static func sameUpClose(_ first: [UInt8], _ second: [UInt8], side: Int) -> Bool {
        guard first.count == side * side, second.count == first.count, hasContrast(first), hasContrast(second) else { return false }
        let block = closeupBlock
        let limit = Int(blockTolerance * Double(block * block))
        return first.withUnsafeBufferPointer { one in
            second.withUnsafeBufferPointer { other in
                for top in stride(from: 0, to: side - block + 1, by: block) {
                    for left in stride(from: 0, to: side - block + 1, by: block) {
                        var total = 0
                        for row in top..<(top + block) {
                            for index in (row * side + left)..<(row * side + left + block) {
                                total += abs(Int(one[index]) - Int(other[index]))
                            }
                        }
                        if total > limit { return false }
                    }
                }
                return true
            }
        }
    }

    static func hasContrast(_ values: [UInt8]) -> Bool {
        guard let darkest = values.min(), let lightest = values.max() else { return false }
        return Int(lightest) - Int(darkest) >= minimumContrast
    }

    // MARK: Videos

    private struct VideoFacts {
        let file: FoundFile
        let duration: Double
        let created: Date?
        let shot: Shot?

        func mayBeCopy(of other: VideoFacts) -> Bool {
            abs(duration - other.duration) <= max(0.1, 0.002 * max(duration, other.duration))
                && sameOrUnknown(created, other.created) && !Shot.differ(shot, other.shot)
        }
    }

    static func videoSets(_ files: [FoundFile], progress: @Sendable (FileScanProgress) -> Void = { _ in }) async -> [DuplicateSet] {
        // As for photos: lengths first, and frames only of videos as long as another one.
        var facts: [VideoFacts] = []
        for (index, file) in files.enumerated() {
            if Task.isCancelled { return [] }
            if index.isMultiple(of: 10) {
                progress(FileScanProgress.counted("Reading video details…", completed: index, total: files.count).scaled(to: 0...0.2))
            }
            if let fact = await videoFacts(file) { facts.append(fact) }
        }
        facts = withPossiblePartner(facts, by: \.duration, reach: { max($0 + 0.1, $0 * 1.003) }) { $0.mayBeCopy(of: $1) }

        var looks: [(facts: VideoFacts, glances: [Glance])] = []
        for (index, fact) in facts.enumerated() {
            if Task.isCancelled { return [] }
            if index.isMultiple(of: 5) {
                progress(FileScanProgress.counted("Comparing videos…", completed: index, total: facts.count).scaled(to: 0.2...0.75))
            }
            // Two black or blank frames say nothing about what's in the video.
            if let glances = await videoGlances(fact), glances.contains(where: { hasContrast($0.values) }) { looks.append((fact, glances)) }
        }
        return groups(looks, by: { $0.glances[0].aspect }, reach: { $0 * 1.02 }, mayMatch: { $0.facts.mayBeCopy(of: $1.facts) },
                      progress: { progress(FileScanProgress.counted("Checking matching videos…", completed: $0, total: $1).scaled(to: 0.75...1)) }) { first, second in
            zip(first.glances, second.glances).allSatisfy { $0.looksLike($1) }
        }
        .map { makeSet($0.map(\.facts.file), match: .sameVideo) }
    }

    /// A video's length, and when it was recorded.
    private static func videoFacts(_ file: FoundFile) async -> VideoFacts? {
        let asset = AVURLAsset(url: file.url)
        guard let duration = try? await asset.load(.duration), duration.seconds.isFinite, duration.seconds > 0 else { return nil }
        var created: Date?
        if let item = try? await asset.load(.creationDate) {
            created = try? await item.load(.dateValue)
        }
        return VideoFacts(file: file, duration: duration.seconds, created: created, shot: Shot(file.url))
    }

    /// Glances at the frames a third and two thirds of the way through.
    private static func videoGlances(_ facts: VideoFacts) async -> [Glance]? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: facts.file.url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 256, height: 256)
        // The exact frame: copies saved differently have their key frames in different places.
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var glances: [Glance] = []
        for fraction in [1.0 / 3, 2.0 / 3] {
            let time = CMTime(seconds: facts.duration * fraction, preferredTimescale: 600)
            guard let frame = try? await generator.image(at: time).image, let glance = glance(of: frame) else { return nil }
            glances.append(glance)
        }
        return glances
    }

    // MARK: Documents

    /// PDFs with the same number of pages, the same text on every page and the same fields and
    /// notes filled in. The first, middle and last page find which could match, so only those
    /// are read in full. Scans with no text are only ever matched byte for byte: forms filled in
    /// by hand look alike from a distance.
    static func pdfSets(_ files: [FoundFile], progress: @Sendable (FileScanProgress) -> Void = { _ in }) -> [DuplicateSet] {
        var byText: [String: [FoundFile]] = [:]
        for (index, file) in files.enumerated() {
            if Task.isCancelled { return [] }
            if index.isMultiple(of: 10) {
                progress(FileScanProgress.counted("Comparing PDFs…", completed: index, total: files.count).scaled(to: 0...0.4))
            }
            autoreleasepool {
                // Asked here first: PDFKit never lets go of a file it can't read as a PDF, one
                // that stopped downloading for example.
                guard let provider = CGDataProvider(url: file.url as CFURL), CGPDFDocument(provider) != nil,
                      let document = PDFDocument(url: file.url), !document.isLocked, document.pageCount > 0 else { return }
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
        var matched: [[FoundFile]] = []
        let candidateGroups = byText.values.filter { $0.count > 1 }
        let total = candidateGroups.reduce(0) { $0 + $1.count }
        var completed = 0
        for candidates in candidateGroups {
            var byContents: [String: [FoundFile]] = [:]
            for file in candidates {
                if Task.isCancelled { return [] }
                if completed.isMultiple(of: 10) {
                    progress(FileScanProgress.counted("Checking matching PDFs…", completed: completed, total: total).scaled(to: 0.4...1))
                }
                if let contents = pdfContents(file.url) { byContents[contents, default: []].append(file) }
                completed += 1
            }
            matched += byContents.values.filter { $0.count > 1 }
        }
        return matched.map { makeSet($0, match: .sameDocument) }
    }

    /// A fingerprint of everything written in a PDF: each page's text, and what's in its form
    /// fields, notes and signatures, which the text leaves out. Nil when it can't all be read.
    private static func pdfContents(_ url: URL) -> String? {
        autoreleasepool {
            guard let document = PDFDocument(url: url) else { return nil }
            var hash = SHA256()
            for index in 0..<document.pageCount {
                if Task.isCancelled { return nil }
                let isRead = autoreleasepool { () -> Bool in
                    guard let page = document.page(at: index) else { return false }
                    var parts = [normalize(page.string ?? "")]
                    for note in page.annotations {
                        parts.append([note.type ?? "", note.fieldName ?? "", note.widgetStringValue ?? "",
                                      "\(note.buttonWidgetState.rawValue)", note.contents ?? ""].joined(separator: "\u{1F}"))
                    }
                    hash.update(data: Data(parts.joined(separator: "\u{1E}").utf8))
                    hash.update(data: Data([0x1D]))
                    return true
                }
                guard isRead else { return nil }
            }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }

    /// Word documents with the same text, whatever their author, dates or format (.doc or .docx).
    static func wordSets(_ files: [FoundFile], progress: @Sendable (FileScanProgress) -> Void = { _ in }) -> [DuplicateSet] {
        var byText: [String: [FoundFile]] = [:]
        let eligible = files.filter { $0.size <= maximumWordSize }
        for (index, file) in eligible.enumerated() {
            if Task.isCancelled { return [] }
            if index.isMultiple(of: 10) { progress(.counted("Comparing Word documents…", completed: index, total: eligible.count)) }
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

    /// The items another one may match, in order of `value`. Each is only compared with those
    /// up to `reach` of its own value, and no longer than it takes to find one.
    static func withPossiblePartner<Item>(_ items: [Item], by value: (Item) -> Double, reach: (Double) -> Double,
                                          mayMatch: (Item, Item) -> Bool) -> [Item] {
        let order = items.indices.sorted { value(items[$0]) < value(items[$1]) }
        var hasPartner = [Bool](repeating: false, count: items.count)
        for (position, first) in order.enumerated() {
            if Task.isCancelled { return [] }
            let limit = reach(value(items[first]))
            for second in order[(position + 1)...] {
                guard value(items[second]) <= limit else { break }
                if hasPartner[first], hasPartner[second] { continue }
                if mayMatch(items[first], items[second]) { hasPartner[first] = true; hasPartner[second] = true }
            }
        }
        return order.filter { hasPartner[$0] }.map { items[$0] }
    }

    /// Items in groups of two or more, each linked to another of its group by `same`, where every
    /// two of a group may match. Without that, a copy that has lost its date joined two different
    /// shots that both look like it. Only items within `reach` of each other's value are
    /// compared, and `mayMatch`, which costs next to nothing, is asked first.
    static func groups<Item>(_ items: [Item], by value: (Item) -> Double, reach: (Double) -> Double,
                             mayMatch: (Item, Item) -> Bool, progress: (Int, Int) -> Void = { _, _ in },
                             same: (Item, Item) -> Bool) -> [[Item]] {
        guard items.count > 1 else { return [] }
        let order = items.indices.sorted { value(items[$0]) < value(items[$1]) }
        var group = Array(items.indices)
        var members = items.indices.map { [$0] }
        for (position, first) in order.enumerated() {
            if Task.isCancelled { return [] }
            if position.isMultiple(of: max(order.count / 100, 1)) { progress(position, order.count) }
            let limit = reach(value(items[first]))
            // What a comparison leaves behind goes with each row, not at the end of them all.
            autoreleasepool {
                for second in order[(position + 1)...] {
                    guard value(items[second]) <= limit else { break }
                    let one = group[first], other = group[second]
                    guard one != other, mayMatch(items[first], items[second]), same(items[first], items[second]),
                          members[one].allSatisfy({ a in members[other].allSatisfy { mayMatch(items[a], items[$0]) } }) else { continue }
                    for member in members[other] { group[member] = one }
                    members[one] += members[other]
                    members[other] = []
                }
            }
        }
        return members.filter { $0.count > 1 }.map { $0.sorted().map { items[$0] } }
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
        guard let values = greyValues(side: glanceSide, draw: draw) else { return nil }
        let mean = Double(values.reduce(0) { $0 + Int($1) }) / Double(values.count)
        return Glance(values: values, aspect: aspect, mean: mean)
    }

    /// Draws a picture on white into `side` × `side` grey pixels.
    private static func greyValues(side: Int, draw: (CGContext, CGRect) -> Void) -> [UInt8]? {
        var values = [UInt8](repeating: 0, count: side * side)
        let drawn = values.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(rect)
            context.interpolationQuality = .high
            draw(context, rect)
            return true
        }
        return drawn ? values : nil
    }

    /// Lower case, with every run of spaces and line breaks as one space.
    static func normalize(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func fingerprint(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// A camera's name and number for a shot, read from the file's name once: worked out again for
    /// every two photos compared, it took minutes for a few thousand.
    struct Shot: Equatable {
        let prefix: String
        let number: String

        init?(_ url: URL) {
            guard let name = LikelyCopies.shotNumber(url) else { return nil }
            prefix = name.prefix
            number = name.number
        }

        /// Two different shots by their names: IMG_5243 and IMG_5244 were taken one after the
        /// other, however alike they look. "IMG_5243.png" and "IMG_5243 copy.jpg" may be the same
        /// shot, and names without a shot number say nothing.
        static func differ(_ first: Shot?, _ second: Shot?) -> Bool {
            guard let first, let second, first.prefix == second.prefix else { return false }
            return first.number != second.number
        }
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
