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
        try fixture.file("Files/copy-one.pdf", bytes: 1_200_000)
        try fixture.file("Files/copy-two.pdf", bytes: 1_200_000)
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

    @Test func onlyVideosPhotosInstallersPDFsAndWordDocumentsAreCompared() throws {
        let fixture = try Fixture()
        // Each pair has its own size: the fixture fills every file with the same byte.
        let compared = ["clip.mov", "clip.mp4", "IMG_1.heic", "IMG_2.jpg", "Shot.dng", "Setup.dmg", "Tool.pkg",
                        "Xcode.xip", "Linux.iso", "Invoice.pdf", "Letter.doc", "Report.docx"]
        let ignored = ["Backup.zip", "Slides.key", "Song.m4a", "Notes.txt", "Budget.xlsx", "Data.bin", "Report.pages"]
        for (index, name) in (compared + ignored).enumerated() {
            let bytes = 200_000 + index * 8_192
            try fixture.file("Files/" + name, bytes: bytes)
            try fixture.file("Files/Copies/" + name, bytes: bytes)
        }

        let result = LargeFilesScanner.scan(roots: [fixture.url("Files")], finding: [.duplicates])

        #expect(Set(result.duplicates.compactMap { $0.files.first?.name }) == Set(compared))
        #expect(result.duplicates.allSatisfy { $0.files.count == 2 })
    }

    @Test func wordDocumentsUnder1MBAreFoundButTinyFilesAreNot() throws {
        let fixture = try Fixture()
        try fixture.file("Documents/Letter.docx", bytes: 15_000)
        try fixture.file("Downloads/Letter.docx", bytes: 15_000)
        try fixture.file("Documents/Note.pdf", bytes: 5_000)
        try fixture.file("Downloads/Note.pdf", bytes: 5_000)

        let result = LargeFilesScanner.scan(roots: [fixture.url("Documents"), fixture.url("Downloads")], finding: [.duplicates])

        #expect(result.duplicates.map { $0.files.map(\.name) } == [["Letter.docx", "Letter.docx"]])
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
        #expect(model.sidebarStatus(for: .duplicates).subtitle == "Identical and likely copies")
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
