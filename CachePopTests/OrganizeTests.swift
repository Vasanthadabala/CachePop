import Foundation
import SwiftUI
import Testing
@testable import CachePop

/// Organize sorts a folder's loose files into Images, Videos, Audio, Documents, Installers and
/// Archives folders inside it, and Undo puts them back.
@Suite("Organize", .serialized)
@MainActor
struct OrganizeTests {
    private static let sorted = ["beach.jpg", "scan.PNG", "clip.mov", "song.mp3", "lease.pdf", "letter.docx",
                                 "budget.xlsx", "notes.txt", "Setup.dmg", "Tool.pkg", "photos.zip"]
    private static let others = ["deploy.sh", "README", "app.ts"]

    /// Loose files of every kind, plus a hidden file, a subfolder and an app, which all stay.
    @discardableResult
    private func messyFolder(_ fixture: Fixture, at relative: String = "Downloads") throws -> URL {
        for (index, name) in (Self.sorted + Self.others).enumerated() {
            try fixture.file("\(relative)/\(name)", bytes: 1_000 + index)
        }
        try fixture.file("\(relative)/.hidden.jpg", bytes: 10)
        try fixture.file("\(relative)/Old/inside.jpg", bytes: 10)
        try fixture.file("\(relative)/Thing.app/Contents/Info.plist", bytes: 10)
        return fixture.url(relative)
    }

    private func exists(_ fixture: Fixture, _ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: fixture.url(relative).path)
    }

    // MARK: What goes where

    @Test func eachLooseFileGoesToItsKindsFolder() throws {
        let fixture = try Fixture()
        let plan = FolderOrganizer.plan(folder: try messyFolder(fixture))
        let placed = Dictionary(grouping: plan.moves, by: \.category).mapValues { Set($0.map(\.name)) }

        #expect(placed[.images] == ["beach.jpg", "scan.PNG"])
        #expect(placed[.videos] == ["clip.mov"])
        #expect(placed[.audio] == ["song.mp3"])
        #expect(placed[.documents] == ["lease.pdf", "letter.docx", "budget.xlsx", "notes.txt"])
        #expect(placed[.installers] == ["Setup.dmg", "Tool.pkg"])
        #expect(placed[.archives] == ["photos.zip"])
        #expect(plan.leftInPlace == 4, "deploy.sh, README, app.ts (TypeScript, not video) and the app")
        #expect(plan.subfolderCount == 1)
        #expect(plan.categories == FileCategory.allCases)
    }

    @Test func filesAlreadyInTheirFolderStay() throws {
        let fixture = try Fixture()
        try fixture.file("Downloads/Images/a.jpg", bytes: 100)
        try fixture.file("Downloads/Images/b.pdf", bytes: 200)

        let plan = FolderOrganizer.plan(folder: fixture.url("Downloads/Images"))

        #expect(plan.moves.map(\.name) == ["b.pdf"])
        #expect(plan.leftInPlace == 1)
    }

    // MARK: Moving and putting back

    @Test func sortingMovesFilesAndUndoPutsThemBack() throws {
        let fixture = try Fixture()
        let folder = try messyFolder(fixture)

        let outcome = FolderOrganizer.apply(FolderOrganizer.plan(folder: folder))

        #expect(outcome.moved.count == Self.sorted.count && outcome.failed.isEmpty)
        #expect(exists(fixture, "Downloads/Images/beach.jpg") && exists(fixture, "Downloads/Documents/budget.xlsx"))
        #expect(exists(fixture, "Downloads/Installers/Tool.pkg") && exists(fixture, "Downloads/Archives/photos.zip"))
        #expect(!exists(fixture, "Downloads/beach.jpg"))
        for name in Self.others + ["Old/inside.jpg", "Thing.app", ".hidden.jpg"] {
            #expect(exists(fixture, "Downloads/" + name), "\(name) stays where it was")
        }
        #expect(Set(outcome.createdFolders.map(\.lastPathComponent)) == Set(FileCategory.allCases.map(\.folderName)))
        #expect(FolderOrganizer.plan(folder: folder).isEmpty, "Sorting again finds nothing to move")

        let undo = FolderOrganizer.undo(outcome)

        #expect(undo.restored == Self.sorted.count && undo.failed.isEmpty)
        for name in Self.sorted { #expect(exists(fixture, "Downloads/" + name)) }
        for category in FileCategory.allCases {
            #expect(!exists(fixture, "Downloads/" + category.folderName), "The \(category.folderName) folder it made is gone")
        }
        #expect(exists(fixture, "Downloads/Old/inside.jpg"))
    }

    @Test func aTakenNameGetsANumberAndNothingIsReplaced() throws {
        let fixture = try Fixture()
        try fixture.file("Downloads/Images/beach.jpg", bytes: 5)
        try fixture.file("Downloads/beach.jpg", bytes: 7)

        let outcome = FolderOrganizer.apply(FolderOrganizer.plan(folder: fixture.url("Downloads")))

        #expect(outcome.moved.map(\.to.lastPathComponent) == ["beach 2.jpg"])
        #expect(outcome.createdFolders.isEmpty, "Its Images folder was already there")
        let kept = try FileManager.default.attributesOfItem(atPath: fixture.url("Downloads/Images/beach.jpg").path)[.size] as? Int
        #expect(kept == 5)

        _ = FolderOrganizer.undo(outcome)
        #expect(exists(fixture, "Downloads/beach.jpg") && exists(fixture, "Downloads/Images/beach.jpg"))
        #expect(!exists(fixture, "Downloads/Images/beach 2.jpg"))
    }

    @Test func undoLeavesAFileWhoseOldPlaceIsTaken() throws {
        let fixture = try Fixture()
        try fixture.file("Downloads/a.pdf", bytes: 100)
        let outcome = FolderOrganizer.apply(FolderOrganizer.plan(folder: fixture.url("Downloads")))
        try fixture.file("Downloads/a.pdf", bytes: 300)

        let undo = FolderOrganizer.undo(outcome)

        #expect(undo.restored == 0 && undo.failed.map(\.lastPathComponent) == ["a.pdf"])
        #expect(exists(fixture, "Downloads/Documents/a.pdf"), "Still in Documents, and that folder stays")
    }

    // MARK: Which folders

    @Test func foldersWhereMovingCouldBreakSomethingAreRefused() throws {
        let fixture = try Fixture()
        let organizer = FolderOrganizer(isOnInternalDrive: { _ in true })
        func refusal(_ relative: String) throws -> OrganizeRefusal? {
            try FileManager.default.createDirectory(at: fixture.url(relative), withIntermediateDirectories: true)
            return organizer.refusal(for: fixture.url(relative), home: fixture.home)
        }

        #expect(try refusal("Downloads") == nil)
        #expect(organizer.refusal(for: fixture.home, home: fixture.home) == .homeFolder)
        #expect(organizer.refusal(for: fixture.root, home: fixture.home) == .outsideHome)
        #expect(organizer.refusal(for: fixture.url("Nowhere"), home: fixture.home) == .unreadable)
        #expect(try refusal("Library/Caches/Tool") == .appData)
        #expect(try refusal(".config/tool") == .appData)
        #expect(try refusal("Applications/Tool.app/Contents/Resources") == .appData)
        #expect(try refusal("Music/Music/Media.localized") == .mediaLibrary)
        try fixture.file("Code/site/package.json", bytes: 10)
        #expect(try refusal("Code/site") == .project)
        #expect(try refusal("Code/site/assets") == .project, "Inside a project too")

        let external = FolderOrganizer(isOnInternalDrive: { _ in false })
        #expect(external.refusal(for: fixture.url("Downloads"), home: fixture.home) == .otherDrive)
    }

    // MARK: The page

    @Test func thePagePreviewsSortsAndUndoes() async throws {
        let fixture = try Fixture()
        try messyFolder(fixture)
        let model = OrganizeViewModel(home: fixture.home, organizer: FolderOrganizer(isOnInternalDrive: { _ in true }),
                                      desktop: PickedFolder())
        #expect(model.folder.lastPathComponent == "Downloads")

        model.lookAtFiles()
        try await waitUntil { model.phase == .preview }
        #expect(model.plan?.moves.count == Self.sorted.count)
        #expect(exists(fixture, "Downloads/beach.jpg"), "Looking moves nothing")

        model.sort()
        try await waitUntil { model.phase == .done }
        #expect(model.lastSort?.moved.count == Self.sorted.count)
        #expect(exists(fixture, "Downloads/Images/beach.jpg"))

        // Leaving the section keeps Undo.
        model.resetForNavigation()
        #expect(model.phase == .start && model.lastSort != nil)

        model.undo()
        try await waitUntil { model.lastSort == nil && !model.isUndoing }
        #expect(model.message == "Put back \(Self.sorted.count) files.")
        #expect(exists(fixture, "Downloads/beach.jpg") && !exists(fixture, "Downloads/Images"))
    }

    @Test func aRefusedFolderIsNotChosen() throws {
        let fixture = try Fixture()
        try FileManager.default.createDirectory(at: fixture.url("Library/Stuff"), withIntermediateDirectories: true)
        let desktop = PickedFolder()
        desktop.folder = fixture.url("Library/Stuff")
        let model = OrganizeViewModel(home: fixture.home, organizer: FolderOrganizer(isOnInternalDrive: { _ in true }),
                                      desktop: desktop)

        model.chooseFolder()

        #expect(model.folder.lastPathComponent == "Downloads")
        #expect(model.message == OrganizeRefusal.appData.message)
    }

    @Test func organizeSitsUnderDuplicatesWithoutAShortcut() {
        let order = AppSection.navigation
        let duplicates = order.firstIndex(of: .duplicates)
        #expect(duplicates.map { order[$0 + 1] } == .organize)
        #expect(AppSection.organize.shortcut == nil && AppSection.organize.title == "Organize")
        #expect(AppSection.smartScan.shortcut == "0" && AppSection.settings.shortcut == "," && AppSection.duplicates.shortcut == "9")
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<800 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(predicate(), "It didn't finish.")
    }
}

@MainActor
private final class PickedFolder: DesktopInteracting {
    var folder: URL?
    func chooseFolder(startingAt url: URL, message: String) -> URL? { folder }
    func open(_ url: URL) {}
}
