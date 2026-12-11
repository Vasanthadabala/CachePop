import Foundation
import Testing
@testable import CachePop

/// The second resource pass over Clean Up and Smart Scan: what several scanners read is read
/// once, files a scanner has measured aren't measured again, signatures are kept between scans,
/// and ticking part of a large item works out its figures once.
@Suite("Clean Up second resource pass")
struct CleanUpSecondResourcePassTests {
    // MARK: Read once per scan

    /// Counts how often the installed apps are listed.
    private final class CountingCatalog: AppCataloging, @unchecked Sendable {
        private let lock = NSLock()
        private var listed = 0
        var lists: Int { lock.withLock { listed } }

        func installedBundleIDs() -> Set<String> {
            lock.withLock { listed += 1 }
            return ["com.example.installed"]
        }
        func isKnown(bundleID: String) -> Bool { false }
        func applicationURLs(bundleID: String) -> [URL] { [] }
    }

    @Test func aFullScanListsTheInstalledAppsOnce() async throws {
        let fixture = try Fixture()
        try fixture.file("Library/Containers/com.example.installed/Data/Library/Caches/data", bytes: 20_000)
        let catalog = CountingCatalog()
        var env = fixture.environment()
        env.apps = catalog

        let result = await CleanupEngine(env: env).scan()

        #expect(result.groups.count == CleanupGroupKind.allCases.count)
        // Xcode's extra builds, App caches and deleted apps' leftovers each listed them.
        #expect(catalog.lists == 1)
    }

    @Test func aProjectsRecordedFolderIsReadOncePerScan() throws {
        let fixture = try Fixture()
        let project = try fixture.dir(".claude/projects/-Projects-App")
        let line = try JSONSerialization.data(withJSONObject: ["cwd": "/Projects/App"]) + Data("\n".utf8)
        try line.write(to: project.appendingPathComponent("session.jsonl"))

        let shared = SharedScanReads()
        #expect(shared.recordedCwd(inTranscriptsOf: project) == "/Projects/App")
        try FileManager.default.removeItem(at: project.appendingPathComponent("session.jsonl"))
        #expect(shared.recordedCwd(inTranscriptsOf: project) == "/Projects/App", "The other scanners get the first answer")
        #expect(SharedScanReads().recordedCwd(inTranscriptsOf: project) == nil, "A new scan reads again")

        // A folder that names nothing is remembered too.
        let empty = try fixture.dir(".claude/projects/-Empty")
        #expect(shared.recordedCwd(inTranscriptsOf: empty) == nil)
        try line.write(to: empty.appendingPathComponent("session.jsonl"))
        #expect(shared.recordedCwd(inTranscriptsOf: empty) == nil)
    }

    // MARK: Measured once

    @Test func oldLogsAreListedAsTheEntryBuilderWouldWithoutMeasuringAgain() async throws {
        let fixture = try Fixture()
        try fixture.file("Library/Logs/a.log", bytes: 5_000, modified: daysAgo(30))
        try fixture.file("Library/Logs/DiagnosticReports/b.ips", bytes: 70_000, modified: daysAgo(40))
        try fixture.file("Library/Logs/Simulator/c.log", bytes: 30_000, modified: daysAgo(20))
        try fixture.file("Library/Logs/new.log", bytes: 1_000, modified: daysAgo(1))

        let logs = try #require(GeneralScanner.scan(await fixture.context(fixture.environment())).item("general.logs"))

        var bare = logs
        bare.entries = []
        let built = CleanupEntryBuilder.entries(for: bare, neverClean: NeverCleanFolders(NeverCleanList()))
        #expect(logs.entries.count == 3)
        #expect(logs.entries == built, "The same entries, stamps and order as the builder makes")
        #expect(logs.entries.reduce(Int64(0)) { $0 + ($1.sizeBytes ?? 0) } == logs.sizeBytes)

        // Xcode's device logs are listed the same way.
        try fixture.file("Library/Developer/Xcode/DeviceLogs/one.ips", bytes: 9_000, modified: daysAgo(30))
        try fixture.file("Library/Developer/Xcode/iOS Device Logs/two.ips", bytes: 4_000, modified: daysAgo(30))
        let device = try #require(XcodeScanner.deviceLogs(await fixture.context(fixture.environment())))
        var bareDevice = device
        bareDevice.entries = []
        #expect(device.entries.count == 2)
        #expect(device.entries == CleanupEntryBuilder.entries(for: bareDevice, neverClean: NeverCleanFolders(NeverCleanList())))
    }

    @Test func aLogInANeverCleanFolderIsLeftOutOfTheEntriesToo() async throws {
        let fixture = try Fixture()
        try fixture.file("Library/Logs/Keep/kept.log", bytes: 8_000, modified: daysAgo(30))
        try fixture.file("Library/Logs/gone.log", bytes: 6_000, modified: daysAgo(30))
        var settings = CleanupSettings.standard
        settings.neverClean = NeverCleanList(folders: [fixture.url("Library/Logs/Keep")])

        let logs = try #require(await CleanupEngine(env: fixture.environment()).scan(settings: settings).item("general.logs"))

        #expect(logs.entries.map(\.title) == ["gone.log"])
        #expect(logs.defaultAction.operation.paths == [canonical(fixture.url("Library/Logs/gone.log"))])
        #expect(logs.sizeBytes == fixture.size("Library/Logs/gone.log"))
    }

    @Test func historyKeepsTheStampsItReadWhenItFoundItOld() async throws {
        let fixture = try Fixture()
        try fixture.file(".codex/sessions/2026/09/14/rollout-old.jsonl", bytes: 90_000, modified: daysAgo(52))
        try fixture.file(".codex/sessions/2026/11/03/rollout-recent.jsonl", bytes: 80_000, modified: daysAgo(2))
        let chat = "7b0e4c1a-2f3d-4a5b-8c6d-9e0f1a2b3c4d"
        let project = ".claude/projects/-Projects-App"
        let cwd = try fixture.dir("Projects/App").path
        let line = try JSONSerialization.data(withJSONObject: ["cwd": cwd]) + Data("\n".utf8)
        try fixture.dir(project)
        try (line + Data(repeating: 0x20, count: 30_000)).write(to: fixture.url("\(project)/\(chat).jsonl"))
        try fixture.file("\(project)/\(chat)/tool-results/output.txt", bytes: 20_000, modified: daysAgo(45))
        for relative in ["\(project)/\(chat).jsonl", "\(project)/\(chat)/tool-results", "\(project)/\(chat)"] {
            try FileManager.default.setAttributes([.modificationDate: daysAgo(45)], ofItemAtPath: fixture.url(relative).path)
        }

        let group = AssistantHistoryScanner.scan(await fixture.context(fixture.environment()))

        for id in ["assistants.codexConversations", "assistants.claudeCodeConversations"] {
            let item = try #require(group.item(id))
            guard case .moveToTrash(let urls) = item.defaultAction.operation else {
                Issue.record("History only goes to the Trash")
                continue
            }
            #expect(item.changeStamps == FileStamp.read(all: urls), "\(id): what the clean compares against")
            #expect(item.sizeBytes == DirectorySizer.size(ofAll: urls).bytes, "\(id)")
            for entry in item.entries {
                guard case .moveToTrash(let entryURLs)? = entry.operations["trash"] else { continue }
                #expect(entry.changeStamps == FileStamp.read(all: entryURLs), "\(id): each line carries its own")
            }
        }
        #expect(group.item("assistants.claudeCodeConversations")?.defaultAction.operation.paths.count == 2,
                "The transcript and what it saved")
    }

    // MARK: Signatures

    /// Counts the signatures read, by app.
    private final class SignatureReads: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        var read: [String] { lock.withLock { names } }
        func add(_ name: String) { lock.withLock { names.append(name) } }
    }

    private func app(_ fixture: Fixture, _ name: String) throws -> URL {
        try fixture.file("Applications/\(name).app/Contents/Info.plist", bytes: 400)
        try fixture.file("Applications/\(name).app/Contents/MacOS/\(name)", bytes: 2_000)
        try fixture.file("Applications/\(name).app/Contents/_CodeSignature/CodeResources", bytes: 600)
        return fixture.url("Applications/\(name).app")
    }

    @Test func signaturesAreReadAgainOnlyWhenTheirAppChanges() throws {
        let fixture = try Fixture()
        let alpha = try app(fixture, "Alpha")
        let beta = try app(fixture, "Beta")
        let reads = SignatureReads()
        let signatures = AppGroupSignatures { url in
            reads.add(url.deletingPathExtension().lastPathComponent)
            return url.lastPathComponent == "Alpha.app" ? ["group.com.example.shared"] : []
        }

        #expect(signatures.groups(ofAppsAt: [alpha, beta]) == [["group.com.example.shared"], []])
        #expect(reads.read == ["Alpha", "Beta"])
        #expect(signatures.groups(ofAppsAt: [alpha, beta]) == [["group.com.example.shared"], []])
        #expect(reads.read == ["Alpha", "Beta"], "Nothing changed, so nothing is read again")

        // Updated: a new Info.plist.
        try Data(repeating: 0x01, count: 500).write(to: alpha.appendingPathComponent("Contents/Info.plist"))
        _ = signatures.groups(ofAppsAt: [alpha, beta])
        #expect(reads.read == ["Alpha", "Beta", "Alpha"])

        // Signed again in place, keeping the seal's size and date: its status-change time moves.
        let seal = beta.appendingPathComponent("Contents/_CodeSignature/CodeResources")
        let date = try #require(try FileManager.default.attributesOfItem(atPath: seal.path)[.modificationDate] as? Date)
        try Data(repeating: 0x02, count: 600).write(to: seal)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: seal.path)
        _ = signatures.groups(ofAppsAt: [alpha, beta])
        #expect(reads.read == ["Alpha", "Beta", "Alpha", "Beta"])

        // Only what the last scan found is kept.
        #expect(signatures.count == 2)
        _ = signatures.groups(ofAppsAt: [beta])
        #expect(signatures.count == 1)
        #expect(reads.read.count == 4)
    }

    // MARK: Ticking

    @MainActor
    @Test func aPartlyTickedItemsFiguresFollowEveryChange() throws {
        func entry(_ id: String, _ bytes: Int64, erasable: Bool) -> CleanupEntry {
            let url = URL(fileURLWithPath: "/tmp/\(id)")
            var operations: [String: CleanupOperation] = ["delete": .delete([url])]
            if erasable { operations["erase"] = .deleteContents([url]) }
            return CleanupEntry(id: id, title: id, sizeBytes: bytes, operations: operations)
        }
        var item = CleanupItem(id: "general.logs", group: .general, title: "Logs", explanation: "", sizeBytes: 100, actions: [
            CleanupAction(id: "delete", title: "Delete", operation: .delete([]), regeneration: .automatic, explanation: ""),
            CleanupAction(id: "erase", title: "Erase", operation: .deleteContents([]), regeneration: .automatic, explanation: "")
        ], isRecommended: true)
        item.entries = [entry("a", 10, erasable: false), entry("b", 20, erasable: true),
                        entry("c", 30, erasable: true), entry("d", 40, erasable: false)]
        let model = CleanUpViewModel(engine: CleanupEngine(env: try Fixture().environment()))
        model.apply(CleanupScanResult(groups: [CleanupGroup(kind: .general, items: [item])]))
        /// "state count bytes", read the way the rows read them.
        func figures() -> String {
            "\(model.selectionState(for: item)) \(model.selectedEntryCount(for: item)) \(model.selectedBytes(for: item))"
        }

        #expect(figures() == "on 4 100")
        model.setSelected(item.entries[0], in: item, false)
        #expect(figures() == "mixed 3 90")
        // Read again without a change: the same answer.
        #expect(figures() == "mixed 3 90")
        model.setSelected(item.entries[3], in: item, false)
        #expect(figures() == "mixed 2 50")
        model.setSelected(item.entries[0], in: item, true)
        #expect(figures() == "mixed 3 60")
        #expect(model.selectedEntryCount(for: item) == 3)

        // Erase can't clean a or d, so only b and c count.
        model.choose(item.actions[1], for: item)
        #expect(figures() == "mixed 2 50")
        model.choose(item.actions[0], for: item)
        #expect(figures() == "mixed 3 60")

        model.setSelected(item.entries[1], in: item, false)
        model.setSelected(item.entries[2], in: item, false)
        model.setSelected(item.entries[0], in: item, false)
        #expect(figures() == "off 0 0", "Unticking the last entry unticks the item")

        model.setSelected(item, true)
        #expect(figures() == "on 4 100")
        model.choose(item.actions[1], for: item)
        #expect(figures() == "mixed 2 50", "Ticked whole, only what Erase can clean")

        // A new result is worked out afresh.
        model.choose(item.actions[0], for: item)
        model.setSelected(item.entries[0], in: item, false)
        var smaller = item
        smaller.entries.removeLast()
        model.apply(CleanupScanResult(groups: [CleanupGroup(kind: .general, items: [smaller])]))
        #expect(model.selectionState(for: smaller) == .on && model.selectedBytes(for: smaller) == 60)
        #expect(model.selectedEntryCount(for: smaller) == 3)
    }

    @MainActor
    @Test func smartScansDetailsAreRedrawnOnlyWhenWhatTheyListChanges() throws {
        let model = CleanUpViewModel(engine: CleanupEngine(env: try Fixture().environment()))
        let logs = CleanupItem(id: "general.logs", group: .general, title: "Logs", explanation: "", sizeBytes: 10, actions: [
            CleanupAction(id: "delete", title: "Delete", operation: .delete([]), regeneration: .automatic, explanation: "")
        ], isRecommended: true)
        func list(_ items: [CleanupItem] = [logs], expanded: Set<String> = []) -> SmartScanDetailList {
            SmartScanDetailList(model: model, items: items, expandedIDs: expanded) { _ in }
        }
        #expect(list() == list(), "A tick or a new height changes none of these")
        #expect(list() != list(expanded: ["general.logs"]))
        #expect(list() != list([]))
    }
}
