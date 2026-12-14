import Foundation
import SwiftUI
import Testing
@testable import CachePop

/// Duplicates is its own section under Large Files: each scans only for its own kind.
@Suite("Duplicates section", .serialized)
@MainActor
struct DuplicatesSectionTests {
    @Test func eachScanFindsOnlyItsOwnKind() throws {
        let fixture = try Fixture()
        try fixture.file("Files/copy-one.bin", bytes: 1_200_000)
        try fixture.file("Files/copy-two.bin", bytes: 1_200_000)
        try fixture.file("Files/big.bin", bytes: 3_000_000)
        let root = [fixture.url("Files")]

        let large = LargeFilesScanner.scan(roots: root, largeThreshold: 2_000_000, finding: [.largeFiles])
        #expect(large.largeFiles.map(\.name) == ["big.bin"])
        #expect(large.duplicates.isEmpty, "Large Files doesn't compare files")

        let copies = LargeFilesScanner.scan(roots: root, largeThreshold: 2_000_000, finding: [.duplicates])
        #expect(copies.largeFiles.isEmpty, "Duplicates doesn't list large files")
        #expect(copies.duplicates.count == 1 && copies.duplicates.first?.files.count == 2)

        let both = LargeFilesScanner.scan(roots: root, largeThreshold: 2_000_000)
        #expect(both.largeFiles.count == 1 && both.duplicates.count == 1, "Without a choice it still finds both")
    }

    @Test func theDuplicatesPageFindsCopiesAndTheLargeFilesPageDoesnt() async throws {
        let fixture = try Fixture()
        try fixture.file("Documents/report.pdf", bytes: 1_200_000)
        try fixture.file("Downloads/report.pdf", bytes: 1_200_000)
        let duplicates = LargeFilesViewModel(home: fixture.home, kind: .duplicates)
        let largeFiles = LargeFilesViewModel(home: fixture.home)

        duplicates.scan()
        largeFiles.scan()
        try await waitUntil { duplicates.phase == .results && largeFiles.phase == .results }

        #expect(duplicates.result.duplicates.count == 1)
        #expect(duplicates.reviewBytes >= 1_200_000, "One extra copy to review")
        #expect(largeFiles.result.duplicates.isEmpty && largeFiles.reviewBytes == 0)
        #expect(duplicates.section == .duplicates && largeFiles.section == .largeFiles)
    }

    @Test func duplicatesSitsUnderLargeFilesWithItsOwnShortcut() {
        #expect(AppSection.duplicates.shortcut == "9")
        #expect(AppSection.cleanUp.shortcut == "1" && AppSection.largeFiles.shortcut == "2" && AppSection.maintenance.shortcut == "8",
                "Existing shortcuts keep their numbers")
        let order = AppSection.navigation
        let large = order.firstIndex(of: .largeFiles)
        #expect(large.map { order[$0 + 1] } == .duplicates)
        #expect(AppSection.duplicates.title == "Duplicates")
    }

    @Test func theAppHasBothSectionsAndTheSidebarTellsThemApart() throws {
        let fixture = try Fixture()
        let suite = "CachePop.duplicates.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = AppModel(environment: fixture.environment(),
                             settings: AppSettings(defaults: defaults, canChangeLoginItem: false),
                             history: CleanHistory(inMemory: true), notifications: SilentNotifications(),
                             fanController: InertFanController(), startupControl: DemoStartupControl(),
                             maintenanceRunner: InertMaintenanceRunner(delay: .zero))

        #expect(model.largeFiles.kind == .largeFiles && model.duplicates.kind == .duplicates)
        #expect(model.sidebarStatus(for: .duplicates).subtitle == "Identical copies")
        #expect(model.sidebarStatus(for: .largeFiles).subtitle.hasPrefix("Files over"))
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<800 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(predicate(), "It didn't finish.")
    }
}
