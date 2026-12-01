import Foundation
import Testing
@testable import CachePop

@Suite("Clean Up: one row per category, and its dialog")
@MainActor
struct CleanUpDialogTests {
    private func entry(_ title: String, detail: String? = nil) -> CleanupEntry {
        CleanupEntry(id: title, title: title, detail: detail, sizeBytes: 10, operations: ["delete": .delete([])])
    }

    private func item(_ id: String, _ title: String, group: CleanupGroupKind = .general,
                      entries: [CleanupEntry] = [], blocked: Bool = false) -> CleanupItem {
        CleanupItem(id: id, group: group, title: title, explanation: "", sizeBytes: 10,
                    actions: [CleanupAction(id: "delete", title: "Delete", operation: .delete([]), regeneration: .automatic, explanation: "")],
                    isRecommended: false, blockedReason: blocked ? "In use" : nil, entries: entries)
    }

    private func ids(_ group: CleanupGroup, expanded: Set<String> = [], search: String = "") -> [String] {
        CleanupGroupLine.lines(for: group, expanded: expanded, search: search).map(\.id)
    }

    private func model(_ groups: [CleanupGroup]) throws -> CleanUpViewModel {
        let model = CleanUpViewModel(engine: CleanupEngine(env: try Fixture().environment()))
        model.apply(CleanupScanResult(groups: groups))
        return model
    }

    // MARK: Rows

    @Test func onlyCategoriesWithItemsGetARowAndTheOthersKeepTheirNotes() throws {
        let model = try model([
            CleanupGroup(kind: .xcode, items: [item("xcode.a", "A", group: .xcode)], notes: ["Shown in its dialog"]),
            CleanupGroup(kind: .simulators, items: [], notes: ["Xcode isn't installed"]),
            CleanupGroup(kind: .downloads, items: [])
        ])
        #expect(model.listedGroups.map(\.kind) == [.xcode])
        #expect(model.unlistedNotes == ["Xcode isn't installed"])
    }

    @Test func aRowsCheckboxTicksEverythingThatIsNotLocked() throws {
        let group = CleanupGroup(kind: .general, items: [item("a", "A"), item("b", "B"), item("c", "C", blocked: true)])
        let model = try model([group])
        #expect(model.selectionState(in: group) == .off)
        model.setSelected(group.items[0], true)
        #expect(model.selectionState(in: group) == .mixed)
        model.toggleAll(in: group)
        #expect(model.selectionState(in: group) == .on)
        #expect(model.selectedIDs == ["a", "b"])
        model.toggleAll(in: group)
        #expect(model.selectedIDs.isEmpty)
    }

    // MARK: Opening and closing

    @Test func aDialogGivesWayToTheConfirmationAndClosesWithItsResults() throws {
        let group = CleanupGroup(kind: .general, items: [item("a", "A")])
        let model = try model([group])

        // Nothing ticked: there's nothing to confirm, so the dialog stays.
        model.openedGroup = .general
        model.requestClean()
        #expect(model.openedGroup == .general && !model.isConfirming)

        model.setSelected(group.items[0], true)
        model.requestClean()
        #expect(model.openedGroup == nil && model.isConfirming)

        model.isConfirming = false
        model.openedGroup = .general
        model.scan()
        #expect(model.openedGroup == nil)
        model.cancelScan()

        model.apply(CleanupScanResult(groups: [group]))
        model.openedGroup = .general
        model.startOver()
        #expect(model.openedGroup == nil)
    }

    @Test func skippingTheLastItemClosesItsDialog() throws {
        let group = CleanupGroup(kind: .general, items: [item("a", "A"), item("b", "B")], notes: ["A note"])
        let model = try model([group, CleanupGroup(kind: .xcode, items: [item("x", "X", group: .xcode)])])
        model.openedGroup = .general
        model.alwaysSkip(group.items[0])
        #expect(model.openedGroup == .general)
        model.alwaysSkip(group.items[1])
        #expect(model.openedGroup == nil)
        #expect(model.listedGroups.map(\.kind) == [.xcode])
    }

    // MARK: Lines

    @Test func entriesAreListedUnderTheirItemOnlyWhenItIsOpen() {
        let group = CleanupGroup(kind: .general, items: [
            item("caches", "App caches", entries: [entry("Figma"), entry("Slack")]), item("trash", "Trash", entries: [entry("old.zip")])
        ])
        #expect(ids(group) == ["caches", "trash"])
        #expect(ids(group, expanded: ["caches"]) == ["caches", "caches/Figma", "caches/Slack", "trash"])
    }

    @Test func wholeItemsAndSingleDownloadsDoNotListEntries() async throws {
        for kind in [CleanupGroupKind.xcode, .simulators, .developerCaches] {
            let whole = item("whole", "Whole", group: kind, entries: [entry("part")])
            #expect(!whole.listsEntries, "\(kind)")
            #expect(ids(CleanupGroup(kind: kind, items: [whole]), expanded: ["whole"]) == ["whole"])
        }
        #expect(!item("none", "No entries").listsEntries)

        // A download's only entry is the download itself: listing both would show it twice.
        let fixture = try Fixture()
        for name in ["A.dmg", "B.pkg"] { try fixture.file("Downloads/\(name)") }
        let downloads = try #require(await CleanupEngine(env: fixture.environment()).scan().groups.first { $0.kind == .downloads })
        let single = try #require(downloads.item("downloads.file.A.dmg"))
        try #require(single.entries.count == 1)
        #expect(!single.listsEntries)
        #expect(ids(downloads, expanded: [single.id]).count == 2)
        #expect(ids(downloads, expanded: [single.id], search: "a.dmg") == [single.id])
        #expect(fixture.downloadsItem(["A.dmg", "B.pkg"]).listsEntries)
    }

    @Test func searchFindsItemsAndTheEntriesOfClosedOnes() {
        let group = CleanupGroup(kind: .general, items: [
            item("caches", "App caches", entries: [entry("Figma", detail: "/Users/me/Library/Caches/com.figma"), entry("Slack")]),
            item("trash", "Trash", entries: [entry("old.zip")])
        ])
        #expect(ids(group, search: "FIGMA") == ["caches", "caches/Figma"])
        #expect(ids(group, search: "com.figma") == ["caches", "caches/Figma"], "Places are searched too")
        #expect(ids(group, search: " trash ") == ["trash"])
        // Opening an item while searching shows everything in it.
        #expect(ids(group, expanded: ["caches"], search: "figma") == ["caches", "caches/Figma", "caches/Slack"])
        #expect(ids(group, search: "nothing like this").isEmpty)
    }

    @Test func longDialogsGetASearchField() {
        func xcode(_ count: Int) -> CleanupGroup {
            CleanupGroup(kind: .xcode, items: (0..<count).map { item("\($0)", "\($0)", group: .xcode, entries: [entry("part")]) })
        }
        #expect(!CleanupGroupLine.isLong(xcode(8)), "Entries that aren't listed don't count")
        #expect(CleanupGroupLine.isLong(xcode(9)))
        let caches = item("caches", "App caches", entries: (0..<8).map { entry("\($0)") })
        #expect(CleanupGroupLine.isLong(CleanupGroup(kind: .general, items: [caches])))
    }
}
