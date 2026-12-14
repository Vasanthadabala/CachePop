import Foundation
import SwiftUI
import Testing
@testable import CachePop

@Suite("Clean Up: build output in project folders")
struct ProjectBuildTests {
    /// A project folder Xcode built into, with the proof and folders Xcode leaves there.
    private func derivedData(_ fixture: Fixture, _ path: String, bytes: Int = 40_000) throws {
        try fixture.file("\(path)/Build/Intermediates.noindex/App.build/main.o", bytes: bytes)
        try fixture.file("\(path)/ModuleCache.noindex/module.pcm", bytes: bytes)
        try fixture.file("\(path)/Logs/Build/log.xcactivitylog", bytes: 1_000)
    }

    @Test func buildOutputIsRecognisedOnlyBesideItsProjectFile() throws {
        let fixture = try Fixture()
        try fixture.file("Projects/Web/package.json", bytes: 100)
        try fixture.file("Projects/Web/node_modules/react/index.js")
        try fixture.file("Projects/Loose/node_modules/react/index.js")
        try fixture.file("Projects/Tool/Package.swift", bytes: 100)
        try fixture.file("Projects/Tool/.build/debug/tool")
        try fixture.file("Projects/Crate/Cargo.toml", bytes: 100)
        try fixture.file("Projects/Crate/target/CACHEDIR.TAG", bytes: 10)
        try fixture.file("Projects/Aim/Cargo.toml", bytes: 100)
        try fixture.file("Projects/Aim/target/notes.txt")
        try fixture.file("Projects/Droid/app/build.gradle.kts", bytes: 100)
        try fixture.file("Projects/Droid/app/build/outputs/app.apk")
        try fixture.file("Projects/Site/build/index.html")

        #expect(ProjectBuildScanner.kind(of: fixture.url("Projects/Web/node_modules")) == .nodeModules)
        #expect(ProjectBuildScanner.kind(of: fixture.url("Projects/Loose/node_modules")) == nil, "No package.json beside it")
        #expect(ProjectBuildScanner.kind(of: fixture.url("Projects/Tool/.build")) == .swiftPM)
        #expect(ProjectBuildScanner.kind(of: fixture.url("Projects/Crate/target")) == .cargo)
        #expect(ProjectBuildScanner.kind(of: fixture.url("Projects/Aim/target")) == nil, "A folder merely named target")
        #expect(ProjectBuildScanner.kind(of: fixture.url("Projects/Droid/app/build")) == .gradleBuild)
        #expect(ProjectBuildScanner.kind(of: fixture.url("Projects/Site/build")) == nil, "A folder merely named build")
        #expect(ProjectBuildScanner.kind(of: fixture.url("Projects/Web")) == nil)
    }

    @Test func toolsOwnFoldersAreNeverBuildOutput() throws {
        let fixture = try Fixture()
        // npm's own dependencies, an editor's extension and a package's nested dependencies
        // all have a package.json beside their node_modules.
        let lookalikes = [
            ".nvm/versions/node/v22/lib/node_modules/npm",
            ".vscode/extensions/publisher.extension",
            "Library/Application Support/Code/extensions/publisher.extension",
            "Projects/Web/node_modules/react",
            "Projects/Mac.app/Contents/Resources/app"
        ]
        for folder in lookalikes {
            try fixture.file("\(folder)/package.json", bytes: 100)
            try fixture.file("\(folder)/node_modules/dependency/index.js")
            #expect(ProjectBuildScanner.kind(of: fixture.url("\(folder)/node_modules")) == nil, "\(folder)")
        }
        // Too close to the top of a disk to be inside a project.
        #expect(!ProjectBuildScanner.isAllowedLocation(URL(fileURLWithPath: "/Volumes/Disk/node_modules")))
        #expect(!ProjectBuildScanner.isAllowedLocation(URL(fileURLWithPath: "/usr/local/lib/node_modules/npm/node_modules")))
        #expect(!ProjectBuildScanner.isAllowedLocation(URL(fileURLWithPath: "/opt/homebrew/lib/node_modules/npm/node_modules")))
    }

    @Test func derivedDataIsOfferedWholeOnlyWhenNothingElseIsInIt() throws {
        let fixture = try Fixture()
        try fixture.file("Projects/Notes/Notes.xcodeproj/project.pbxproj", bytes: 100)
        try derivedData(fixture, "Projects/Notes/build/TestDerivedData")
        // The same folder Xcode built into also holds a release and a saved log.
        try derivedData(fixture, "Projects/Notes/build")
        try fixture.file("Projects/Notes/build/Notes-1.0.dmg", bytes: 50_000)
        try fixture.file("Projects/Notes/build/build.log", bytes: 500)

        #expect(ProjectBuildScanner.kind(of: fixture.url("Projects/Notes/build/TestDerivedData")) == .derivedData)
        #expect(ProjectBuildScanner.kind(of: fixture.url("Projects/Notes/build")) == nil, "It holds a disk image too")
        #expect(ProjectBuildScanner.kind(of: fixture.url("Projects/Notes/build/Build")) == .derivedData)

        var visited = Set<String>()
        var budget = ProjectBuildScanner.folderBudget
        let found = ProjectBuildScanner.artefacts(in: fixture.url("Projects"), visited: &visited, budget: &budget)
        let project = ProjectBuildScanner.canonical(fixture.url("Projects/Notes"))
        let names = Set(found.map { ProjectBuildScanner.relativePath(of: $0.url, in: project) })
        #expect(names == ["build/TestDerivedData", "build/Build", "build/ModuleCache.noindex", "build/Logs"])
    }

    @Test func aProjectsBuildOutputIsOneUntickedRowThatOnlyGoesToTheTrash() async throws {
        let fixture = try Fixture()
        try fixture.file("Projects/Notes/Notes.xcodeproj/project.pbxproj", bytes: 100)
        try fixture.file("Projects/Notes/Sources/App.swift", bytes: 2_000)
        try derivedData(fixture, "Projects/Notes/build/TestDerivedData")
        try derivedData(fixture, "Projects/Notes/build")
        try fixture.file("Projects/Notes/build/Notes-1.0.dmg", bytes: 50_000)
        let engine = CleanupEngine(env: fixture.environment())

        let scanned = await engine.scan()
        let group = try #require(scanned.groups.first { $0.kind == .projects })
        let item = try #require(group.items.first)
        #expect(group.items.count == 1 && item.title == "Notes")
        #expect(!item.isRecommended, "Never ticked for you")
        #expect(item.defaultAction.regeneration == .movedToTrash)
        #expect(item.entries.map(\.title).sorted() == ["build", "build/TestDerivedData"])
        // The folders that prove the rest is build output are moved last.
        let mixed = try #require(item.entries.first { $0.title == "build" })
        #expect(mixed.operations["trash"]?.paths.last == canonical(fixture.url("Projects/Notes/build/Build")))

        for url in [fixture.url("Projects/Notes/build/TestDerivedData"), fixture.url("Projects/Notes/build/Build")] {
            #expect(PathSafety.violation(for: url, mode: .trash, home: fixture.home) != nil, "Only a project builds item may move it")
            #expect(PathSafety.violation(for: url, mode: .delete, home: fixture.home, isProjectBuild: true) != nil, "Never deleted outright")
            #expect(PathSafety.violation(for: url, mode: .trash, home: fixture.home, isProjectBuild: true) == nil)
        }

        let report = await engine.clean([.init(item: item, action: item.defaultAction)])
        guard case .movedToTrash = report.entries.first?.outcome else {
            Issue.record("Expected a move to the Trash, got \(String(describing: report.entries.first?.outcome))")
            return
        }
        #expect(!fixture.exists("Projects/Notes/build/TestDerivedData"))
        #expect(!fixture.exists("Projects/Notes/build/Build") && !fixture.exists("Projects/Notes/build/Logs"))
        #expect(fixture.exists("Projects/Notes/build/Notes-1.0.dmg"), "What isn't build output stays")
        #expect(fixture.exists("Projects/Notes/Sources/App.swift"))
        #expect(report.trashedItems.count == 4, "Each folder can be put back")
    }

    @Test func aFolderThatStoppedBeingBuildOutputIsKept() async throws {
        let fixture = try Fixture()
        try fixture.file("Projects/Web/package.json", bytes: 100)
        try fixture.file("Projects/Web/node_modules/react/index.js", bytes: 30_000)
        let engine = CleanupEngine(env: fixture.environment())
        let item = try #require(await engine.scan().groups.first { $0.kind == .projects }?.items.first)

        // The project changed after the scan: what's there now isn't known to be disposable.
        try FileManager.default.removeItem(at: fixture.url("Projects/Web/package.json"))
        let report = await engine.clean([.init(item: item, action: item.defaultAction)])

        guard case .failed(let message, _) = report.entries.first?.outcome else {
            Issue.record("Expected the move to be refused")
            return
        }
        #expect(message.contains("no longer looks like build output"))
        #expect(fixture.exists("Projects/Web/node_modules/react/index.js"))
    }

    @Test func buildOutputWaitsWhileABuildIsRunning() async throws {
        let fixture = try Fixture()
        try fixture.file("Projects/Tool/Package.swift", bytes: 100)
        try fixture.file("Projects/Tool/.build/debug/tool", bytes: 30_000)
        let building = ProcessSnapshot(executableNames: ["swift-build"])
        let engine = CleanupEngine(env: fixture.environment(processes: FakeProcessInspector(building)))

        let item = try #require(await engine.scan().groups.first { $0.kind == .projects }?.items.first)
        #expect(item.isBlocked)
        let report = await engine.clean([.init(item: item, action: item.defaultAction)])
        guard case .skipped = report.entries.first?.outcome else { Issue.record("Expected it to be skipped"); return }
        #expect(fixture.exists("Projects/Tool/.build/debug/tool"))
    }

    @Test func projectsAreFoundFromWhatXcodeAndCodingToolsRecorded() async throws {
        let fixture = try Fixture()
        // Neither project is in one of the folders conventionally used for code.
        try fixture.file("Work/Timer/Timer.xcodeproj/project.pbxproj", bytes: 100)
        try derivedData(fixture, "Work/Timer/DerivedData")
        let record: NSDictionary = ["WorkspacePath": fixture.url("Work/Timer/Timer.xcodeproj").path]
        try fixture.dir("Library/Developer/Xcode/DerivedData/Timer-abcdefghijklmnopqrstuvwxyzab")
        record.write(to: fixture.url("Library/Developer/Xcode/DerivedData/Timer-abcdefghijklmnopqrstuvwxyzab/info.plist"), atomically: true)

        try fixture.file("Clients/Shop/package.json", bytes: 100)
        try fixture.file("Clients/Shop/node_modules/react/index.js", bytes: 30_000)
        let transcript = try JSONSerialization.data(withJSONObject: ["cwd": fixture.url("Clients/Shop").path])
        try fixture.dir(".claude/projects/-Clients-Shop")
        try transcript.write(to: fixture.url(".claude/projects/-Clients-Shop/session.jsonl"))

        // Unrecorded, and not in a conventional folder: never looked at.
        try fixture.file("Stuff/Old/package.json", bytes: 100)
        try fixture.file("Stuff/Old/node_modules/react/index.js", bytes: 30_000)

        let group = await ProjectBuildScanner.scan(await fixture.context(fixture.environment()))

        #expect(Set(group.items.map(\.title)) == ["Timer", "Shop"])
        #expect(group.items.allSatisfy { $0.inUseCheck.isProjectBuilds })
    }

    @Test func projectBuildsNeverStartTicked() {
        let item = CleanupItem(id: "projects./x", group: .projects, title: "x", explanation: "", sizeBytes: 1,
                               actions: [CleanupAction(id: "trash", title: "", operation: .moveToTrash([]),
                                                       regeneration: .movedToTrash, explanation: "")],
                               isRecommended: true)
        #expect(!RecommendationPolicy.apply(to: item, threshold: nil).isRecommended)
    }
}

@Suite("Clean Up: AI tool history")
struct AssistantHistoryTests {
    private let oldChat = "7b0e4c1a-2f3d-4a5b-8c6d-9e0f1a2b3c4d"
    private let newChat = "8c1f5d2b-3a4e-4b6c-9d7e-0f1a2b3c4d5e"
    private let resumedChat = "9d2a6e3c-4b5f-4c7d-8e8f-1a2b3c4d5e6f"
    private let project = ".claude/projects/-fixture-Projects-App"

    /// Back-dates a file, or a folder and everything in it. A folder made just now would
    /// otherwise count as changed today.
    private func age(_ fixture: Fixture, _ relative: String, to date: Date) throws {
        let url = fixture.url(relative)
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) {
            for case let child as URL in enumerator {
                try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: child.path)
            }
        }
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    /// A Claude Code conversation: its transcript, which records the project folder, and what
    /// it saved beside the transcript.
    private func conversation(_ fixture: Fixture, _ id: String, in project: String, cwd: String, changed: Date) throws {
        let line = try JSONSerialization.data(withJSONObject: ["cwd": cwd]) + Data("\n".utf8)
        try fixture.dir(project)
        try (line + Data(repeating: 0x20, count: 60_000)).write(to: fixture.url("\(project)/\(id).jsonl"))
        try fixture.file("\(project)/\(id)/tool-results/output.txt", bytes: 20_000)
        try age(fixture, "\(project)/\(id).jsonl", to: changed)
        try age(fixture, "\(project)/\(id)", to: changed)
    }

    /// Codex and Claude Code as they leave a home folder: old and recent history side by side.
    private func history() throws -> Fixture {
        let fixture = try Fixture()
        try fixture.file(".codex/sessions/2026/09/14/rollout-old.jsonl.zst", bytes: 90_000, modified: daysAgo(52))
        try fixture.file(".codex/sessions/2026/08/02/rollout-older.jsonl", bytes: 70_000, modified: daysAgo(95))
        try fixture.file(".codex/sessions/2026/11/03/rollout-recent.jsonl", bytes: 80_000, modified: daysAgo(2))
        try fixture.file(".codex/sessions/2026/09/14/notes.txt", bytes: 5_000, modified: daysAgo(52))
        try fixture.file(".codex/thread_history_1.sqlite", bytes: 40_000, modified: daysAgo(52))

        try fixture.file(".codex/generated_images/thread-old/one.png", bytes: 50_000)
        try fixture.file(".codex/generated_images/thread-old/two.png", bytes: 50_000)
        try age(fixture, ".codex/generated_images/thread-old", to: daysAgo(47))
        try fixture.file(".codex/generated_images/thread-recent/one.png", bytes: 50_000)
        try age(fixture, ".codex/generated_images/thread-recent", to: daysAgo(4))

        let cwd = try fixture.dir("Projects/App").path
        try conversation(fixture, oldChat, in: project, cwd: cwd, changed: daysAgo(45))
        try conversation(fixture, newChat, in: project, cwd: cwd, changed: daysAgo(2))
        // An old transcript, but something beside it was written this week.
        try conversation(fixture, resumedChat, in: project, cwd: cwd, changed: daysAgo(45))
        try age(fixture, "\(project)/\(resumedChat)", to: daysAgo(3))
        try fixture.file("\(project)/memory/MEMORY.md", bytes: 2_000, modified: daysAgo(200))
        try fixture.file("\(project)/notes.jsonl", bytes: 2_000, modified: daysAgo(200))
        return fixture
    }

    @Test func onlyHistoryUntouchedForAMonthIsListedUntickedAndForTheTrash() async throws {
        let fixture = try history()
        let engine = CleanupEngine(env: fixture.environment())

        let group = try #require(await engine.scan().groups.first { $0.kind == .assistants })
        #expect(Set(group.items.map(\.id)) == ["assistants.codexConversations", "assistants.codexImages", "assistants.claudeCodeConversations"])
        #expect(group.items.allSatisfy { !$0.isRecommended && $0.defaultAction.regeneration == .movedToTrash })

        let codex = try #require(group.item("assistants.codexConversations"))
        #expect(Set(codex.defaultAction.operation.paths) == [
            canonical(fixture.url(".codex/sessions/2026/09/14/rollout-old.jsonl.zst")),
            canonical(fixture.url(".codex/sessions/2026/08/02/rollout-older.jsonl"))
        ])
        #expect(codex.entries.map(\.title) == ["September 2026", "August 2026"], "A line for each month, newest first")
        #expect(codex.detail == "2 conversations over a month old")

        let images = try #require(group.item("assistants.codexImages"))
        #expect(images.defaultAction.operation.paths == [canonical(fixture.url(".codex/generated_images/thread-old"))])
        #expect(images.detail == "2 images over a month old")

        let claude = try #require(group.item("assistants.claudeCodeConversations"))
        #expect(Set(claude.defaultAction.operation.paths) == [
            canonical(fixture.url("\(project)/\(oldChat).jsonl")), canonical(fixture.url("\(project)/\(oldChat)"))
        ], "The transcript and what it saved, and nothing else in the project's folder")
        #expect(claude.entries.map(\.title) == ["App"], "A line for each project")

        let report = await engine.clean(group.items.map { CleanupSelection(item: $0, action: $0.defaultAction) })
        #expect(report.entries.allSatisfy { if case .movedToTrash = $0.outcome { true } else { false } })
        #expect(report.trashedItems.count == 5, "Each can be put back")
        for gone in [".codex/sessions/2026/09/14/rollout-old.jsonl.zst", ".codex/sessions/2026/08/02/rollout-older.jsonl",
                     ".codex/generated_images/thread-old", "\(project)/\(oldChat).jsonl", "\(project)/\(oldChat)"] {
            #expect(!fixture.exists(gone), "\(gone)")
        }
        for kept in [".codex/sessions/2026/11/03/rollout-recent.jsonl", ".codex/sessions/2026/09/14/notes.txt",
                     ".codex/thread_history_1.sqlite", ".codex/generated_images/thread-recent/one.png",
                     "\(project)/\(newChat).jsonl", "\(project)/\(newChat)/tool-results/output.txt",
                     "\(project)/\(resumedChat).jsonl", "\(project)/memory/MEMORY.md", "\(project)/notes.jsonl"] {
            #expect(fixture.exists(kept), "\(kept)")
        }
    }

    @Test func historyIsNeverDeletedOutrightAndMemoryIsNeverTouched() throws {
        let fixture = try history()
        for path in [".codex/sessions/2026/09/14/rollout-old.jsonl.zst", ".codex/generated_images/thread-old",
                     "\(project)/\(oldChat).jsonl", "\(project)/\(oldChat)"] {
            #expect(PathSafety.violation(for: fixture.url(path), mode: .trash, home: fixture.home) == nil, "\(path)")
            #expect(PathSafety.violation(for: fixture.url(path), mode: .delete, home: fixture.home) != nil, "\(path)")
        }
        for path in ["\(project)/memory", "\(project)/memory/MEMORY.md", ".codex/thread_history_1.sqlite", ".codex/config.toml"] {
            for mode in [PathSafety.Mode.trash, .delete] {
                #expect(PathSafety.violation(for: fixture.url(path), mode: mode, home: fixture.home) != nil, "\(path)")
            }
        }
    }

    @Test func aConversationContinuedAfterTheScanIsKept() async throws {
        let fixture = try history()
        let engine = CleanupEngine(env: fixture.environment())
        let group = try #require(await engine.scan().groups.first { $0.kind == .assistants })
        let codex = try #require(group.item("assistants.codexConversations"))
        let claude = try #require(group.item("assistants.claudeCodeConversations"))

        // Picked up again after the scan: one Codex conversation, and the Claude Code one.
        let resumed = fixture.url(".codex/sessions/2026/09/14/rollout-old.jsonl.zst")
        try Data(repeating: 0x41, count: 95_000).write(to: resumed)
        try Data(repeating: 0x41, count: 10).write(to: fixture.url("\(project)/\(oldChat)/tool-results/new.txt"))

        let report = await engine.clean([codex, claude].map { CleanupSelection(item: $0, action: $0.defaultAction) })

        guard case .failed(let message, _) = report.entries.first?.outcome else { Issue.record("Expected part of it to be kept"); return }
        #expect(message == "Kept 1 item that changed since the scan.")
        #expect(fixture.exists(".codex/sessions/2026/09/14/rollout-old.jsonl.zst"))
        #expect(!fixture.exists(".codex/sessions/2026/08/02/rollout-older.jsonl"), "The one nobody touched still goes")
        #expect(report.entries.first?.trashed.count == 1)
        // Its transcript hadn't changed, but its folder had; the transcript alone still went,
        // and can be put back.
        #expect(fixture.exists("\(project)/\(oldChat)/tool-results/new.txt"))
    }

    @Test func choosingOneMonthStillChecksWhatChanged() async throws {
        let fixture = try history()
        let engine = CleanupEngine(env: fixture.environment())
        let codex = try #require(await engine.scan().item("assistants.codexConversations"))
        let september = try #require(codex.entries.first { $0.title == "September 2026" })
        try Data(repeating: 0x41, count: 95_000).write(to: fixture.url(".codex/sessions/2026/09/14/rollout-old.jsonl.zst"))

        let selections = codex.scopedSelections(entryIDs: [september.id], actionID: nil)
        let report = await engine.clean(selections)

        guard case .skipped(let reason) = report.entries.first?.outcome else { Issue.record("Expected it to be kept"); return }
        #expect(reason == "It changed since the scan, so it was kept.")
        #expect(fixture.exists(".codex/sessions/2026/09/14/rollout-old.jsonl.zst"))
        #expect(fixture.exists(".codex/sessions/2026/08/02/rollout-older.jsonl"), "August wasn't chosen")
    }

    @Test func aDeletedProjectsConversationsAreListedOnlyWithThatProject() async throws {
        let fixture = try Fixture()
        let gone = ".claude/projects/-fixture-Projects-Gone"
        try conversation(fixture, oldChat, in: gone, cwd: fixture.url("Projects/Gone").path, changed: daysAgo(45))

        let result = await CleanupEngine(env: fixture.environment()).scan()

        #expect(result.item("leftovers.projects.claudeCode") != nil)
        #expect(result.item("assistants.claudeCodeConversations") == nil, "Not offered a second time")
    }

    @Test func aBigThreadDatabaseIsExplainedRatherThanOffered() throws {
        #expect(AssistantHistoryScanner.monthTitle("2026-10") == "October 2026")
        #expect(AssistantHistoryScanner.monthTitle("unknown") == "Other")
        let item = CleanupItem(id: "assistants.x", group: .assistants, title: "x", explanation: "", sizeBytes: 1,
                               actions: [CleanupAction(id: "trash", title: "", operation: .moveToTrash([]),
                                                       regeneration: .movedToTrash, explanation: "")],
                               isRecommended: true)
        #expect(!RecommendationPolicy.apply(to: item, threshold: nil).isRecommended, "Never ticked for you")
        // Held in a constant: a fixture removes its folder as soon as nothing refers to it.
        let fixture = try history()
        #expect(AssistantHistoryScanner.threadDatabaseBytes(home: fixture.home) > 0)
        #expect(AssistantHistoryScanner.scan(ScanContext(env: fixture.environment(), processes: .empty, tools: .none)).notes.isEmpty,
                "A small one needs no explanation")
    }
}

@Suite("Clean Up: unfinished downloads")
struct UnfinishedDownloadTests {
    @Test func onlyDownloadsTheirBrowserGaveUpOnAreListed() async throws {
        let fixture = try Fixture()
        try fixture.file("Downloads/Old.zip.crdownload", bytes: 900_000, modified: daysAgo(3))
        try fixture.file("Downloads/Arriving.zip.crdownload", bytes: 900_000, modified: fixedNow.addingTimeInterval(-600))
        // Safari keeps an unfinished download as a folder; the newest change inside it counts.
        try fixture.file("Downloads/Film.mkv.download/Film.mkv", bytes: 900_000, modified: daysAgo(9))
        try FileManager.default.setAttributes([.modificationDate: daysAgo(9)], ofItemAtPath: fixture.url("Downloads/Film.mkv.download").path)

        let group = DownloadsScanner.scan(await fixture.context(fixture.environment()))

        #expect(Set(group.items.map(\.title)) == ["Old.zip.crdownload", "Film.mkv.download"])
        let old = try #require(group.item("downloads.file.Old.zip.crdownload"))
        #expect(old.explanation.contains("never finished"))
        #expect(!old.isRecommended && old.defaultAction.regeneration == .movedToTrash)
        #expect(old.download.map(canonical) == canonical(fixture.url("Downloads/Old.zip.crdownload")), "Its own row, like any download")
    }

    @Test func aDownloadWithNoReadableDateIsLeftAlone() {
        #expect(!DownloadsScanner.isAbandoned(URL(fileURLWithPath: "/nonexistent/file.part"), now: fixedNow))
    }
}

@Suite("Maintenance")
struct MaintenanceTests {
    @Test func everyJobIsDescribedAndRunsOneFixedWay() {
        #expect(Set(MaintenanceTask.all.map(\.id)) == Set(MaintenanceTaskID.allCases))
        #expect(MaintenanceTask.all.count == MaintenanceTaskID.allCases.count)
        for task in MaintenanceTask.all {
            let asAdministrator = AdminMaintenance(task: task.id) != nil
            let asYou = !LiveMaintenanceRunner.commands(for: task.id).isEmpty
            #expect(asAdministrator != asYou, "\(task.id) runs exactly one way")
            #expect(task.needsAdministrator == asAdministrator, "\(task.id) says whether it asks for a password")
        }
        // Full paths only, so nothing on PATH can stand in for a tool.
        for command in MaintenanceTaskID.allCases.flatMap(LiveMaintenanceRunner.commands) {
            #expect(command.executable.path.hasPrefix("/usr/bin/") || command.executable.path.hasPrefix("/System/"))
        }
    }

    @Test func theSecondCopyAcceptsOnlyAJobsName() {
        #expect(AdminMaintenance(arguments: ["--maintenance", "flushDNS"])?.task == .flushDNS)
        #expect(AdminMaintenance(arguments: ["--maintenance", "resetQuickLook"]) == nil, "Doesn't need an administrator")
        #expect(AdminMaintenance(arguments: ["--maintenance", "flushDNS", "; rm -rf ~"]) == nil)
        #expect(AdminMaintenance(arguments: ["--maintenance", "/usr/sbin/purge"]) == nil, "Never a command")
        #expect(AdminMaintenance(arguments: ["--switch-daemon", "flushDNS"]) == nil)
        #expect(AdminMaintenance(arguments: []) == nil)

        let request = try? #require(AdminMaintenance(task: .reindexSpotlight))
        #expect(request?.arguments == ["--maintenance", "reindexSpotlight"])
        #expect(request?.script == "do shell script \"/usr/bin/mdutil -E /\" with administrator privileges")
        for command in AdminMaintenance.commands.values {
            #expect(!command.contains("\"") && !command.contains("\\") && !command.contains("$"))
        }
    }

    @Test func aJobRunsItsToolsInOrderAndStopsAtAFailure() async {
        let quiet = FakeCommandRunner { _ in CommandOutput(status: 0, stdout: "", stderr: "") }
        let runner = LiveMaintenanceRunner(runner: quiet, program: nil)
        #expect(await runner.run(.resetQuickLook) == .done)
        #expect(quiet.calls.map(\.arguments) == [["-r"], ["-r", "cache"]])
        #expect(quiet.calls.allSatisfy { $0.executable == LiveMaintenanceRunner.qlmanage })

        let failing = FakeCommandRunner { _ in CommandOutput(status: 1, stdout: "", stderr: "couldn't reach the server") }
        let outcome = await LiveMaintenanceRunner(runner: failing, program: nil).run(.refreshAppRegistrations)
        #expect(outcome == .failed("lsregister reported: couldn't reach the server"))
        #expect(failing.calls.count == 1, "Nothing more runs after a failure")
    }

    @Test @MainActor func anAdministratorJobGoesToTheSecondCopyByName() async {
        let program = URL(fileURLWithPath: "/fake/CachePop.app/Contents/MacOS/CachePop")
        // What the second copy prints when the password prompt is dismissed.
        let refusal = DaemonSwitchProcess.report("User canceled.", code: -128)
        let cancelled = FakeCommandRunner { _ in CommandOutput(status: 1, stdout: refusal, stderr: "") }
        #expect(await LiveMaintenanceRunner(runner: cancelled, program: program).run(.flushDNS) == .cancelled)
        #expect(cancelled.calls.map(\.executable) == [program])
        #expect(cancelled.calls.first?.arguments == ["--maintenance", "flushDNS"], "The job's name, never its command")

        let done = FakeCommandRunner { _ in CommandOutput(status: 0, stdout: "", stderr: "") }
        #expect(await LiveMaintenanceRunner(runner: done, program: program).run(.releaseFileCache) == .done)
        #expect(await LiveMaintenanceRunner(runner: done, program: nil).run(.flushDNS) != .done, "No program to start")
    }

    /// Finishes when told to, so a test can look at the page while a job is still running.
    private final class HeldRunner: MaintenanceRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [CheckedContinuation<MaintenanceOutcome, Never>] = []
        private var started: [MaintenanceTaskID] = []

        var runs: [MaintenanceTaskID] { lock.withLock { started } }

        func run(_ task: MaintenanceTaskID) async -> MaintenanceOutcome {
            await withCheckedContinuation { continuation in
                lock.withLock {
                    started.append(task)
                    waiting.append(continuation)
                }
            }
        }

        func finish(_ outcome: MaintenanceOutcome) {
            let next = lock.withLock { waiting.isEmpty ? nil : waiting.removeFirst() }
            next?.resume(returning: outcome)
        }
    }

    private func waitFor(_ predicate: @MainActor () -> Bool) async throws {
        for _ in 0..<400 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await predicate(), "The job did not get that far.")
    }

    @Test @MainActor func oneJobRunsAtATimeAndRecordsWhenItFinished() async throws {
        let runner = HeldRunner()
        let model = MaintenanceViewModel(runner: runner, now: { fixedNow })
        var saved: [String: Double] = [:]
        model.saveLastRun = { saved = $0 }
        let quickLook = MaintenanceTask.task(.resetQuickLook)
        let dns = MaintenanceTask.task(.flushDNS)

        model.request(quickLook)
        try await waitFor { runner.runs == [.resetQuickLook] }
        #expect(model.state(for: quickLook) == .running && model.isBusy)
        model.request(dns)
        #expect(model.state(for: dns) == .idle, "A second job waits its turn, so two password prompts never overlap")

        runner.finish(.done)
        try await waitFor { !model.isBusy }
        #expect(model.state(for: quickLook) == .done)
        #expect(model.lastRun[.resetQuickLook] == fixedNow)
        #expect(saved == ["resetQuickLook": fixedNow.timeIntervalSince1970])

        model.request(dns)
        try await waitFor { runner.runs.count == 2 }
        runner.finish(.cancelled)
        try await waitFor { !model.isBusy }
        #expect(model.state(for: dns) == .cancelled)
        #expect(model.lastRun[.flushDNS] == nil, "A cancelled job didn't run")

        model.resetForNavigation()
        #expect(model.state(for: quickLook) == .idle && model.lastRun[.resetQuickLook] == fixedNow)
    }

    @Test @MainActor func aJobWithACautionAsksFirst() async throws {
        let runner = HeldRunner()
        let model = MaintenanceViewModel(runner: runner)
        let spotlight = MaintenanceTask.task(.reindexSpotlight)
        try #require(spotlight.caution != nil)

        model.request(spotlight)
        #expect(model.taskToConfirm == spotlight && !model.isBusy && runner.runs.isEmpty)
        model.confirm()
        try await waitFor { runner.runs == [.reindexSpotlight] }
        #expect(model.taskToConfirm == nil)
        runner.finish(.failed("mdutil refused"))
        try await waitFor { !model.isBusy }
        #expect(model.state(for: spotlight) == .failed("mdutil refused"))
    }

    @Test @MainActor func whenJobsLastRanIsReadFromSettings() {
        let model = MaintenanceViewModel(runner: InertMaintenanceRunner(delay: .zero))
        model.savedLastRun = { ["flushDNS": fixedNow.timeIntervalSince1970, "aJobFromALaterVersion": 1] }
        #expect(model.lastRun == [.flushDNS: fixedNow])
    }
}

@Suite("Smart Scan", .serialized)
@MainActor
struct SmartScanTests {
    @MainActor
    private final class Harness {
        let fixture: Fixture
        let suite = "CachePop.smartScan.\(UUID().uuidString)"
        let model: AppModel

        init() throws {
            fixture = try Fixture()
            let defaults = try #require(UserDefaults(suiteName: suite))
            model = AppModel(environment: fixture.environment(),
                             settings: AppSettings(defaults: defaults, canChangeLoginItem: false),
                             history: CleanHistory(inMemory: true), notifications: SilentNotifications(),
                             fanController: InertFanController(), startupControl: DemoStartupControl(),
                             maintenanceRunner: InertMaintenanceRunner(delay: .zero))
        }

        isolated deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }
    }

    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<800 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(predicate(), "The scan did not finish.")
    }

    @Test func theAppOpensOnSmartScanAndSectionsKeepTheirNumbers() {
        #expect(AppSection.home == .smartScan)
        #expect(AppSection.cleanUp.shortcut == "1" && AppSection.loginItems.shortcut == "7")
        #expect(AppSection.maintenance.shortcut == "8" && AppSection.smartScan.shortcut == "0")
        let keys = AppSection.navigation.compactMap(\.shortcut?.character)
        #expect(Set(keys).count == keys.count)
    }

    @Test func aQuickScanLooksOnlyAtAppCachesAndLogs() async throws {
        let h = try Harness()
        let model = h.model
        try h.fixture.file("Library/Caches/com.example.app/data", bytes: 400_000)
        try h.fixture.file("Library/Logs/old.log", bytes: 50_000, modified: daysAgo(40))
        // Deeper things a quick scan leaves to their own sections, and things that don't come back.
        try h.fixture.file("Downloads/Film.mkv", bytes: 900_000)
        try h.fixture.file(".Trash/thrown-away.zip", bytes: 700_000)
        try h.fixture.file("Library/Developer/Xcode/DerivedData/App-abcdefghijklmnopqrstuvwxyzab/Build/product", bytes: 800_000)
        try h.fixture.file("Projects/Web/package.json", bytes: 100)
        try h.fixture.file("Projects/Web/node_modules/react/index.js", bytes: 600_000)
        #expect(model.section == .smartScan && model.smartScan.phase == .idle)
        #expect(model.smartScan.tiles.allSatisfy { $0.state == .waiting && !$0.hasDetails })

        model.smartScan.scan()
        #expect(model.smartScan.phase == .scanning && model.cleanUp.scope == .quick)
        try await waitFor { model.smartScan.phase == .results }

        let scan = model.smartScan
        #expect(model.cleanUp.result.groups.map(\.kind) == [.general], "One category, nothing deep")
        #expect(Set(model.cleanUp.result.allItems.map(\.id)) == ["general.appCaches", "general.logs"],
                "No Trash: only what comes back by itself")
        #expect(scan.safeToCleanBytes == model.cleanUp.selectedBytes && scan.safeToCleanBytes >= 450_000)
        #expect(scan.junkFoundBytes < 600_000, "Downloads, derived data and project builds aren't counted")
        #expect(model.sidebarStatus(for: .smartScan).subtitle.contains("safe to clean"))
        // It's Smart Scan's result: Clean Up's row stays as it was before any scan.
        #expect(model.sidebarStatus(for: .cleanUp) == SidebarStatus(subtitle: "Caches & developer junk"))
        #expect(model.cleanUp.ownPhase == .start)

        let caches = try #require(scan.tiles.first { $0.id == "apps" })
        #expect(caches.state == .found && caches.bytes >= 400_000 && caches.selection == .on)
        #expect(scan.tiles.first { $0.id == "web" }?.state == .nothing)

        // A tile opens what it found on this page; one with nothing behind it doesn't open.
        scan.open(try #require(scan.tiles.first { $0.id == "web" }))
        #expect(scan.openedTileID == nil)
        scan.open(caches)
        #expect(scan.openedItems.map(\.id) == ["general.appCaches"] && model.section == .smartScan)
        // Unticking part of it there is the same choice Clean Up holds.
        let item = try #require(scan.openedItems.first)
        model.cleanUp.setSelected(item, false)
        #expect(scan.tiles.first { $0.id == "apps" }?.selection == .off)
        #expect(scan.safeToCleanBytes < 400_000)
        model.cleanUp.setSelected(item, true)

        // Leaving Smart Scan clears its results, like leaving Clean Up does.
        model.section = .systemMonitor
        #expect(scan.phase == .idle && scan.openedTileID == nil)
        model.section = .smartScan
        #expect(scan.phase == .idle)

        // So Clean Up opens on its own start page, not on Smart Scan's quick result, and its own
        // scan covers everything.
        scan.scan()
        try await waitFor { scan.phase == .results }
        model.section = .cleanUp
        #expect(model.cleanUp.phase == .start, "Smart Scan's quick result isn't shown in Clean Up")
        model.cleanUp.scan()
        #expect(model.cleanUp.scope == .everything)
        try await waitFor { model.cleanUp.phase == .review }
        #expect(model.cleanUp.result.groups.map(\.kind) == CleanupGroupKind.allCases)
        #expect(model.cleanUp.result.allItems.contains { $0.id == "general.trash" })
        model.section = .smartScan
        #expect(scan.phase == .idle && model.cleanUp.scope == .everything)
    }

    @Test func everythingAQuickScanFindsIsOnOneOfFourTiles() async throws {
        let h = try Harness()
        let model = h.model
        try h.fixture.file("Library/Caches/com.example.app/data", bytes: 400_000)
        // A browser's caches are web caches, like the ones a web-based app keeps.
        try h.fixture.file("Library/Caches/Google/Chrome/Default/Cache/data_1", bytes: 300_000)
        try h.fixture.file("Library/Caches/Firefox/Profiles/main/cache2/entry", bytes: 200_000)
        try h.fixture.file("Library/Application Support/Slack/Cache/Cache_Data/x", bytes: 150_000)
        try h.fixture.file("Library/Application Support/Slack/Local Storage/leveldb", bytes: 100)
        try h.fixture.file("Library/Logs/old.log", bytes: 50_000, modified: daysAgo(40))
        // Mail's copies of opened attachments are left to a full scan.
        try h.fixture.file("Library/Containers/com.apple.mail/Data/Library/Mail Downloads/AAA/invoice.pdf", bytes: 250_000)

        model.smartScan.scan()
        try await waitFor { model.smartScan.phase == .results }
        let scan = model.smartScan

        #expect(scan.tiles.map(\.id) == ["apps", "web", "macOS", "logs"])
        let found = model.cleanUp.result.allItems
        #expect(Set(found.map(\.id)) == ["general.appCaches", "general.browserCaches", "general.appWebCaches", "general.logs"])
        #expect(found.first { $0.id == "general.appCaches" }?.entries.count == 1, "Browsers aren't listed with apps")
        #expect(found.first { $0.id == "general.browserCaches" }?.entries.count == 2)

        let web = try #require(scan.tiles.first { $0.id == "web" })
        #expect(web.state == .found && web.bytes >= 650_000 && web.selection == .on && web.caption == "2 items")
        #expect(scan.tiles.first { $0.id == "apps" }?.caption == "1 app")
        #expect(scan.tiles.first { $0.id == "macOS" }?.state == .nothing)
        #expect(scan.tiles.first { $0.id == "logs" }?.state == .found)

        // Nothing the scan would clean is off the page.
        var shown: [String] = []
        for tile in scan.tiles where tile.hasDetails {
            scan.open(tile)
            shown += scan.openedItems.map(\.id)
        }
        #expect(shown.sorted() == found.map(\.id).sorted())
        scan.openedTileID = "web"
        #expect(Set(scan.openedItems.map(\.id)) == ["general.browserCaches", "general.appWebCaches"])

        // Unticking one of the two leaves the tile partly ticked.
        model.cleanUp.setSelected(try #require(scan.openedItems.first), false)
        #expect(scan.tiles.first { $0.id == "web" }?.selection == .mixed)

        // A full scan of the same Mac does list Mail's attachments.
        model.section = .cleanUp
        model.cleanUp.scan()
        try await waitFor { model.cleanUp.phase == .review && model.cleanUp.scope == .everything }
        #expect(model.cleanUp.result.allItems.contains { $0.id == "general.mailAttachments" })
    }

    @Test func browsersAreToldFromOtherApps() {
        #expect(["Google Chrome", "Chrome", "com.google.Chrome", "BraveSoftware", "Brave Browser", "Firefox", "org.mozilla.firefox",
                 "Microsoft Edge", "com.microsoft.edgemac", "Arc", "company.thebrowser.Browser", "Opera", "com.vivaldi.Vivaldi",
                 "Safari"].allSatisfy(AppCacheOwnership.isBrowser))
        #expect(!["Slack", "com.spotify.client", "com.google.android.studio", "Claude", "Archive Utility", "org.mozilla.thunderbird",
                  "Operator"].contains(where: AppCacheOwnership.isBrowser))
    }

    @Test func aQuickScanNeverAsksToolsOrListsWhatGoesForGood() async throws {
        let fixture = try Fixture()
        try fixture.file("Library/Caches/com.example.app/data", bytes: 400_000)
        try fixture.file(".Trash/thrown-away.zip", bytes: 700_000)
        let runner = FakeCommandRunner { _ in CommandOutput(status: 0, stdout: "2026-11-01-101530\n", stderr: "") }
        let engine = CleanupEngine(env: fixture.environment(runner: runner))

        let quick = await engine.scan(settings: CleanupSettings(scope: .quick))

        #expect(quick.groups.map(\.kind) == [.general])
        #expect(quick.allItems.map(\.id) == ["general.appCaches"])
        #expect(quick.allItems.allSatisfy { CleanupScanScope.quick.includes($0) })
        #expect(runner.calls.isEmpty, "No tmutil, simctl or brew: nothing slow, nothing deep")

        let trash = CleanupItem(id: "general.trash", group: .general, title: "Trash", explanation: "", sizeBytes: 1,
                                actions: [CleanupAction(id: "empty", title: "", operation: .deleteContents([]),
                                                        regeneration: .permanent, explanation: "")],
                                isRecommended: false)
        #expect(!CleanupScanScope.quick.includes(trash) && CleanupScanScope.everything.includes(trash))
        #expect(CleanupScanScope.quick.kinds == [.general] && CleanupScanScope.everything.kinds == CleanupGroupKind.allCases)
    }

    @Test func aFullCleanSeenFromSmartScanShowsNoTiles() async throws {
        let h = try Harness()
        let model = h.model
        try h.fixture.file("Library/Developer/Xcode/DerivedData/App-abcdefghijklmnopqrstuvwxyzab/Build/product", bytes: 800_000)
        model.section = .cleanUp
        model.cleanUp.scan()
        try await waitFor { model.cleanUp.phase == .review }
        model.cleanUp.confirmClean()
        // Opened while Clean Up's own clean is still running or just finished.
        model.section = .smartScan
        try await waitFor { model.cleanUp.phase == .done || model.cleanUp.phase == .start }
        #expect(model.smartScan.tiles.allSatisfy { !$0.hasDetails }, "A full scan's findings aren't a quick scan's")
        #expect(model.smartScan.tiles.count == SmartScanViewModel.Category.allCases.count)
    }

    @Test func cleaningFromSmartScanGoesThroughCleanUpsConfirmation() async throws {
        let h = try Harness()
        let model = h.model
        try h.fixture.file("Library/Caches/com.example.app/data", bytes: 400_000)
        model.smartScan.scan()
        try await waitFor { model.smartScan.phase == .results }

        model.cleanUp.requestClean()
        #expect(model.cleanUp.isConfirming && h.fixture.exists("Library/Caches/com.example.app/data"), "Nothing is removed before the confirmation")
        model.cleanUp.confirmClean()
        try await waitFor { model.smartScan.phase == .done }
        #expect(!h.fixture.exists("Library/Caches/com.example.app/data"))
        #expect(model.smartScan.freedBytes >= 0 && model.cleanUp.report != nil)
        #expect(model.history.records.count == 1)
        model.smartScan.startOver()
        #expect(model.smartScan.phase == .idle && model.cleanUp.scope == .everything)
    }

    @Test func stoppingAScanReturnsToTheEmptyPage() async throws {
        let h = try Harness()
        let model = h.model
        try h.fixture.file("Library/Caches/com.example.app/data", bytes: 400_000)
        model.smartScan.scan()
        model.smartScan.stop()
        try await Task.sleep(for: .milliseconds(80))
        #expect(model.smartScan.phase == .idle)
        #expect(model.cleanUp.phase == .start && model.cleanUp.finishedGroups.isEmpty)
    }
}
