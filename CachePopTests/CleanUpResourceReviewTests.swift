import Foundation
import Testing
@testable import CachePop

/// The December 2026 resource review of Clean Up: work done once instead of per file, folder,
/// entry or redraw.
@Suite("Clean Up resource review")
struct CleanUpResourceReviewTests {
    // MARK: Cleaning

    @Test func appCachesAreCheckedAgainstARecentListNotOneReadPerFolder() async throws {
        let fixture = try Fixture()
        for index in 0..<30 {
            try fixture.file("Library/Caches/com.example.app\(index)/data", bytes: 1_000)
        }
        let processes = FakeProcessInspector()
        let engine = CleanupEngine(env: fixture.environment(processes: processes))
        let caches = try #require(await engine.scan().item("general.appCaches"))
        let before = processes.snapshots

        let report = await engine.clean([.init(item: caches, action: caches.defaultAction)])

        guard case .removed = report.entries.first?.outcome else {
            Issue.record("Expected the caches to be cleared, got \(String(describing: report.entries.first?.outcome))")
            return
        }
        // Each read starts `ps` twice. It was read again for every folder.
        #expect(processes.snapshots - before < 5)
    }

    @Test func theFixedFoldersStayFewAndResolveLikeTheSystem() throws {
        let fixture = try Fixture()
        for index in 0..<(PathSafety.FixedFolders.capacity * 2) {
            let folder = try fixture.dir("home-\(index)")
            #expect(PathSafety.fixedFolders.canonicalPath(folder) == PathSafety.canonicalPath(folder))
        }
        #expect(PathSafety.fixedFolders.count <= PathSafety.FixedFolders.capacity)
        #expect(PathSafety.fixedFolders.canonicalPath(fixture.url("missing")) == nil, "Nothing is remembered for a folder that isn't there")
    }

    // MARK: Scanning

    @Test func oldLogsAreStampedFromTheSameReading() throws {
        let fixture = try Fixture()
        try fixture.file("Library/Logs/a.log", bytes: 5_000, modified: daysAgo(30))
        try fixture.file("Library/Logs/Simulator/b.log", bytes: 7_000, modified: daysAgo(40))
        try fixture.file("Library/Logs/new.log", bytes: 1_000, modified: daysAgo(1))

        let found = OldFiles.find(in: fixture.url("Library/Logs"), before: daysAgo(7), stamps: true)

        #expect(found.files.count == 2)
        #expect(found.stamps == FileStamp.read(all: found.files), "The clean compares what it reads then against these")
        #expect(OldFiles.find(in: fixture.url("Library/Logs"), before: daysAgo(7)).stamps.isEmpty)
    }

    @Test func theDevelopersOfInstalledAppsAreWorkedOutOnce() {
        let installed: Set<String> = ["com.google.chrome", "foo", "org.example.tool.helper"]
        let vendors = Set(installed.map(LeftoversScanner.vendor(of:)))
        for (id, owned) in [("com.google.keystone.agent", true), ("foo.bar.app", true), ("org.example.tool", true),
                            ("com.figma.desktop", false), ("org.other.app", false)] {
            #expect(LeftoversScanner.isOwned(id, installed: installed, vendors: vendors) == owned, "\(id)")
            #expect(LeftoversScanner.isOwned(id, installed: installed) == owned, "\(id)")
        }
    }

    // MARK: Ticking

    @MainActor
    @Test func aWholeItemsStateAndSizeMatchItsEntries() throws {
        func entry(_ id: String, _ bytes: Int64, deletable: Bool = true) -> CleanupEntry {
            CleanupEntry(id: id, title: id, sizeBytes: bytes,
                         operations: deletable ? ["delete": .delete([URL(fileURLWithPath: "/tmp/\(id)")])] : [:])
        }
        var item = CleanupItem(id: "general.logs", group: .general, title: "Logs", explanation: "", sizeBytes: 60,
                               actions: [CleanupAction(id: "delete", title: "Delete", operation: .delete([]),
                                                       regeneration: .automatic, explanation: "")],
                               isRecommended: true)
        item.entries = [entry("a", 10), entry("b", 20), entry("c", 30)]
        let model = CleanUpViewModel(engine: CleanupEngine(env: try Fixture().environment()))
        model.apply(CleanupScanResult(groups: [CleanupGroup(kind: .general, items: [item])]))

        #expect(model.selectionState(for: item) == .on)
        #expect(model.selectedBytes(for: item) == 60)
        model.setSelected(item.entries[0], in: item, false)
        #expect(model.selectionState(for: item) == .mixed)
        #expect(model.selectedBytes(for: item) == 50 && model.selectedEntryCount(for: item) == 2)
        model.setSelected(item, true)
        #expect(model.selectionState(for: item) == .on && model.selectedBytes(for: item) == 60)

        // A new result is worked out afresh.
        var partly = item
        partly.entries[2] = entry("c", 30, deletable: false)
        model.apply(CleanupScanResult(groups: [CleanupGroup(kind: .general, items: [partly])]))
        #expect(model.selectionState(for: partly) == .mixed)
        #expect(model.selectedBytes(for: partly) == 30)
    }

    @Test func tickingAnItemWholeSelectsWhatTickingEachEntryDoes() throws {
        let fixture = try Fixture()
        try fixture.file("Downloads/A.zip")
        try fixture.file("Downloads/B.zip")
        let item = fixture.downloadsItem(["A.zip", "B.zip"])

        let whole = item.scopedSelections(actionID: nil)
        let each = item.scopedSelections(entryIDs: Set(item.entries.map(\.id)), actionID: nil)
        #expect(whole == each && whole.count == 1)
    }

    @MainActor
    @Test func aCategorysLinesAreRedrawnOnlyWhenWhatTheyListChanges() throws {
        let model = CleanUpViewModel(engine: CleanupEngine(env: try Fixture().environment()))
        let group = CleanupGroup(kind: .general, items: [])
        func list(expanded: Set<String> = [], search: String = "") -> CleanupGroupList {
            CleanupGroupList(model: model, group: group, expandedIDs: expanded, search: search) { _ in }
        }
        #expect(list() == list(), "A tick or a new height changes none of these")
        #expect(list() != list(search: "log"))
        #expect(list() != list(expanded: ["general.logs"]))
    }
}
