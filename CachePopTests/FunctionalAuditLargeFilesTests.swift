import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Testing
@testable import CachePop

/// Large Files, duplicates and Photos: what may be grouped, what is kept, and what is never moved.
/// Fixture files hold one repeated byte, so two files are duplicates exactly when their sizes match.
@Suite("Functional audit: large files, duplicates and photos")
struct FunctionalAuditLargeFilesTests {

    // MARK: Which files are duplicates

    @Test func filesTheHashDoesNotCoverAreNeverDuplicates() throws {
        let fixture = try Fixture()
        // Classic Mac files keep everything in the resource fork: the data fork is empty.
        for (name, byte) in [("Garamond", UInt8(0x11)), ("Helvetica", UInt8(0x22))] {
            let font = try fixture.file("Documents/Fonts/" + name, bytes: 0)
            try writeResourceFork(Data(repeating: byte, count: 1_500_000), of: font)
        }
        // The same data fork, with resource forks that differ.
        for (name, byte) in [("first.clip", UInt8(0x33)), ("second.clip", UInt8(0x44))] {
            let clip = try fixture.file("Documents/Clips/" + name, bytes: 1_200_000)
            try writeResourceFork(Data(repeating: byte, count: 8_192), of: clip)
        }
        // Nothing in either file.
        try fixture.file("Documents/empty one", bytes: 0)
        try fixture.file("Documents/empty two", bytes: 0)
        // Ordinary copies are still found.
        let report = try fixture.file("Documents/report.pdf", bytes: 1_500_000)
        try FileManager.default.copyItem(at: report, to: fixture.url("Documents/report copy.pdf"))

        let result = LargeFilesScanner.scan(roots: [fixture.url("Documents")])

        #expect(result.duplicates.count == 1)
        #expect(Set(result.duplicates.first?.files.map(\.name) ?? []) == ["report.pdf", "report copy.pdf"])
    }

    @Test func folderNamesLikeBuildOutputOnlyCountInsideAProject() throws {
        let fixture = try Fixture()
        try fixture.file("Documents/Vendor/big.zip", bytes: 3_000_000)
        try fixture.file("Documents/App/package.json", bytes: 10)
        try fixture.file("Documents/App/build/output.bin", bytes: 3_100_000)
        try fixture.file("Documents/App/assets/video.mov", bytes: 3_200_000)
        try writePhoto(fixture.url("Pictures/Build/shot.jpg"))

        // The project is skipped as a whole; the folder that is only named like build output is not.
        let documents = LargeFilesScanner.scan(roots: [fixture.url("Documents")], largeThreshold: 2_000_000)
        #expect(documents.largeFiles.map(\.name) == ["big.zip"])
        // Looking in the project itself still leaves its build folder out.
        let project = LargeFilesScanner.scan(roots: [fixture.url("Documents/App")], largeThreshold: 2_000_000)
        #expect(project.largeFiles.map(\.name) == ["video.mov"])
        #expect(PhotoScanner.fileCandidatesAndUnreadable(in: [fixture.url("Pictures")]).candidates.map(\.name) == ["shot.jpg"])
    }

    @MainActor
    @Test func sizesUseDecimalMegabytes() throws {
        #expect(LargeFilesScanner.largeFileThreshold == 100_000_000)
        #expect(LargeFilePolicy.defaultThreshold == 100_000_000)

        let suite = "CachePop.audit.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let defaults = try #require(UserDefaults(suiteName: suite))
        let settings = AppSettings(defaults: defaults, canChangeLoginItem: false)
        settings.largeFileMinimumMB = 100
        #expect(settings.largeFileThreshold == 100_000_000)
        settings.largeFileMinimumMB = 50
        #expect(settings.largeFileThreshold == 50_000_000)

        let fixture = try Fixture()
        let model = LargeFilesViewModel(home: fixture.home, settings: settings)
        #expect(model.thresholdDescription == "50 MB")
        // The "1 GB" choice is saved as 1024.
        settings.largeFileMinimumMB = 1024
        #expect(settings.largeFileThreshold == 1_000_000_000)
        #expect(model.thresholdDescription == "1 GB")

        // Shown as "100 KB" (100,000 bytes): at the floor for duplicates.
        let small = try fixture.file("Downloads/a.pdf", bytes: 100_000)
        try FileManager.default.copyItem(at: small, to: fixture.url("Downloads/b.pdf"))
        #expect(LargeFilesScanner.scan(roots: [fixture.url("Downloads")]).duplicates.count == 1)
    }

    // MARK: Which copy is kept

    @Test func aFinderCopyIsNotKeptInPlaceOfTheOriginal() throws {
        let fixture = try Fixture()
        // Finder keeps the modification date when it copies a file.
        let date = daysAgo(10)
        try fixture.file("Documents/Finance/Wedding.mov", bytes: 1_500_000, modified: date)
        try fixture.file("Desktop/Wedding copy.mov", bytes: 1_500_000, modified: date)

        let result = LargeFilesScanner.scan(roots: LargeFilesScanner.homeFolders(home: fixture.home))
        let set = try #require(result.duplicates.first)

        #expect(set.files.map(\.name) == ["Wedding.mov", "Wedding copy.mov"])
        #expect(!set.firstIsNewest, "equal dates: the first is kept, not newest")

        for name in ["Report copy.pdf", "Report copy 2.pdf", "Report (1).pdf", "Report 2.pdf"] {
            #expect(LargeFilesScanner.hasCopySuffix(URL(fileURLWithPath: "/a/" + name)), "\(name)")
        }
        for name in ["Report.pdf", "Recopy.pdf", "Report2.pdf", "2.pdf"] {
            #expect(!LargeFilesScanner.hasCopySuffix(URL(fileURLWithPath: "/a/" + name)), "\(name)")
        }

        // The same name: the shorter path, then path order.
        let near = FoundFile(url: URL(fileURLWithPath: "/a/x.bin"), size: 1, modified: date)
        let deep = FoundFile(url: URL(fileURLWithPath: "/a/deeper/x.bin"), size: 1, modified: date)
        let other = FoundFile(url: URL(fileURLWithPath: "/b/x.bin"), size: 1, modified: date)
        #expect([deep, other, near].sorted(by: LargeFilesScanner.isKeptBefore).map(\.url.path)
                == ["/a/x.bin", "/b/x.bin", "/a/deeper/x.bin"])

        // A newer date still decides before the name does.
        let newerCopy = FoundFile(url: URL(fileURLWithPath: "/a/x copy.bin"), size: 1, modified: date.addingTimeInterval(60))
        #expect(LargeFilesScanner.isKeptBefore(newerCopy, near))
        #expect(DuplicateSet(id: "set", files: [newerCopy, near]).firstIsNewest)
    }

    // MARK: Space claimed

    @Test func aFileWithTwoNamesIsOneLargeFile() throws {
        let fixture = try Fixture()
        let original = try fixture.file("Downloads/movie.mov", bytes: 3_000_000)
        try FileManager.default.linkItem(at: original, to: fixture.url("Downloads/movie link.mov"))

        let result = LargeFilesScanner.scan(roots: [fixture.url("Downloads")], largeThreshold: 2_000_000)

        #expect(result.largeFiles.count == 1)
        #expect(result.duplicates.isEmpty)
    }

    @Test func copiesThatMayShareStorageAreMarked() throws {
        let fixture = try Fixture()
        let original = try fixture.file("Downloads/clip.mov", bytes: 1_500_000)
        let copy = fixture.url("Downloads/clip copy.mov")
        try FileManager.default.copyItem(at: original, to: copy)
        // On APFS the copy shares the original's storage. Other disks make a full copy.
        let shares = try copy.resourceValues(forKeys: [.mayShareFileContentKey]).mayShareFileContent == true

        let set = try #require(LargeFilesScanner.scan(roots: [fixture.url("Downloads")]).duplicates.first)
        #expect(set.mayShareStorage == shares)

        let alone = FoundFile(url: URL(fileURLWithPath: "/a"), size: 10, modified: nil)
        let shared = FoundFile(url: URL(fileURLWithPath: "/b"), size: 10, modified: nil, sharesStorage: true)
        #expect(DuplicateSet(id: "shared", files: [alone, shared]).mayShareStorage)
        #expect(!DuplicateSet(id: "alone", files: [alone, alone]).mayShareStorage)
    }

    // MARK: A copy must survive

    @MainActor
    @Test func tickedCopiesStayWhenTheCopyToKeepChanged() async throws {
        let fixture = try Fixture()
        // Three sets. In each the Documents copy is newer, so it is the one kept.
        for (name, bytes) in [("Thesis.mov", 1_500_000), ("Plan.docx", 1_600_000), ("Notes.pdf", 1_700_000)] {
            try fixture.file("Documents/" + name, bytes: bytes, modified: daysAgo(1))
            try fixture.file("Downloads/old " + name, bytes: bytes, modified: daysAgo(30))
        }
        let trash = ReviewedTrash(folder: fixture.userTrash)
        let model = largeFilesModel(fixture, trash: trash, kind: .duplicates)
        try await scan(model)
        try #require(model.result.duplicates.count == 3)

        // After the scan one copy to keep is edited, and another is deleted.
        try Data(repeating: 0x01, count: 900_000).write(to: fixture.url("Documents/Thesis.mov"))
        try FileManager.default.removeItem(at: fixture.url("Documents/Plan.docx"))

        model.selectExtraCopies()
        model.moveSelectedToTrash()
        try await finishMoving(model)

        #expect(trash.moved == ["old Notes.pdf"])
        #expect(fixture.exists("Downloads/old Thesis.mov"))
        #expect(fixture.exists("Downloads/old Plan.docx"))
        #expect(model.result.duplicates.count == 2, "the sets that were held back stay listed")
        #expect(model.message?.contains("the copy to keep changed since the scan") == true)
    }

    @MainActor
    @Test func theSizeIsAnUpperLimitOnlyWhileATickedFileMayShareStorage() async throws {
        let alone = FoundFile(url: URL(fileURLWithPath: "/a"), size: 10, modified: nil)
        let shared = FoundFile(url: URL(fileURLWithPath: "/b"), size: 20, modified: nil, sharesStorage: true)
        let fixture = try Fixture()
        let model = largeFilesModel(fixture, trash: ReviewedTrash(folder: fixture.userTrash),
                                    scanner: CannedFileScanner(files: [alone, shared]))
        try await scan(model)

        model.toggle(alone)
        #expect(!model.selectedBytesIsUpperBound)
        model.toggle(shared)
        #expect(model.selectedBytesIsUpperBound && model.selectedBytes == 30)
        model.toggle(shared)
        #expect(!model.selectedBytesIsUpperBound)
    }

    @MainActor
    @Test func filesThatCouldNotBeMovedStayListedWithTheReason() async throws {
        let fixture = try Fixture()
        let changed = try fixture.file("Movies/Changed.mov")
        let same = try fixture.file("Movies/Same.mov")
        let files = [changed, same].map {
            FoundFile(url: $0, size: 10_000, modified: nil, identity: FileReviewIdentity.read($0))
        }

        // One was edited after the scan: it's kept, and the other still moves.
        let trash = ReviewedTrash(folder: fixture.userTrash)
        let model = largeFilesModel(fixture, trash: trash, scanner: CannedFileScanner(files: files))
        try await scan(model)
        try Data(repeating: 0x01, count: 20_000).write(to: changed)
        files.forEach { model.toggle($0) }
        model.moveSelectedToTrash()
        try await finishMoving(model)
        #expect(trash.moved == ["Same.mov"])
        #expect(model.result.largeFiles.map(\.name) == ["Changed.mov"])
        #expect(model.message?.contains("Moved 1 of 2 files. Files changed since the scan were kept.") == true)

        // The move itself fails: the file stays listed, and the message doesn't say it changed.
        let current = FoundFile(url: changed, size: 20_000, modified: nil, identity: FileReviewIdentity.read(changed))
        let failing = largeFilesModel(fixture, trash: ReviewedTrash(folder: fixture.url("No such folder")),
                                      scanner: CannedFileScanner(files: [current]))
        try await scan(failing)
        failing.toggle(current)
        failing.moveSelectedToTrash()
        try await finishMoving(failing)
        #expect(fixture.exists("Movies/Changed.mov"))
        #expect(failing.result.largeFiles.map(\.name) == ["Changed.mov"])
        #expect(failing.message?.contains("Moved 0 of 1 files to the Trash. Some couldn't be moved") == true)
    }

    @MainActor
    @Test func setsWithEveryCopyTickedAreCounted() async throws {
        let fixture = try Fixture()
        try fixture.file("Documents/Movie.mov", bytes: 1_500_000, modified: daysAgo(1))
        try fixture.file("Downloads/Movie old.mov", bytes: 1_500_000, modified: daysAgo(30))
        let model = largeFilesModel(fixture, trash: ReviewedTrash(folder: fixture.userTrash), kind: .duplicates)
        try await scan(model)
        let set = try #require(model.result.duplicates.first)

        model.selectExtraCopies()
        #expect(model.setsWithEveryCopyTicked == 0)
        // The kept copy, ticked as it would be in the list of large files.
        model.toggle(set.files[0])
        #expect(model.setsWithEveryCopyTicked == 1)
    }

    // MARK: Folders left alone

    @Test func neverCleanFoldersAreNotLookedIn() throws {
        let fixture = try Fixture()
        let archive = fixture.url("Documents/Archive")
        let archived = try fixture.file("Documents/Archive/2019.mov", bytes: 1_500_000)
        try FileManager.default.copyItem(at: archived, to: fixture.url("Documents/2019 copy.mov"))
        try fixture.file("Documents/Archive/big.bin", bytes: 3_000_000)
        try fixture.file("Documents/other.bin", bytes: 3_100_000)
        try writePhoto(fixture.url("Pictures/trip.jpg"))
        try writePhoto(fixture.url("Pictures/Private/secret.jpg"))

        let result = LargeFilesScanner.scan(roots: [fixture.url("Documents")], largeThreshold: 2_000_000, skipping: [archive])
        #expect(result.largeFiles.map(\.name) == ["other.bin"])
        #expect(result.duplicates.isEmpty)
        // Nor when the scan is pointed at the folder, or inside it.
        let inside = LargeFilesScanner.scan(roots: [archive], largeThreshold: 2_000_000, skipping: [fixture.url("Documents")])
        #expect(inside.scannedFileCount == 0)

        let photos = PhotoScanner.fileCandidatesAndUnreadable(in: [fixture.url("Pictures")], skipping: [fixture.url("Pictures/Private")]).candidates
        #expect(photos.map(\.name) == ["trip.jpg"])
    }

    @MainActor
    @Test func filesInANeverCleanFolderAreNotMoved() async throws {
        let fixture = try Fixture()
        try fixture.file("Documents/Archive/2019.mov", bytes: 1_500_000, modified: daysAgo(30))
        try fixture.file("Downloads/2019.mov", bytes: 1_500_000, modified: daysAgo(1))
        let suite = "CachePop.audit.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let defaults = try #require(UserDefaults(suiteName: suite))
        let settings = AppSettings(defaults: defaults, canChangeLoginItem: false)
        let trash = ReviewedTrash(folder: fixture.userTrash)
        let model = largeFilesModel(fixture, trash: trash, settings: settings, kind: .duplicates)
        try await scan(model)
        try #require(model.result.duplicates.count == 1)

        // Added to the list with the results still open.
        settings.neverClean(folder: fixture.url("Documents/Archive"))
        model.selectExtraCopies()
        model.moveSelectedToTrash()
        try await finishMoving(model)

        #expect(trash.moved.isEmpty)
        #expect(fixture.exists("Documents/Archive/2019.mov"))
        #expect(model.message?.contains("Never Clean") == true)

        // The next scan leaves the folder out.
        try await scan(model)
        #expect(model.result.duplicates.isEmpty)
    }

    @MainActor
    @Test func photosInANeverCleanFolderAreNotMoved() async throws {
        let fixture = try Fixture()
        let keep = try fixture.file("Pictures/Private/a.jpg", bytes: 4_096)
        let extra = try fixture.file("Pictures/Private/b.jpg", bytes: 4_096)
        let scanner = CannedPhotoScanner(result: PhotoScanResult(similar: [
            SimilarGroup(id: "group", photos: [photo(keep, sharpness: 900), photo(extra, sharpness: 400)])
        ]))
        let trash = ReviewedTrash(folder: fixture.userTrash)
        let model = photosModel(fixture, scanner: scanner, trash: trash)
        let folder = fixture.url("Pictures/Private")
        model.neverCleanFolders = { [folder] }
        try await scan(model)
        #expect(await scanner.skipped == [folder])

        model.selectAllButBest()
        model.removeSelected()
        try await finishRemoving(model)

        #expect(trash.moved.isEmpty)
        #expect(fixture.exists("Pictures/Private/b.jpg"))
        #expect(model.result.similar.count == 1)
        #expect(model.message?.contains("Never Clean") == true)
    }

    @MainActor
    @Test func musicAndTVMediaFoldersAreLeftAlone() async throws {
        let fixture = try Fixture()
        // The same music video or film added to the app twice.
        try fixture.file("Music/Music/Media.localized/Music/Artist/Album/01 Video.m4v", bytes: 1_500_000)
        try fixture.file("Music/Music/Media.localized/Music/Artist/Album/01 Video 1.m4v", bytes: 1_500_000)
        try fixture.file("Music/iTunes/iTunes Media/Music/Old.m4v", bytes: 1_600_000)
        try fixture.file("Music/iTunes/iTunes Media/Music/Old 1.m4v", bytes: 1_600_000)
        try fixture.file("Movies/TV/Media.localized/Movies/Film.m4v", bytes: 1_700_000)
        try fixture.file("Movies/TV/Media.localized/Movies/Film 1.m4v", bytes: 1_700_000)
        // The user's own files beside them.
        try fixture.file("Music/Recordings/take.mov", bytes: 1_800_000)
        try fixture.file("Movies/take copy.mov", bytes: 1_800_000)
        let desktop = FixtureDesktop()
        let model = largeFilesModel(fixture, trash: ReviewedTrash(folder: fixture.userTrash), desktop: desktop, kind: .duplicates)

        try await scan(model)
        #expect(copyNames(model) == [["take.mov", "take copy.mov"]])

        // Chosen on purpose, a media folder is still looked in.
        desktop.folder = fixture.url("Music/Music")
        model.chooseFolder()
        try await scan(model)
        #expect(copyNames(model) == [["01 Video.m4v", "01 Video 1.m4v"]])
    }

    // MARK: Put Back

    @MainActor
    @Test func putBackListsTheDuplicateSetAgain() async throws {
        let fixture = try Fixture()
        try fixture.file("Documents/Report.pdf", bytes: 1_500_000, modified: daysAgo(1))
        try fixture.file("Downloads/Report old.pdf", bytes: 1_500_000, modified: daysAgo(30))
        let model = largeFilesModel(fixture, trash: ReviewedTrash(folder: fixture.userTrash), kind: .duplicates)
        try await scan(model)

        model.selectExtraCopies()
        model.moveSelectedToTrash()
        try await finishMoving(model)
        #expect(!fixture.exists("Downloads/Report old.pdf"))
        #expect(model.result.duplicates.isEmpty)

        model.putBack()
        try await finishMoving(model)
        #expect(fixture.exists("Downloads/Report old.pdf"))
        let listed: [[String]] = model.result.duplicates.map { set in set.files.map { $0.name } }
        #expect(listed == [["Report.pdf", "Report old.pdf"]])
    }

    @MainActor
    @Test func putBackListsTheSimilarGroupAgain() async throws {
        let fixture = try Fixture()
        let keep = try fixture.file("Pictures/a.jpg", bytes: 4_096)
        let extra = try fixture.file("Pictures/b.jpg", bytes: 4_096)
        let scanner = CannedPhotoScanner(result: PhotoScanResult(similar: [
            SimilarGroup(id: "group", photos: [photo(keep, sharpness: 900), photo(extra, sharpness: 400)])
        ]))
        let model = photosModel(fixture, scanner: scanner, trash: ReviewedTrash(folder: fixture.userTrash))
        try await scan(model)

        model.selectAllButBest()
        model.removeSelected()
        try await finishRemoving(model)
        #expect(!fixture.exists("Pictures/b.jpg"))
        #expect(model.result.similar.isEmpty)

        model.putBack()
        try await finishRemoving(model)
        #expect(fixture.exists("Pictures/b.jpg"))
        let listed: [[String]] = model.result.similar.map { group in group.photos.map { $0.name } }
        #expect(listed == [["a.jpg", "b.jpg"]])
    }

    // MARK: Photos in folders

    @Test func aRawFileAndItsJPEGAreOneShot() async throws {
        let fixture = try Fixture()
        // ImageIO reads by content, so a JPEG named .dng stands in for a RAW file.
        try writePhoto(fixture.url("Pictures/IMG_1.dng"))
        try writePhoto(fixture.url("Pictures/IMG_1.JPG"))
        // A real retake of the same moment, half a minute later.
        try writePhoto(fixture.url("Pictures/IMG_2.jpg"), date: "2026:07:14 13:02:40", brightnessOffset: 6)

        let candidates = PhotoScanner.fileCandidatesAndUnreadable(in: [fixture.url("Pictures")]).candidates
        #expect(Dictionary(uniqueKeysWithValues: candidates.map { ($0.name, $0.hasRawSibling) })
                == ["IMG_1.dng": false, "IMG_1.JPG": true, "IMG_2.jpg": false])

        let result = await PhotoScanner.scan(folders: [fixture.url("Pictures")], includeLibrary: false) { _, _ in }
        #expect(result.analyzedCount == 3)
        let grouped: [Set<String>] = result.similar.map { group in Set(group.photos.map { $0.name }) }
        #expect(grouped == [["IMG_1.dng", "IMG_2.jpg"]])
    }

    @Test func photosKeptOnlineAreNotOpened() throws {
        let fixture = try Fixture()
        let local = try fixture.file("Pictures/local.jpg", bytes: 4_096)
        #expect(PhotoScanner.isDownloaded(local, allocatedSize: 4_096))
        // iCloud leaves the name and the size, with nothing stored on this Mac.
        #expect(!PhotoScanner.isDownloaded(local, allocatedSize: 0))
        #expect(!PhotoScanner.isDownloaded(fixture.url("Pictures/missing.jpg"), allocatedSize: nil))
    }

    // MARK: Helpers

    @MainActor
    private func largeFilesModel(_ fixture: Fixture, trash: ReviewedTrash, settings: AppSettings? = nil,
                                 desktop: FixtureDesktop? = nil,
                                 scanner: any LargeFilesScanning = LiveLargeFilesScanner(),
                                 kind: FileSearch = .largeFiles) -> LargeFilesViewModel {
        LargeFilesViewModel(home: fixture.home, settings: settings, scanner: scanner,
                            classifier: SystemFileClassifier(), fileActions: trash,
                            restorer: LiveTrashRestorer(), desktop: desktop ?? FixtureDesktop(), kind: kind)
    }

    @MainActor
    private func photosModel(_ fixture: Fixture, scanner: CannedPhotoScanner, trash: ReviewedTrash) -> PhotosViewModel {
        PhotosViewModel(home: fixture.home, allowsLibrary: false, scanner: scanner, library: NoPhotoLibrary(),
                        fileActions: trash, restorer: LiveTrashRestorer(), desktop: FixtureDesktop(),
                        clearThumbnails: {})
    }

    @MainActor
    private func scan(_ model: LargeFilesViewModel) async throws {
        model.scan()
        for _ in 0..<1_000 where model.phase != .results { try await Task.sleep(for: .milliseconds(10)) }
        try #require(model.phase == .results)
    }

    @MainActor
    private func finishMoving(_ model: LargeFilesViewModel) async throws {
        for _ in 0..<1_000 where model.isMoving { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!model.isMoving)
    }

    @MainActor
    private func scan(_ model: PhotosViewModel) async throws {
        model.scan()
        for _ in 0..<1_000 where model.phase != .results { try await Task.sleep(for: .milliseconds(10)) }
        try #require(model.phase == .results)
    }

    @MainActor
    private func finishRemoving(_ model: PhotosViewModel) async throws {
        for _ in 0..<1_000 where model.isRemoving { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!model.isRemoving)
    }

    /// The names in each duplicate set.
    @MainActor
    private func copyNames(_ model: LargeFilesViewModel) -> [Set<String>] {
        model.result.duplicates.map { set in Set(set.files.map { $0.name }) }
    }

    private func photo(_ url: URL, sharpness: Double) -> AnalyzedPhoto {
        AnalyzedPhoto(id: "file:" + url.path, location: .file(url), name: url.lastPathComponent, date: nil,
                      pixelWidth: 1_000, pixelHeight: 1_000, bytes: 4_096, isFavorite: false,
                      metrics: PhotoMetrics(sharpness: sharpness, brightness: 0.5, shadows: 0, highlights: 0,
                                            lowTone: 40, highTone: 210),
                      issue: nil, identity: FileReviewIdentity.read(url))
    }

    /// Writes `data` as the resource fork of `file`, through the fork's own path.
    private func writeResourceFork(_ data: Data, of file: URL) throws {
        let descriptor = open(file.path + "/..namedfork/rsrc", O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        let written = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        try #require(written == data.count)
    }

    /// Writes a sharp checked JPEG with a camera's EXIF data, whatever the extension of `url`.
    private func writePhoto(_ url: URL, date: String = "2026:07:14 13:02:05", brightnessOffset: Int = 0) throws {
        let width = 800, height = 600
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let value = ((x / 10) + (y / 10)) % 2 == 0 ? 25 : 230
                let offset = (y * width + x) * 4
                pixels[offset] = UInt8(clamping: value + brightnessOffset)
                pixels[offset + 1] = UInt8(clamping: x * 255 / width + brightnessOffset)
                pixels[offset + 2] = pixels[offset]
                pixels[offset + 3] = 255
            }
        }
        let image = try #require(pixels.withUnsafeMutableBytes { buffer -> CGImage? in
            CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        })
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Apple", kCGImagePropertyTIFFModel: "iPhone"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: date]
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
    }
}

// MARK: - Stand-ins

/// Moves files into the fixture's own trash folder, never the real Trash, and checks each one
/// against what was reviewed the way the real service does.
@MainActor
private final class ReviewedTrash: FileActionPerforming {
    let folder: URL
    /// Names of the files moved, in order.
    private(set) var moved: [String] = []

    init(folder: URL) { self.folder = folder }

    func moveToTrash(paths: [String], reviewed: [String: FileReviewIdentity]) async -> FileActionResult {
        var trashed: [TrashedItem] = []
        var errors: [FileActionError] = []
        for path in paths {
            let url = URL(fileURLWithPath: path)
            if let expected = reviewed[path], !expected.matches(url) {
                errors.append(FileActionService.reviewError(for: path))
                continue
            }
            let destination = folder.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            do {
                try FileManager.default.moveItem(at: url, to: destination)
                trashed.append(TrashedItem(original: url, trashed: destination))
                moved.append(url.lastPathComponent)
            } catch {
                errors.append(.failed(path: path, message: error.localizedDescription))
            }
        }
        return FileActionResult(bytesFreed: 0, itemsRemoved: trashed.count, errors: errors, trashed: trashed)
    }
}

@MainActor
private final class FixtureDesktop: DesktopInteracting {
    var folder: URL?
    func chooseFolder(startingAt url: URL, message: String) -> URL? { folder }
    func open(_ url: URL) {}
}

/// Answers every scan with the same large files.
private nonisolated struct CannedFileScanner: LargeFilesScanning {
    let files: [FoundFile]

    func defaultRoots(home: URL) -> [URL] { [home] }
    func scan(roots: [URL], threshold: Int64, progress: @escaping @Sendable (String) -> Void) async -> LargeFilesResult {
        LargeFilesResult(largeFiles: files, scannedFileCount: files.count)
    }
}

/// Answers every scan with one result, and remembers the folders it was told to leave out.
private actor CannedPhotoScanner: PhotoScanning {
    let result: PhotoScanResult
    private(set) var skipped: [URL] = []

    init(result: PhotoScanResult) { self.result = result }

    nonisolated func folders(home: URL) -> [URL] { [home] }
    func scan(folders: [URL], includeLibrary: Bool, progress: @escaping @Sendable (Int, Int) -> Void) async -> PhotoScanResult {
        result
    }
    func scan(folders: [URL], includeLibrary: Bool, skipping: [URL],
              progress: @escaping @Sendable (Int, Int) -> Void) async -> PhotoScanResult {
        skipped = skipping
        return result
    }
}

private nonisolated struct NoPhotoLibrary: PhotoLibraryManaging {
    func requestAccess() async -> Bool { false }
    func delete(_ identifiers: [String]) async throws {}
}
