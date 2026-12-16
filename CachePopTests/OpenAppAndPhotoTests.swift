import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import CachePop

@Suite("Open apps and browser data")
struct OpenAppAndBrowserDataTests {
    @Test func supportServicesAndLookalikeIdentifiersDoNotMeanTheAppIsOpen() {
        let chrome = InUseCheck.runningApp(bundleIDPrefixes: ["com.google.chrome"], executableNames: ["Google Chrome"], name: "Chrome")
        let supportOnly = ProcessSnapshot(runningAppBundleIDs: [
            "com.apple.safariplatformsupport.helper", "com.apple.safaribookmarkssyncagent", "com.google.chromecast"
        ])
        for (check, id, executable) in [(GeneralScanner.safariCheck, "com.apple.safari", "Safari"), (chrome, "com.google.chrome", "Google Chrome")] {
            #expect(inUseReason(for: check, processes: supportOnly) == nil)
            #expect(inUseReason(for: check, processes: ProcessSnapshot(runningAppBundleIDs: [id]))?.contains("is open") == true)
            #expect(inUseReason(for: check, processes: ProcessSnapshot(runningAppBundleIDs: [id + ".helper"]))?.contains("background processes") == true)
            #expect(inUseReason(for: check, processes: ProcessSnapshot(executableNames: [executable])) != nil)
        }
    }

    @MainActor @Test func reviewFollowsSafariWithoutResettingOtherChoices() async throws {
        let fixture = try Fixture()
        try fixture.file("Library/Caches/com.apple.Safari/cache")
        try fixture.file("Library/Logs/a.log", modified: daysAgo(30))
        try fixture.file("Library/Logs/b.log", modified: daysAgo(30))
        let processes = FakeProcessInspector(ProcessSnapshot(runningAppBundleIDs: ["com.apple.safari"]))
        let engine = CleanupEngine(env: fixture.environment(processes: processes))
        let result = await engine.scan()
        let model = CleanUpViewModel(engine: engine)
        model.apply(result)
        let logs = try #require(result.item("general.logs"))
        let first = try #require(logs.entries.first)
        model.setSelected(first, in: logs, false)
        let originalChoices = model.selectedEntryIDs
        // Safari is the only browser here, so Browser caches is locked whole while it's open.
        #expect(model.result.item("general.browserCaches")?.isBlocked == true)

        processes.set(ProcessSnapshot(runningAppBundleIDs: ["com.apple.safariplatformsupport.helper"]))
        await model.refreshRunningApps()
        let safari = try #require(model.result.item("general.browserCaches"))
        #expect(!safari.isBlocked)
        #expect(!model.isSelected(safari), "An item that unlocks still needs an explicit choice.")
        #expect(model.selectedEntryIDs == originalChoices)
        model.setSelected(safari, true)
        model.isConfirming = true
        processes.set(ProcessSnapshot(runningAppBundleIDs: ["com.apple.safari"]))
        await model.refreshRunningApps()
        #expect(model.result.item(safari.id)?.isBlocked == true)
        #expect(!model.isSelected(safari))
        #expect(!model.isConfirming)
        #expect(model.selectedEntryIDs == originalChoices)
        model.setSelected(safari, true)
        #expect(!model.isSelected(safari), "A stale row can't be selected again once the live check blocks it.")
    }

    @Test func processRefreshKeepsPermissionBlocksAndCleaningRechecksTheRealApp() async throws {
        let fixture = try Fixture()
        let file = try fixture.file("Library/Caches/com.apple.Safari/cache")
        let processes = FakeProcessInspector(ProcessSnapshot(runningAppBundleIDs: ["com.apple.safariplatformsupport.helper"]))
        let engine = CleanupEngine(env: fixture.environment(processes: processes))
        let item = try #require(await engine.scan().item("general.browserCaches"))
        #expect(!item.isBlocked)
        var privateItem = item
        privateItem.needsFullDiskAccess = true
        privateItem.blockedReason = "Full Disk Access needed."
        let refreshed = await engine.refreshRunningApps(in: CleanupScanResult(groups: [CleanupGroup(kind: .general, items: [privateItem])]))
        #expect(refreshed.item(item.id)?.blockedReason == privateItem.blockedReason)
        processes.set(ProcessSnapshot(runningAppBundleIDs: ["com.apple.safari"]))
        let report = await engine.clean([CleanupSelection(item: item, action: item.defaultAction)])
        #expect(report.skipped.count == 1)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    /// Clean Up has nothing to do with browsing history, cookies, bookmarks or passwords: a scan
    /// doesn't find them, and the safety rules refuse them whatever asks.
    @Test func browserHistoryAndCookiesAreNeverFoundOrRemoved() async throws {
        let fixture = try Fixture()
        let chrome = "Library/Application Support/Google/Chrome"
        let firefox = "Library/Application Support/Firefox/Profiles/ab12.default-release"
        let data = [
            "Library/Safari/History.db", "Library/Safari/History.db-wal", "Library/Safari/Bookmarks.plist",
            "Library/Cookies/Cookies.binarycookies",
            "Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies",
            "\(chrome)/Default/History", "\(chrome)/Default/Network/Cookies", "\(chrome)/Default/Bookmarks",
            "\(chrome)/Default/Login Data", "\(chrome)/Profile 1/Cookies",
            "Library/Application Support/BraveSoftware/Brave-Browser/Default/History",
            "\(firefox)/places.sqlite", "\(firefox)/cookies.sqlite", "\(firefox)/logins.json"
        ]
        for path in data { try fixture.file(path, bytes: 20_000) }
        for profile in ["\(chrome)/Default", "\(chrome)/Profile 1"] { try fixture.file("\(profile)/Preferences", bytes: 100) }
        // Closed browsers' caches are still found, and cleaning them leaves the rest alone.
        try fixture.file("\(chrome)/Local State", bytes: 100)
        try fixture.file("\(chrome)/Default/Cache/data", bytes: 20_000)
        try fixture.file("Library/Caches/com.apple.Safari/cache", bytes: 20_000)

        for path in data {
            for mode in [PathSafety.Mode.delete, .trash] {
                #expect(PathSafety.violation(for: fixture.url(path), mode: mode, home: fixture.home) != nil, "\(path)")
            }
        }

        let engine = CleanupEngine(env: fixture.environment())
        let result = await engine.scan()
        // Chrome's profile cache and Safari's are both listed under Browser caches.
        #expect(Set(result.item("general.browserCaches")?.entries.map(\.title) ?? []) == ["Google Chrome", "Safari"])
        #expect(result.item("general.safariCache") == nil && result.item("general.appWebCaches") == nil)
        let everything = result.allItems.filter { !$0.isBlocked }.map { CleanupSelection(item: $0, action: $0.defaultAction) }
        _ = await engine.clean(everything)
        #expect(!fixture.exists("\(chrome)/Default/Cache/data"))
        for path in data { #expect(fixture.exists(path), "\(path)") }
    }
}

@Suite("Photo analysis")
struct PhotoAnalysisTests {
    @Test func measuresSharpnessAndExposure() {
        let side = 64
        let checker = (0..<(side * side)).map { index -> UInt8 in ((index % side) / 4 + (index / side) / 4) % 2 == 0 ? 30 : 220 }
        let sharp = PhotoAnalyzer.metrics(gray: checker, width: side, height: side)
        #expect(sharp.sharpness > PhotoQualityPolicy.blurrySharpness)
        #expect(PhotoAnalyzer.issue(for: sharp) == nil)

        let flat = PhotoAnalyzer.metrics(gray: [UInt8](repeating: 128, count: side * side), width: side, height: side)
        #expect(PhotoAnalyzer.issue(for: flat) == nil)

        let black = PhotoAnalyzer.metrics(gray: [UInt8](repeating: 4, count: side * side), width: side, height: side)
        #expect(PhotoAnalyzer.issue(for: black) == .dark, "dark is reported, not blurry")

        let white = PhotoAnalyzer.metrics(gray: [UInt8](repeating: 252, count: side * side), width: side, height: side)
        #expect(PhotoAnalyzer.issue(for: white) == .overexposed)
    }

    @Test func aSharpSubjectOnASoftBackgroundIsSharp() {
        let side = 64
        var pixels = [UInt8](repeating: 120, count: side * side)
        for y in 0..<16 { for x in 0..<16 { pixels[y * side + x] = (x + y) % 2 == 0 ? 20 : 235 } }
        let metrics = PhotoAnalyzer.metrics(gray: pixels, width: side, height: side)
        #expect(metrics.sharpness > PhotoQualityPolicy.blurrySharpness)
        #expect(PhotoAnalyzer.issue(for: metrics) == nil)
    }

    @Test func ambiguousLightAndDarkBackgroundsDoNotHideTheSubject() {
        let side = 128
        for (background, subject): (UInt8, UInt8) in [(0, 180), (255, 75)] {
            let pixels = (0..<(side * side)).map { $0 % side < 18 ? subject : background }
            let metrics = PhotoAnalyzer.metrics(gray: pixels, width: side, height: side)
            #expect(PhotoAnalyzer.issue(for: metrics) == nil)
        }
    }

    @Test func sparseHotPixelsDoNotHideBlurredEdges() {
        let side = 256
        let stripe = (0..<side).map { UInt8($0 % 64 < 32 ? 48 : 208) }
        // A 17-pixel box blur spreads each vertical edge across its neighbourhood.
        let soft = stripe.indices.map { x in
            let sum = (-8...8).reduce(0) { $0 + Int(stripe[(x + $1 + side) % side]) }
            return UInt8(sum / 17)
        }
        let sharpPixels = (0..<(side * side)).map { stripe[$0 % side] }
        var softPixels = (0..<(side * side)).map { soft[$0 % side] }
        softPixels[side * 12 + 12] = 255
        #expect(PhotoAnalyzer.issue(for: PhotoAnalyzer.metrics(gray: sharpPixels, width: side, height: side)) == nil)
        #expect(PhotoAnalyzer.issue(for: PhotoAnalyzer.metrics(gray: softPixels, width: side, height: side)) == .blurry)
    }

    @Test func grainDoesNotMaskDefocusOrCreateStructureInAFlatScene() {
        let side = 257
        // The same grain pattern overlays sharp stripes, soft stripes and a flat midtone.
        var seed: UInt64 = 311
        let noise = (0..<(side * side)).map { _ in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            return Int(seed >> 32) % 41 - 20
        }
        func issue(for row: [Int]) -> PhotoIssue? {
            let pixels = noise.indices.map { UInt8(clamping: row[$0 % side] + noise[$0]) }
            return PhotoAnalyzer.issue(for: PhotoAnalyzer.metrics(gray: pixels, width: side, height: side))
        }
        let sharp = (0..<side).map { $0 % 64 < 32 ? 48 : 208 }
        let soft = (0..<side).map { x in
            (-10...10).reduce(0) { $0 + sharp[(x + $1 + 64) % 64] } / 21
        }
        #expect(issue(for: sharp) == nil)
        #expect(issue(for: soft) == .blurry)
        #expect(issue(for: Array(repeating: 128, count: side)) == nil)
    }

    @Test func retakesMustMatchEveryMemberAndFitInOneTimeWindow() {
        func groups(_ times: [Double], looks: [Float]) -> [[String]] {
            var builder = PhotoGroupBuilder<Float>()
            for index in times.indices {
                let id = String(index)
                let photo = AnalyzedPhoto(id: id, location: .library(id), name: id,
                                          date: Date(timeIntervalSince1970: times[index]),
                                          pixelWidth: 100, pixelHeight: 100, bytes: nil, isFavorite: false,
                                          metrics: PhotoMetrics(sharpness: 100, brightness: 0.5, shadows: 0,
                                                                highlights: 0, lowTone: 40, highTone: 210), issue: nil)
                builder.append(photo, feature: looks[index]) { abs($0 - $1) }
            }
            return builder.finish().similar.map { $0.photos.map(\.id) }
        }
        #expect(groups([0, 30, 60], looks: [0, 0.3, 0.6]) == [["0", "1"]])
        #expect(groups([0, 600, 601], looks: [0, 0, 0]) == [["0", "1"]])
        #expect(groups([0, 30, 60], looks: [0, 0.1, 0.2]) == [["0", "1", "2"]])
        #expect(groups([0, 30, 60], looks: [0, 0.6, 0.35]) == [["1", "2"]])
    }

    @Test func similarShotsMustBeCloseInTimeAndLook() {
        let base = Date(timeIntervalSince1970: 1_000_000)
        let dates: [Date?] = [base, base.addingTimeInterval(30), base.addingTimeInterval(60), base.addingTimeInterval(3_600), nil]
        // 0, 1 and 3 look alike; 2 doesn't; 3 is an hour later; 4 has no date.
        let looks = [0, 0, 9, 0, 0]
        var builder = PhotoGroupBuilder<Int>()
        for index in dates.indices.sorted(by: { (dates[$0] ?? .distantPast) < (dates[$1] ?? .distantPast) }) {
            let photo = AnalyzedPhoto(id: String(index), location: .library(String(index)), name: String(index),
                                      date: dates[index], pixelWidth: 100, pixelHeight: 100, bytes: nil,
                                      isFavorite: false,
                                      metrics: PhotoMetrics(sharpness: 1, brightness: 0.5, shadows: 0, highlights: 0, lowTone: 40, highTone: 210),
                                      issue: nil)
            builder.append(photo, feature: looks[index]) { $0 == $1 ? 0.1 : 1.0 }
        }
        let groups = builder.finish().similar.map { Set($0.photos.map(\.id)) }
        #expect(groups == [Set(["0", "1"])])
    }

    @Test func favouritesAndCleanShotsAreKept() {
        func photo(_ id: String, favourite: Bool = false, issue: PhotoIssue? = nil, sharpness: Double) -> AnalyzedPhoto {
            AnalyzedPhoto(id: id, location: .library(id), name: id, date: nil, pixelWidth: 100, pixelHeight: 100, bytes: nil,
                          isFavorite: favourite, metrics: PhotoMetrics(sharpness: sharpness, brightness: 0.5, shadows: 0, highlights: 0, lowTone: 40, highTone: 210),
                          issue: issue)
        }
        let sharp = photo("sharp", sharpness: 900)
        let favourite = photo("favourite", favourite: true, sharpness: 100)
        let blurry = photo("blurry", issue: .blurry, sharpness: 2_000)
        #expect([sharp, blurry, favourite].sorted(by: PhotoScanner.isBetter).map(\.id) == ["favourite", "sharp", "blurry"])

        let higherResolution = AnalyzedPhoto(id: "large", location: .library("large"), name: "large", date: nil,
                                         pixelWidth: 200, pixelHeight: 200, bytes: nil, isFavorite: false,
                                         metrics: sharp.metrics, issue: nil)
        let marginallySharper = photo("small", sharpness: 901)
        let clearlySharper = photo("focused", sharpness: 1_500)
        #expect([marginallySharper, clearlySharper, higherResolution].sorted(by: PhotoScanner.isBetter).map(\.id)
                == ["focused", "large", "small"])

        var darkMetrics = favourite.metrics
        darkMetrics.sharpness = 700
        darkMetrics.highTone = 32
        darkMetrics.brightness = 0.05
        let darkFavourite = AnalyzedPhoto(id: "dark", location: .library("dark"), name: "dark", date: nil,
                                          pixelWidth: 100, pixelHeight: 100, bytes: nil, isFavorite: true,
                                          metrics: darkMetrics, issue: nil)
        let group = SimilarGroup(id: favourite.id, photos: [sharp, darkFavourite, favourite].sorted(by: PhotoScanner.isBetter))
        #expect(group.photos.first?.id == favourite.id)
        #expect(group.suggestedExtras.map(\.id) == [sharp.id])
        #expect(PhotoScanResult(similar: [group]).reviewCount == 1)

        var result = PhotoScanResult(similar: [SimilarGroup(id: "g", photos: [sharp, blurry])], issues: [.blurry: [photo("other", issue: .blurry, sharpness: 1)]])
        #expect(result.reviewCount == 2)
        result.remove(["blurry", "other"])
        #expect(result.similar.isEmpty, "a group of one isn't a group")
        #expect(result.photos(with: .blurry).isEmpty)
    }

    @Test func onlyCameraPhotosInFoldersAreChecked() throws {
        let fixture = try Fixture()
        try writePhoto(fixture.url("Pictures/trip.jpg"), width: 800, height: 600)
        try writePhoto(fixture.url("Desktop/screenshot.png"), width: 800, height: 600, camera: false, type: .png)
        try writePhoto(fixture.url("Downloads/icon.jpg"), width: 300, height: 300)
        try writePhoto(fixture.url("Documents/app/node_modules/sample.jpg"), width: 800, height: 600)

        let candidates = PhotoScanner.fileCandidatesAndUnreadable(in: PhotoScanner.photoFolders(home: fixture.home)).candidates

        #expect(candidates.map(\.name) == ["trip.jpg"])
        #expect(candidates.first?.date == ISO8601DateFormatter().date(from: "2026-07-14T13:02:05Z").map { date in
            // EXIF dates have no time zone and are read as local time.
            date.addingTimeInterval(-TimeInterval(TimeZone.current.secondsFromGMT(for: date)))
        })
    }

    @Test func captureTimeRespectsTheRecordedTimeZone() {
        let exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: "2026:07:14 18:32:05",
                                     kCGImagePropertyExifOffsetTimeOriginal: "+05:30"]
        #expect(PhotoScanner.captureDate([kCGImagePropertyExifDictionary: exif])
                == ISO8601DateFormatter().date(from: "2026-07-14T13:02:05Z"))
    }

    @Test func folderScanGroupsRetakesAndFlagsBlur() async throws {
        let fixture = try Fixture()
        try writePhoto(fixture.url("Pictures/a.jpg"), width: 800, height: 600, date: "2026:07:14 13:02:05")
        try writePhoto(fixture.url("Pictures/b.jpg"), width: 800, height: 600, date: "2026:07:14 13:02:40", brightnessOffset: 6)
        try writePhoto(fixture.url("Pictures/fog.jpg"), width: 800, height: 600, date: "2026:07:14 18:00:00", soft: true)

        try writePhoto(fixture.url("Pictures/import1.jpg"), width: 800, height: 600, date: nil)
        try writePhoto(fixture.url("Pictures/import2.jpg"), width: 800, height: 600, date: nil)

        let result = await PhotoScanner.scan(folders: PhotoScanner.photoFolders(home: fixture.home), includeLibrary: false) { _, _ in }

        #expect(result.analyzedCount == 5)
        #expect(result.similar.count == 1)
        #expect(Set(result.similar.first?.photos.map(\.name) ?? []) == ["a.jpg", "b.jpg"])
        #expect(result.photos(with: .blurry).map(\.name) == ["fog.jpg"])
    }

    // MARK: Helpers

    /// Writes an image with a sharp pattern (or a gently varying one), with camera EXIF unless told not to.
    private func writePhoto(_ url: URL, width: Int, height: Int, date: String? = "2026:07:14 13:02:05",
                            camera: Bool = true, soft: Bool = false, brightnessOffset: Int = 0, type: UTType = .jpeg) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let value: UInt8 = soft ? UInt8(55 + x * 145 / width) : (((x / 10) + (y / 10)) % 2 == 0 ? 25 : 230)
                let offset = (y * width + x) * 4
                let green = soft ? Int(value) : x * 255 / width
                pixels[offset] = UInt8(clamping: Int(value) + brightnessOffset)
                pixels[offset + 1] = UInt8(clamping: green + brightnessOffset)
                pixels[offset + 2] = pixels[offset]
                pixels[offset + 3] = 255
            }
        }
        let image = try #require(pixels.withUnsafeMutableBytes { buffer -> CGImage? in
            CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        })
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [:]
        if camera {
            properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFMake: "Apple", kCGImagePropertyTIFFModel: "iPhone"]
            if let date { properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: date] }
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
    }
}
