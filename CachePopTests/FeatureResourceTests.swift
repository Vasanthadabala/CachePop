import CryptoKit
import Foundation
import Testing
@testable import CachePop

/// Large Files, Photos and Disk Usage: what stays in memory, and what work a redraw repeats.
@Suite("Feature resources: large files, photos and disk usage")
struct FeatureResourceTests {

    // MARK: Hashing

    @Test func aWholeFileHashesTheSameReadInOneBuffer() throws {
        let fixture = try Fixture()
        // Two full chunks and part of a third.
        let size = LargeFilesScanner.hashChunkSize * 2 + 1_234
        let file = try fixture.file("Downloads/big.bin", bytes: size)
        let expected = SHA256.hash(data: Data(repeating: 0xAB, count: size)).map { String(format: "%02x", $0) }.joined()
        #expect(LargeFilesScanner.fullHash(file) == expected)
        #expect(LargeFilesScanner.fullHash(fixture.url("Downloads/missing.bin")) == nil)
    }

    // MARK: Photo grouping

    @Test func loneShotsWithoutAProblemAreReleasedAsTheWindowMovesOn() {
        var builder = PhotoGroupBuilder<Int>()
        // An hour apart: each shot leaves the window as the next arrives.
        for index in 0..<1_000 {
            builder.append(shot(index, date: Date(timeIntervalSince1970: Double(index) * 3_600), issue: nil),
                           feature: index) { _, _ in 1 }
        }
        #expect(builder.retainedPhotoCount <= 1)
        // Undated shots are never grouped, so one without a problem isn't kept either.
        builder.append(shot(1_000, date: nil, issue: nil), feature: nil) { _, _ in 1 }
        builder.append(shot(1_001, date: nil, issue: .dark), feature: nil) { _, _ in 1 }
        #expect(builder.retainedPhotoCount <= 2)
        let result = builder.finish()
        #expect(result.analyzedCount == 1_002)
        #expect(result.similar.isEmpty)
        #expect(result.photos(with: .dark).map(\.id) == ["1001"])
    }

    @Test func releasingLoneShotsLeavesTheResultsAsTheyWere() {
        let dates: [Date?] = (0..<240).map { index in
            index.isMultiple(of: 17) ? nil : Date(timeIntervalSince1970: Double(max(index - 100, 0) * 30))
        }
        let features: [Int?] = dates.indices.map { $0.isMultiple(of: 13) ? nil : $0 }
        let issues: [PhotoIssue?] = dates.indices.map { $0.isMultiple(of: 3) ? .blurry : nil }
        let comparableDates = dates.indices.map { features[$0] == nil ? nil : dates[$0] }
        func distance(_ first: Int, _ second: Int) -> Float? { first % 11 == second % 11 ? 0.1 : 1 }
        let expected = PhotoGroupingReference.similarGroups(dates: comparableDates, distance: distance)
        let grouped = Set(expected.joined())

        var builder = PhotoGroupBuilder<Int>()
        for index in dates.indices.sorted(by: { (dates[$0] ?? .distantPast) < (dates[$1] ?? .distantPast) }) {
            builder.append(shot(index, date: dates[index], issue: issues[index]), feature: features[index], distance: distance)
        }
        let result = builder.finish()

        #expect(Set(result.similar.map { Set($0.photos.map(\.id)) }) == Set(expected.map { Set($0.map(String.init)) }))
        let lonely = dates.indices.filter { issues[$0] != nil && !grouped.contains($0) }.map(String.init)
        #expect(Set(result.photos(with: .blurry).map(\.id)) == Set(lonely))
    }

    // MARK: Paths in lists

    @MainActor
    @Test func pathsUnderHomeAreShortenedHoweverTheyAreWritten() throws {
        let fixture = try Fixture()
        let movies = try fixture.dir("Movies")
        #expect(abbreviate(fixture.home.path, home: fixture.home) == "~")
        #expect(abbreviate(movies.path, home: fixture.home) == "~/Movies")
        // The canonical form (`/private/var` for `/var`) still matches.
        let resolved = try #require(PathSafety.canonicalPath(movies))
        #expect(abbreviate(resolved, home: fixture.home) == "~/Movies")
        // A folder whose name only starts like home's isn't inside it.
        let neighbour = fixture.home.path + "-other/file"
        #expect(abbreviate(neighbour, home: fixture.home) == neighbour)
        #expect(abbreviate("/Applications/Safari.app", home: fixture.home) == "/Applications/Safari.app")
    }

    // MARK: Disk Usage

    @MainActor
    @Test func listingsOfFoldersLeftBehindStayWithinABudget() async throws {
        let home = URL(fileURLWithPath: "/fixture")
        let measurer = TenEntries()
        let model = DiskUsageViewModel(home: home, applications: home.appendingPathComponent("Applications"),
                                       measurer: measurer)
        model.keptRowBudget = 25
        model.start()
        try await eventually { model.phase == .ready }

        for name in ["A", "B", "C"] {
            model.open(UsageEntry(url: home.appendingPathComponent(name), isDirectory: true))
            try await eventually { !model.isMeasuringCurrent }
            model.goBack(to: nil)
        }
        // Ten rows each: the two most recent fit, the oldest doesn't.
        #expect(Set(model.listings.keys) == [DiskUsageViewModel.overviewKey, home.appendingPathComponent("B").path,
                                             home.appendingPathComponent("C").path])

        // The one let go is measured again when opened.
        model.open(UsageEntry(url: home.appendingPathComponent("A"), isDirectory: true))
        #expect(model.isMeasuringCurrent)
        try await eventually { !model.isMeasuringCurrent }
        #expect(model.currentEntries.count == 10)
        #expect(measurer.listings(of: home.appendingPathComponent("A")) == 2)
        // Folders in the path are kept whatever their size.
        model.open(UsageEntry(url: home.appendingPathComponent("A/0"), isDirectory: true))
        try await eventually { !model.isMeasuringCurrent }
        #expect(model.listings[home.appendingPathComponent("A").path] != nil)
    }

    // MARK: Helpers

    private func shot(_ index: Int, date: Date?, issue: PhotoIssue?) -> AnalyzedPhoto {
        AnalyzedPhoto(id: String(index), location: .library(String(index)), name: String(index), date: date,
                      pixelWidth: 1_000, pixelHeight: 1_000, bytes: nil, isFavorite: false,
                      metrics: PhotoMetrics(sharpness: 1, brightness: 0.5, shadows: 0, highlights: 0, lowTone: 40, highTone: 210),
                      issue: issue)
    }

    @MainActor
    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<1_000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }
}

/// Ten folders in every folder, each measured at once.
private final class TenEntries: DiskUsageMeasuring, @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    func listings(of folder: URL) -> Int { lock.withLock { counts[folder.path] ?? 0 } }

    nonisolated func entries(in folder: URL, adding extra: [UsageEntry]) async -> [UsageEntry] {
        lock.withLock { counts[folder.path, default: 0] += 1 }
        return extra + (0..<10).map { UsageEntry(url: folder.appendingPathComponent(String($0)), isDirectory: true) }
    }

    nonisolated func measure(_ entries: [UsageEntry], onMeasured: @escaping @Sendable (UsageEntry) async -> Void) async {
        for var entry in entries {
            entry.bytes = 4_096
            await onMeasured(entry)
        }
    }
}
