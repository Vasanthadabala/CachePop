import Foundation
import Testing
@testable import CachePop

/// Large Files, Photos and Disk Usage: which copy is kept, what a removal reports, what Put Back
/// can still undo, and measuring a folder again.
@Suite("Feature review: large files, photos and disk usage")
struct FeatureReviewFixesTests {

    // MARK: Which shot is kept

    @Test func aLibraryShotIsKeptOverTheSameShotInAFolder() {
        // AirDropped to Downloads and in the library too: the folder copy measures a little sharper.
        let copy = shot(.file(URL(fileURLWithPath: "/fixture/Downloads/IMG_1.HEIC")), sharpness: 1_200)
        let original = shot(.library("IMG_1"), sharpness: 900)
        let kept = [copy, original].sorted(by: PhotoScanner.isBetter)
        #expect(kept.map(\.id) == [original.id, copy.id])
        #expect(SimilarGroup(id: original.id, photos: kept).suggestedExtras.map(\.id) == [copy.id])

        // A clean copy still comes before a library shot with a problem.
        let blurryOriginal = shot(.library("IMG_2"), sharpness: 20, issue: .blurry)
        #expect([blurryOriginal, copy].sorted(by: PhotoScanner.isBetter).first?.id == copy.id)
    }

    // MARK: Library photos

    @Test func aPhotoMadeAFavouriteSinceTheScanIsNotDeleted() {
        let removal = LibraryRemoval.planned(
            for: ["plain", "newFavourite", "oldFavourite", "deleted"],
            favouritesNow: ["plain": false, "newFavourite": true, "oldFavourite": true],
            scanFavourites: ["oldFavourite"]
        )
        #expect(removal.deleted == ["plain", "oldFavourite"])
        #expect(removal.kept == ["newFavourite"])
        #expect(removal.missing == ["deleted"])
    }

    @MainActor
    @Test func libraryPhotosKeptByPhotosStayListed() async throws {
        let fixture = try Fixture()
        let plain = shot(.library("plain"), sharpness: 20, issue: .blurry)
        let madeFavourite = shot(.library("madeFavourite"), sharpness: 20, issue: .blurry)
        let favourite = shot(.library("favourite"), sharpness: 20, issue: .blurry, favourite: true)
        let gone = shot(.library("gone"), sharpness: 20, issue: .blurry)
        let library = ScriptedLibrary(LibraryRemoval(deleted: ["plain", "favourite"], missing: ["gone"],
                                                     kept: ["madeFavourite"]))
        let model = photosModel(fixture, result: PhotoScanResult(issues: [.blurry: [plain, madeFavourite, favourite, gone]]),
                                library: library)
        try await scan(model)

        model.selectAll(.blurry)
        model.removeSelected()
        try await finishRemoving(model)

        #expect(library.scanFavourites == ["favourite"], "a favourite at the scan was ticked on purpose")
        #expect(model.result.photos(with: .blurry).map(\.id) == [madeFavourite.id])
        #expect(model.selectedIDs == [madeFavourite.id])
        #expect(model.message?.contains("Moved 2 photos to Recently Deleted") == true)
        #expect(model.message?.contains("1 photo became a favourite since the scan and was kept.") == true)
        #expect(model.message?.contains("1 photo was already gone.") == true)
        #expect(model.messageIsWarning)
        #expect(!model.canPutBack)
    }

    // MARK: Files gone since the scan

    @MainActor
    @Test func aReviewedFileRemovedSinceTheScanIsReportedAsGone() async throws {
        let fixture = try Fixture()
        let file = try fixture.file("reviewed.bin", bytes: 64)
        let identity = try #require(FileReviewIdentity.read(file))
        try FileManager.default.removeItem(at: file)

        let outcome = await FileActionService.shared.moveToTrash(paths: [file.path], reviewed: [file.path: identity])
        #expect(outcome.itemsRemoved == 0)
        #expect(outcome.errors.count == 1 && outcome.errors.first?.isNotFound == true)
        #expect(outcome.errors.first?.changedSinceScan == false)
    }

    @MainActor
    @Test func filesGoneSinceTheScanLeaveTheListAndFailuresAreWarnings() async throws {
        let fixture = try Fixture()
        let files = try ["Gone.mov", "Edited.mov", "Stays.mov"].map { try listed(fixture.file("Movies/" + $0)) }
        let trash = FixtureReviewedTrash(folder: fixture.userTrash)
        let model = largeFilesModel(fixture, files: files, trash: trash)
        try await scan(model)

        try FileManager.default.removeItem(at: files[0].url)
        try Data(repeating: 0x01, count: 20_000).write(to: files[1].url)
        files.forEach { model.toggle($0) }
        model.moveSelectedToTrash()
        try await finishMoving(model)

        #expect(trash.moved == ["Stays.mov"])
        #expect(model.result.largeFiles.map(\.name) == ["Edited.mov"])
        #expect(model.selectedIDs == [files[1].id])
        #expect(model.message?.contains("Moved 1 of 2 files. Files changed since the scan were kept.") == true)
        #expect(model.message?.contains("1 file was already gone.") == true)
        #expect(model.messageIsWarning)
    }

    @MainActor
    @Test func photosGoneSinceTheScanLeaveTheList() async throws {
        let fixture = try Fixture()
        let gone = try fixture.file("Pictures/gone.jpg", bytes: 4_096)
        let stays = try fixture.file("Pictures/stays.jpg", bytes: 4_096)
        let photos = [shot(.file(gone), sharpness: 20, issue: .blurry), shot(.file(stays), sharpness: 20, issue: .blurry)]
        let trash = FixtureReviewedTrash(folder: fixture.userTrash)
        let model = photosModel(fixture, result: PhotoScanResult(issues: [.blurry: photos]), trash: trash)
        try await scan(model)

        try FileManager.default.removeItem(at: gone)
        model.selectAll(.blurry)
        model.removeSelected()
        try await finishRemoving(model)

        #expect(trash.moved == ["stays.jpg"])
        #expect(model.result.photos(with: .blurry).isEmpty)
        #expect(model.message?.contains("1 photo was already gone.") == true)
        #expect(!model.messageIsWarning)
    }

    // MARK: Put Back

    @MainActor
    @Test func aMoveThatTrashesNothingKeepsTheLastPutBack() async throws {
        let fixture = try Fixture()
        let files = try ["A.mov", "B.mov", "C.mov"].map { try listed(fixture.file("Movies/" + $0)) }
        let trash = FixtureReviewedTrash(folder: fixture.userTrash)
        let model = largeFilesModel(fixture, files: files, trash: trash)
        try await scan(model)

        model.toggle(files[0])
        model.moveSelectedToTrash()
        try await finishMoving(model)
        #expect(model.canPutBack && !model.messageIsWarning)

        // B changes and C is removed elsewhere: nothing goes to the Trash this time.
        try Data(repeating: 0x01, count: 20_000).write(to: files[1].url)
        try FileManager.default.removeItem(at: files[2].url)
        model.toggle(files[1])
        model.toggle(files[2])
        model.moveSelectedToTrash()
        try await finishMoving(model)
        #expect(trash.moved == ["A.mov"])
        #expect(model.result.largeFiles.map(\.name) == ["B.mov"])
        #expect(model.canPutBack, "the first move can still be put back")
        #expect(model.messageIsWarning)

        model.putBack()
        try await finishMoving(model)
        #expect(fixture.exists("Movies/A.mov"))
        #expect(model.result.largeFiles.map(\.name) == ["A.mov", "B.mov"], "C is gone and isn't listed again")
    }

    @MainActor
    @Test func aLibraryOnlyRemovalKeepsThePutBackOfFolderPhotos() async throws {
        let fixture = try Fixture()
        let file = try fixture.file("Pictures/a.jpg", bytes: 4_096)
        let inFolder = shot(.file(file), sharpness: 20, issue: .blurry)
        let inLibrary = shot(.library("x"), sharpness: 20, issue: .blurry)
        let model = photosModel(fixture, result: PhotoScanResult(issues: [.blurry: [inFolder, inLibrary]]),
                                library: ScriptedLibrary(LibraryRemoval(deleted: ["x"])))
        try await scan(model)

        model.toggle(inFolder)
        model.removeSelected()
        try await finishRemoving(model)
        #expect(model.canPutBack)

        model.toggle(inLibrary)
        model.removeSelected()
        try await finishRemoving(model)
        #expect(model.canPutBack, "the folder photo can still be put back")

        model.putBack()
        try await finishRemoving(model)
        #expect(fixture.exists("Pictures/a.jpg"))
        #expect(model.result.photos(with: .blurry).map(\.id) == [inFolder.id], "the deleted library photo isn't listed again")
    }

    // MARK: Never Clean

    @Test func aFolderLeftOutForNeverCleanIsReported() throws {
        let fixture = try Fixture()
        let archive = try fixture.dir("Documents/Archive")
        try fixture.file("Downloads/big.bin", bytes: 3_000_000)

        let result = LargeFilesScanner.scan(roots: [archive, fixture.url("Downloads")], largeThreshold: 2_000_000,
                                            skipping: [fixture.url("Documents")])
        #expect(result.skippedRoots.map(\.path) == [archive.path])
        #expect(result.largeFiles.map(\.name) == ["big.bin"])
    }

    @MainActor
    @Test func aChosenFolderOnTheNeverCleanListIsExplained() async throws {
        let fixture = try Fixture()
        try fixture.file("Documents/Work/big.bin", bytes: 3_000_000)
        try fixture.file("Downloads/other.bin", bytes: 10)
        let suite = "CachePop.review.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: try #require(UserDefaults(suiteName: suite)), canChangeLoginItem: false)
        settings.neverClean(folder: fixture.url("Documents"))
        let desktop = ChosenFolder()
        desktop.folder = fixture.url("Documents/Work")
        let model = LargeFilesViewModel(home: fixture.home, settings: settings, scanner: LiveLargeFilesScanner(),
                                        classifier: SystemFileClassifier(),
                                        fileActions: FixtureReviewedTrash(folder: fixture.userTrash),
                                        restorer: LiveTrashRestorer(), desktop: desktop)

        model.chooseFolder()
        try await scan(model)
        #expect(model.result.largeFiles.isEmpty)
        #expect(model.skippedFoldersNotice == "Never Clean covers “Work”, so it wasn't checked.")

        // The standard home folders leave a listed folder out without a word.
        model.useHomeFolders()
        try await scan(model)
        #expect(model.result.skippedRoots.isEmpty && model.skippedFoldersNotice == nil)
    }

    // MARK: Photo folders that can't be read

    @Test func photoFoldersThatCannotBeReadAreReported() async throws {
        let fixture = try Fixture()
        try fixture.file("Pictures/Locked/inside.jpg", bytes: 10)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fixture.url("Pictures/Locked").path)

        let found = PhotoScanner.fileCandidatesAndUnreadable(in: [fixture.url("Pictures")])
        #expect(found.candidates.isEmpty)
        #expect(found.unreadable > 0)
        let result = await PhotoScanner.scan(folders: [fixture.url("Pictures")], includeLibrary: false) { _, _ in }
        #expect(result.unreadableCount > 0)
        // A standard folder that doesn't exist has nothing to check.
        #expect(PhotoScanner.fileCandidatesAndUnreadable(in: [fixture.url("Missing")]).unreadable == 0)
    }

    // MARK: Disk Usage

    @MainActor
    @Test func aFolderIsMeasuredAgainWithoutLeavingIt() async throws {
        let home = URL(fileURLWithPath: "/fixture")
        let measurer = CountingMeasurer()
        let model = DiskUsageViewModel(home: home, applications: home.appendingPathComponent("Applications"),
                                       measurer: measurer)
        model.start()
        try await eventually { model.phase == .ready }

        let first = try #require(model.currentEntries.first { $0.name == "sub" })
        model.open(first)
        try await eventually { !model.isMeasuringCurrent && model.currentEntries.first?.bytes != nil }
        let second = try #require(model.currentEntries.first)
        model.open(second)
        try await eventually { !model.isMeasuringCurrent && model.currentEntries.first?.bytes != nil }
        #expect(model.currentEntries.first?.bytes == 4_096)

        model.remeasureCurrent()
        #expect(model.path == [first.url, second.url], "it stays in the folder")
        try await eventually { !model.isMeasuringCurrent && model.currentEntries.first?.bytes != nil }
        #expect(model.currentEntries.first?.bytes == 8_192)
        #expect(measurer.listings(of: second.url) == 2)

        // The folder above includes it, so it's measured again when shown.
        #expect(model.listings[first.url.path] == nil)
        model.goBack(to: 0)
        try await eventually { !model.isMeasuringCurrent && model.currentEntries.first?.bytes != nil }
        #expect(measurer.listings(of: first.url) == 2)

        // On the overview it measures everything again.
        model.goBack(to: nil)
        model.remeasureCurrent()
        try await eventually { model.phase == .ready && !model.isMeasuringCurrent }
        #expect(measurer.listings(of: home) == 2)
    }

    // MARK: Helpers

    private func shot(_ location: PhotoLocation, sharpness: Double, issue: PhotoIssue? = nil,
                      favourite: Bool = false) -> AnalyzedPhoto {
        AnalyzedPhoto(id: location.photoID, location: location, name: location.photoID, date: nil,
                      pixelWidth: 4_032, pixelHeight: 3_024, bytes: nil, isFavorite: favourite,
                      metrics: PhotoMetrics(sharpness: sharpness, brightness: 0.5, shadows: 0, highlights: 0,
                                            lowTone: 40, highTone: 210),
                      issue: issue, identity: location.fileURL.flatMap(FileReviewIdentity.read))
    }

    private func listed(_ url: URL) -> FoundFile {
        FoundFile(url: url, size: 10_000, modified: nil, identity: FileReviewIdentity.read(url))
    }

    @MainActor
    private func largeFilesModel(_ fixture: Fixture, files: [FoundFile], trash: FixtureReviewedTrash) -> LargeFilesViewModel {
        LargeFilesViewModel(home: fixture.home, settings: nil, scanner: ListedFiles(files: files),
                            classifier: SystemFileClassifier(), fileActions: trash,
                            restorer: LiveTrashRestorer(), desktop: ChosenFolder())
    }

    @MainActor
    private func photosModel(_ fixture: Fixture, result: PhotoScanResult,
                             library: any PhotoLibraryManaging = ScriptedLibrary(LibraryRemoval()),
                             trash: FixtureReviewedTrash? = nil) -> PhotosViewModel {
        PhotosViewModel(home: fixture.home, allowsLibrary: false, scanner: ListedPhotos(result: result), library: library,
                        fileActions: trash ?? FixtureReviewedTrash(folder: fixture.userTrash),
                        restorer: LiveTrashRestorer(), desktop: ChosenFolder(), clearThumbnails: {})
    }

    @MainActor
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<1_000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }

    @MainActor
    private func scan(_ model: LargeFilesViewModel) async throws {
        model.scan()
        try await eventually { model.phase == .results }
    }

    @MainActor
    private func finishMoving(_ model: LargeFilesViewModel) async throws {
        try await eventually { !model.isMoving }
    }

    @MainActor
    private func scan(_ model: PhotosViewModel) async throws {
        model.scan()
        try await eventually { model.phase == .results }
    }

    @MainActor
    private func finishRemoving(_ model: PhotosViewModel) async throws {
        try await eventually { !model.isRemoving }
    }
}

// MARK: - Stand-ins

private extension PhotoLocation {
    var fileURL: URL? {
        if case .file(let url) = self { return url }
        return nil
    }
}

/// Moves files into the fixture's own trash folder, checking each against its review the way the
/// real service does.
@MainActor
private final class FixtureReviewedTrash: FileActionPerforming {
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
private final class ChosenFolder: DesktopInteracting {
    var folder: URL?
    func chooseFolder(startingAt url: URL, message: String) -> URL? { folder }
    func open(_ url: URL) {}
}

/// Answers every scan with the same large files.
private nonisolated struct ListedFiles: LargeFilesScanning {
    let files: [FoundFile]

    func defaultRoots(home: URL) -> [URL] { [home] }
    func scan(roots: [URL], threshold: Int64, progress: @escaping @Sendable (String) -> Void) async -> LargeFilesResult {
        LargeFilesResult(largeFiles: files, scannedFileCount: files.count)
    }
}

/// Answers every scan with the same photos.
private nonisolated struct ListedPhotos: PhotoScanning {
    let result: PhotoScanResult

    func folders(home: URL) -> [URL] { [home] }
    func scan(folders: [URL], includeLibrary: Bool, progress: @escaping @Sendable (Int, Int) -> Void) async -> PhotoScanResult {
        result
    }
}

/// A library that answers every removal the same way, and remembers the favourites it was told about.
private nonisolated final class ScriptedLibrary: PhotoLibraryManaging, @unchecked Sendable {
    let removal: LibraryRemoval
    private let lock = NSLock()
    private var toldFavourites: Set<String> = []

    var scanFavourites: Set<String> { lock.withLock { toldFavourites } }

    init(_ removal: LibraryRemoval) { self.removal = removal }

    func requestAccess() async -> Bool { true }
    func delete(_ identifiers: [String]) async throws {}
    func delete(_ identifiers: [String], scanFavourites: Set<String>) async throws -> LibraryRemoval {
        lock.withLock { toldFavourites = scanFavourites }
        return removal
    }
}

/// One subfolder in every folder. Each listing of a folder measures its entries larger than the
/// last, so a new measurement shows.
private final class CountingMeasurer: DiskUsageMeasuring, @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    func listings(of folder: URL) -> Int { lock.withLock { counts[folder.path] ?? 0 } }

    nonisolated func entries(in folder: URL, adding extra: [UsageEntry]) async -> [UsageEntry] {
        lock.withLock { counts[folder.path, default: 0] += 1 }
        return extra + [UsageEntry(url: folder.appendingPathComponent("sub"), isDirectory: true)]
    }

    nonisolated func measure(_ entries: [UsageEntry], onMeasured: @escaping @Sendable (UsageEntry) async -> Void) async {
        for var entry in entries {
            entry.bytes = Int64(4_096 * listings(of: entry.url.deletingLastPathComponent()))
            await onMeasured(entry)
        }
    }
}
