import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Observation
import Testing
import UniformTypeIdentifiers
@testable import CachePop

/// Large Files, Photos and Disk Usage, second pass: memory a scan held, threads a walk or decode
/// held, and work the main actor did for every row.
@Suite("Feature resources, second pass: large files, photos and disk usage")
struct FeatureResourceFollowUpTests {

    // MARK: Large Files

    @Test func theQuickHashReadsBothEndsOfAFileAndAWholeSmallOne() throws {
        let fixture = try Fixture()
        let chunk = LargeFilesScanner.quickHashChunkSize
        let size = chunk * 3
        let plain = try fixture.file("plain.bin", bytes: size)
        var middle = Data(repeating: 0xAB, count: size)
        middle[chunk + 10] = 0x01
        let changedMiddle = fixture.url("middle.bin")
        try middle.write(to: changedMiddle)
        var end = Data(repeating: 0xAB, count: size)
        end[size - 1] = 0x01
        let changedEnd = fixture.url("end.bin")
        try end.write(to: changedEnd)

        let ends = hex(SHA256.hash(data: Data(repeating: 0xAB, count: chunk * 2)))
        #expect(LargeFilesScanner.quickHash(plain) == ends)
        #expect(LargeFilesScanner.quickHash(changedMiddle) == ends, "only the ends are read")
        #expect(LargeFilesScanner.quickHash(changedEnd) != ends)

        let small = try fixture.file("small.bin", bytes: 1_000)
        #expect(LargeFilesScanner.quickHash(small) == hex(SHA256.hash(data: Data(repeating: 0xAB, count: 1_000))))
        let empty = try fixture.file("empty.bin", bytes: 0)
        #expect(LargeFilesScanner.quickHash(empty) == hex(SHA256.hash(data: Data())))
        #expect(LargeFilesScanner.quickHash(fixture.url("missing.bin")) == nil)
    }

    // MARK: Disk Usage

    @Test func aWalkStopsWhenItsCheckSaysItWasCancelled() throws {
        let fixture = try Fixture()
        for index in 0..<20 { try fixture.file("Tree/\(index)", bytes: 1_000) }
        let tree = fixture.url("Tree")
        let whole = DirectorySizer.size(of: tree)
        #expect(whole.fileCount == 20)
        #expect(DirectorySizer.size(of: tree, isCancelled: { false }) == whole)
        #expect(DirectorySizer.size(of: tree, isCancelled: { true }) == .zero)
        var checks = 0
        let partial = DirectorySizer.size(of: tree, isCancelled: {
            checks += 1
            return checks > 5
        })
        #expect(partial.fileCount < 20)
    }

    @MainActor
    @Test func diskUsageMeasuresOffTheMainThreadWithTheSameSizes() async throws {
        let fixture = try Fixture()
        try fixture.file("Folder/a", bytes: 40_000)
        try fixture.file("Folder/Inner/b", bytes: 40_000)
        try fixture.file("App.app/Contents/binary", bytes: 40_000)
        try fixture.file("loose", bytes: 40_000)
        let entries = DiskUsageScanner.entries(in: fixture.home)
        #expect(Set(entries.map(\.name)) == ["Folder", "App.app", "loose"])

        let reports = Reports()
        await DiskUsageScanner.measure(entries) { entry in
            reports.add(entry, onMain: pthread_main_np() != 0)
        }
        #expect(reports.count == 3)
        #expect(reports.onMain == 0, "the main actor only hears of a batch, not of every row")
        for entry in entries {
            // A folder (and a package) is walked on a dispatch queue; a file where it is.
            let aside = await DiskUsageScanner.measuredAside(entry)
            #expect(aside == DiskUsageScanner.measured(entry))
            #expect(reports.entry(named: entry.name) == aside)
        }
        #expect((reports.entry(named: "Folder")?.bytes ?? 0) >= 80_000)
    }

    @Test func aCancelledFolderWalkStopsAtOnce() async throws {
        let fixture = try Fixture()
        for index in 0..<50 { try fixture.file("Folder/\(index)", bytes: 4_096) }
        let folder = UsageEntry(url: fixture.url("Folder"), isDirectory: true)
        let measured = await Task {
            _ = withUnsafeCurrentTask { $0?.cancel() }
            return await DiskUsageScanner.measuredAside(folder)
        }.value
        #expect(measured.bytes == 0)
        #expect((await DiskUsageScanner.measuredAside(folder).bytes ?? 0) > 0)
    }

    @Test func measuredSizesAskForOneUpdateAtATime() async throws {
        let entries = (0..<3).map { UsageEntry(url: URL(fileURLWithPath: "/fixture/\($0)"), isDirectory: true) }
        let pending = PendingSizes(entries)
        func sized(_ index: Int) -> UsageEntry {
            var entry = entries[index]
            entry.bytes = Int64(index + 1)
            return entry
        }
        let first = try #require(pending.add(sized(0)), "the first size asks for an update")
        #expect(first <= PendingSizes.interval)
        #expect(pending.add(sized(1)) == nil, "one is on its way")
        #expect(pending.take().map(\.bytes) == [1, 2])
        #expect(pending.take().isEmpty)

        let next = try #require(pending.add(sized(2)))
        #expect(next <= PendingSizes.interval)
        #expect(pending.take().map(\.bytes) == [3])
        try await Task.sleep(for: PendingSizes.interval * 2)
        #expect(pending.add(sized(0)) == .zero, "after a quiet spell it's shown at once")

        pending.cancel()
        #expect(pending.add(sized(1)) == nil)
        #expect(pending.take().isEmpty, "a cancelled pass writes nothing")
    }

    @MainActor
    @Test func aFolderMeasuringOutOfSightDoesNotRedrawTheOneShown() async throws {
        let home = URL(fileURLWithPath: "/fixture")
        let measurer = GatedOverview(home: home)
        let model = DiskUsageViewModel(home: home, applications: home.appendingPathComponent("Applications"),
                                       measurer: measurer)
        model.start()
        try await eventually { model.overviewEntries.count == 4 }
        model.open(UsageEntry(url: home.appendingPathComponent("x"), isDirectory: true))
        try await eventually { !model.isMeasuringCurrent }
        #expect(model.currentEntries.map(\.name) == ["y", "z", "x"], "largest first")

        let shown = Changes()
        withObservationTracking {
            _ = model.currentEntries
            _ = model.hasUnreadableParts
        } onChange: { shown.add() }
        measurer.release()
        try await eventually { model.phase == .ready }
        #expect(model.overviewEntries.allSatisfy { $0.bytes != nil })
        #expect(shown.count == 0, "the overview finishing left the folder on screen alone")

        // The sidebar reads the overview; measuring a folder again leaves it alone.
        let overview = Changes()
        withObservationTracking { _ = model.overviewEntries } onChange: { overview.add() }
        let current = Changes()
        withObservationTracking { _ = model.currentEntries } onChange: { current.add() }
        model.remeasureCurrent()
        try await eventually { !model.isMeasuringCurrent && model.currentEntries.first?.bytes != nil }
        #expect(current.count == 1)
        #expect(overview.count == 0)
        #expect(model.currentEntries.map(\.name) == ["y", "z", "x"])
    }

    // MARK: Photos

    @MainActor
    @Test func decodesWaitTheirTurnAndACancelledOneLeavesTheQueue() async throws {
        let slots = DecodeSlots(1)
        #expect(await slots.acquire())
        #expect(slots.inUse == 1)
        let second = Task { await slots.acquire() }
        try await eventually { slots.waitingCount == 1 }
        let third = Task { await slots.acquire() }
        try await eventually { slots.waitingCount == 2 }

        third.cancel()
        #expect(await third.value == false)
        #expect(slots.waitingCount == 1)
        slots.release()
        #expect(await second.value == true, "first come, first served")
        #expect(slots.inUse == 1)
        slots.release()
        #expect(slots.inUse == 0)

        let cancelled = Task {
            _ = withUnsafeCurrentTask { $0?.cancel() }
            return await slots.acquire()
        }
        #expect(await cancelled.value == false)
        #expect(slots.inUse == 0 && slots.waitingCount == 0, "a cancelled caller holds no slot")
    }

    @Test func thumbnailsDecodeAFewAtATimeAndNoLargerThanAsked() async throws {
        #expect(PhotoThumbnails.decodes.count == PhotoScanner.width)
        #expect(PhotoThumbnails.decodes.count < ProcessInfo.processInfo.activeProcessorCount
                || ProcessInfo.processInfo.activeProcessorCount <= 2, "shared threads are left for other work")

        let fixture = try Fixture()
        let url = try image(fixture.url("Pictures/wide.png"), width: 900, height: 600)
        let photo = AnalyzedPhoto(id: "file:" + url.path, location: .file(url), name: "wide.png", date: nil,
                                  pixelWidth: 900, pixelHeight: 600, bytes: nil, isFavorite: false,
                                  metrics: PhotoMetrics(sharpness: 100, brightness: 0.5, shadows: 0, highlights: 0,
                                                        lowTone: 40, highTone: 210),
                                  issue: nil)
        let box = try #require(await PhotoThumbnails.load(photo, side: 90))
        #expect(max(box.image.width, box.image.height) <= 90)
    }

    // MARK: Helpers

    private func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private func image(_ url: URL, width: Int, height: Int) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let picture = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, picture, nil)
        try #require(CGImageDestinationFinalize(destination))
        return url
    }

    @MainActor
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<1_000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }
}

/// Counts observation callbacks, which may arrive on any thread.
private final class Changes: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func add() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}

/// Sizes reported by a measurement, and how many were reported on the main thread.
private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [UsageEntry] = []
    private var mainThreadReports = 0

    func add(_ entry: UsageEntry, onMain: Bool) {
        lock.withLock {
            entries.append(entry)
            if onMain { mainThreadReports += 1 }
        }
    }

    var count: Int { lock.withLock { entries.count } }
    var onMain: Int { lock.withLock { mainThreadReports } }
    func entry(named name: String) -> UsageEntry? { lock.withLock { entries.first { $0.name == name } } }
}

/// Three folders in every folder, measured 1,000, 3,000 and 2,000 bytes. The overview's are only
/// measured once released.
private final class GatedOverview: DiskUsageMeasuring, @unchecked Sendable {
    private let home: URL
    private let lock = NSLock()
    private var released = false

    init(home: URL) { self.home = home }

    func release() { lock.withLock { released = true } }

    nonisolated func entries(in folder: URL, adding extra: [UsageEntry]) async -> [UsageEntry] {
        extra + ["x", "y", "z"].map { UsageEntry(url: folder.appendingPathComponent($0), isDirectory: true) }
    }

    nonisolated func measure(_ entries: [UsageEntry], onMeasured: @escaping @Sendable (UsageEntry) async -> Void) async {
        let isOverview = entries.contains { $0.url.deletingLastPathComponent().path == home.path }
        while isOverview, !Task.isCancelled, !lock.withLock({ released }) {
            try? await Task.sleep(for: .milliseconds(5))
        }
        for var entry in entries {
            entry.bytes = ["x": 1_000, "y": 3_000, "z": 2_000][entry.name] ?? 500
            await onMeasured(entry)
        }
    }
}
