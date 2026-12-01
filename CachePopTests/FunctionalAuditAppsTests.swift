import Foundation
import Testing
@testable import CachePop

// MARK: - Fakes and fixtures

/// Drives the Applications screen with scripted apps and Library files, and records what the
/// screen asked for.
@MainActor
private final class AuditAppManager: ApplicationManaging {
    var apps: [ApplicationDetails]
    var files: [String: [ApplicationRelatedFile]] = [:]
    var running = false
    var movable = true
    private(set) var quitCalls = 0
    private(set) var uninstallCalls = 0

    init(apps: [ApplicationDetails]) { self.apps = apps }

    func scanApplications(onProgress: @escaping @MainActor @Sendable (Double) -> Void) async -> [ApplicationDetails] {
        onProgress(1)
        return apps
    }
    func findRelatedFiles(for app: ApplicationDetails, installedBundleIDs: Set<String>?, priority: TaskPriority) async -> [ApplicationRelatedFile] {
        files[app.id] ?? []
    }
    func isRunning(_ app: ApplicationDetails) -> Bool { running }
    func quitIfRunning(_ app: ApplicationDetails) async -> Bool {
        quitCalls += 1
        return true
    }
    func canMoveToTrash(_ app: ApplicationDetails) -> Bool { movable }
    func uninstall(app: ApplicationDetails, removing relatedFiles: [ApplicationRelatedFile]) async throws -> UninstallResult {
        uninstallCalls += 1
        return UninstallResult(app: app, bytesFreed: 0, filesRemoved: 1, failedPaths: [])
    }
}

/// Records what would go to the Trash and moves nothing.
@MainActor
private final class RecordingFileActions: FileActionPerforming {
    private(set) var moved: [String] = []
    func moveToTrash(paths: [String], reviewed: [String: FileReviewIdentity]) async -> FileActionResult {
        moved += paths
        return FileActionResult(bytesFreed: 0, itemsRemoved: paths.count, errors: [])
    }
}

private func details(_ path: String, id: String = "com.fixture.audit", name: String = "Fixture",
                     size: Int64 = 42, lastUsed: Date? = nil) -> ApplicationDetails {
    ApplicationDetails(id: path, name: name, path: path, bundleIdentifier: id, version: "1",
                       sizeBytes: size, lastUsedDate: lastUsed)
}

/// A minimal app bundle inside the fixture.
@discardableResult
private func makeApp(_ fixture: Fixture, _ relative: String, id: String, name: String) throws -> URL {
    let plist = try fixture.file("\(relative)/Contents/Info.plist", bytes: 0)
    let data = try PropertyListSerialization.data(fromPropertyList: [
        "CFBundleName": name, "CFBundleIdentifier": id,
        "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "1"
    ], format: .xml, options: 0)
    try data.write(to: plist)
    return fixture.url(relative)
}

@MainActor
private func waitFor(_ condition: () -> Bool) async throws {
    for _ in 0..<300 where !condition() {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(condition())
}

/// Scans and waits until the first app's Library files are on screen.
@MainActor
private func scanned(_ model: AppsViewModel) async throws {
    model.scan()
    try await waitFor {
        model.hasScanned && !model.isScanning && !model.isLoadingRelatedFiles && !model.isMeasuringLibraries
    }
}

// MARK: - Which Library files belong to an app

@Suite("Functional audit: uninstall leftovers")
struct FunctionalAuditLeftoversTests {
    /// A throwaway home folder with the given Library entries (a trailing "/" makes a folder).
    private func home(_ entries: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("audit-leftovers-\(UUID().uuidString)", isDirectory: true)
        for entry in entries {
            let url = root.appendingPathComponent(entry)
            if entry.hasSuffix("/") {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: url)
            }
        }
        return root
    }

    private func relative(_ candidates: [AppLeftovers.Candidate], in home: URL) -> Set<String> {
        let base = home.standardizedFileURL.path + "/"
        return Set(candidates.map { $0.url.standardizedFileURL.path.replacingOccurrences(of: base, with: "") })
    }

    @Test func firefoxFoldersAreSharedWhileAnotherEditionIsInstalled() throws {
        let root = try home([
            "Library/Application Support/Firefox/Profiles/",
            "Library/Caches/Firefox/",
            "Library/Preferences/org.mozilla.firefox.plist"
        ])
        defer { try? FileManager.default.removeItem(at: root) }

        func found(_ others: Set<String>) -> [AppLeftovers.Candidate] {
            AppLeftovers.candidates(bundleID: "org.mozilla.firefox", name: "Firefox", home: root, otherBundleIDs: others)
        }
        let profileFolders: Set<String> = ["Library/Application Support/Firefox", "Library/Caches/Firefox"]

        // The folders are found either way; only whether they start ticked changes.
        for others in [[], ["org.mozilla.firefoxdeveloperedition"]] as [Set<String>] {
            #expect(relative(found(others), in: root) == profileFolders.union(["Library/Preferences/org.mozilla.firefox.plist"]))
        }
        #expect(relative(found(["org.mozilla.firefoxdeveloperedition"]).filter(\.isSharedWithAnotherApp), in: root) == profileFolders)
        #expect(relative(found(["org.mozilla.nightly"]).filter(\.isSharedWithAnotherApp), in: root) == profileFolders)
        // Alone, or beside apps that don't use Firefox's profiles, nothing is held back.
        #expect(found([]).allSatisfy { !$0.isSharedWithAnotherApp })
        #expect(found(["org.mozilla.thunderbird", "com.google.chrome"]).allSatisfy { !$0.isSharedWithAnotherApp })
    }

    @Test func aVersionedFolderRuleStopsAtTheVersionNumber() throws {
        let root = try home([
            "Library/Application Support/Google/AndroidStudio2026.1.4/",
            "Library/Application Support/Google/AndroidStudioPreview2026.2.1/",
            "Library/Caches/Google/AndroidStudio2026.1.4/",
            "Library/Caches/Google/AndroidStudioPreview2026.2.1/",
            "Library/Logs/Google/AndroidStudioPreview2026.2.1/"
        ])
        defer { try? FileManager.default.removeItem(at: root) }

        let studio = AppLeftovers.candidates(bundleID: "com.google.android.studio", name: "Android Studio",
                                             home: root, otherBundleIDs: [])
        #expect(relative(studio, in: root) == [
            "Library/Application Support/Google/AndroidStudio2026.1.4",
            "Library/Caches/Google/AndroidStudio2026.1.4"
        ])
    }

    @Test func jetBrainsFoldersBelongToTheirOwnIDE() throws {
        let root = try home([
            "Library/Application Support/JetBrains/IntelliJIdea2026.3/",
            "Library/Caches/JetBrains/IntelliJIdea2026.3/",
            "Library/Logs/JetBrains/IntelliJIdea2026.3/",
            "Library/Preferences/com.jetbrains.intellij.plist",
            // Not IntelliJ IDEA's:
            "Library/Application Support/JetBrains/PyCharm2026.1/",
            "Library/Application Support/JetBrains/Toolbox/",
            "Library/Application Support/JetBrains/IntelliJIdeaBackup/"
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let ideaFolders: Set<String> = [
            "Library/Application Support/JetBrains/IntelliJIdea2026.3",
            "Library/Caches/JetBrains/IntelliJIdea2026.3",
            "Library/Logs/JetBrains/IntelliJIdea2026.3"
        ]

        let idea = AppLeftovers.candidates(bundleID: "com.jetbrains.intellij", name: "IntelliJ IDEA",
                                           home: root, otherBundleIDs: ["com.jetbrains.pycharm"])
        #expect(relative(idea, in: root) == ideaFolders.union(["Library/Preferences/com.jetbrains.intellij.plist"]))
        #expect(idea.allSatisfy { !$0.isSharedWithAnotherApp })
        #expect(idea.first { $0.url.path.contains("/Logs/") }?.category == "Logs")

        let pycharm = AppLeftovers.candidates(bundleID: "com.jetbrains.pycharm", name: "PyCharm", home: root, otherBundleIDs: [])
        #expect(relative(pycharm, in: root) == ["Library/Application Support/JetBrains/PyCharm2026.1"])

        // With the separate Community edition installed too, the folders start unticked.
        let beside = AppLeftovers.candidates(bundleID: "com.jetbrains.intellij", name: "IntelliJ IDEA",
                                             home: root, otherBundleIDs: ["com.jetbrains.intellij.ce"])
        #expect(relative(beside.filter(\.isSharedWithAnotherApp), in: root) == ideaFolders)
    }
}

// MARK: - The Applications list

@Suite("Functional audit: applications list")
@MainActor
struct FunctionalAuditApplicationsTests {
    @Test func filesSharedWithAnotherAppStartUnticked() async throws {
        let app = details("/fixture/Firefox.app", id: "org.mozilla.firefox", name: "Firefox")
        let own = ApplicationRelatedFile(id: "/fixture/prefs.plist", path: "/fixture/prefs.plist", sizeBytes: 10, category: "Preferences")
        let shared = ApplicationRelatedFile(id: "/fixture/Firefox", path: "/fixture/Firefox", sizeBytes: 20,
                                            category: "Application Support", isSharedWithAnotherApp: true)
        let manager = AuditAppManager(apps: [app])
        manager.files[app.id] = [shared, own]
        let model = AppsViewModel(engine: manager, catalog: FakeAppCatalog())

        try await scanned(model)

        #expect(model.relatedFiles.count == 2)
        #expect(model.selectedRelatedFileIDs == [own.id])
        #expect(model.selectedAppSharesFiles && !model.selectedAppHasAnotherCopy)
    }

    @Test func appsOneFolderDownAreListed() async throws {
        let fixture = try Fixture()
        try makeApp(fixture, "Applications/Top.app", id: "com.fixture.audit.top", name: "Top")
        try makeApp(fixture, "Applications/Suite/Nested.app", id: "com.fixture.audit.nested", name: "Nested")
        try makeApp(fixture, "Applications/Suite/Deeper/TooDeep.app", id: "com.fixture.audit.deep", name: "TooDeep")

        let folder = fixture.url("Applications").path
        // Listed twice, the way "/Applications" and "/Applications/Utilities" overlap.
        let engine = AppUninstallerEngine(home: fixture.home, appDirectories: [folder, folder])
        let apps = await engine.scanApplications()

        #expect(Set(apps.map(\.name)) == ["Top", "Nested"])
        #expect(apps.count == 2)
        #expect(apps.first { $0.name == "Nested" }?.path == "\(folder)/Suite/Nested.app")
    }

    @Test func aCopyRegisteredElsewhereLeavesTheFilesUnticked() async throws {
        let fixture = try Fixture()
        let own = try fixture.dir("Applications/Fixture.app")
        let elsewhere = try fixture.dir("Downloads/Fixture.app")
        let trashed = try fixture.dir(".Trash/Fixture.app")
        let app = details(own.path)
        let file = ApplicationRelatedFile(id: "/fixture/prefs.plist", path: "/fixture/prefs.plist", sizeBytes: 10, category: "Preferences")

        func scannedModel(registered: [URL]) async throws -> AppsViewModel {
            let manager = AuditAppManager(apps: [app])
            manager.files[app.id] = [file]
            let viewModel = AppsViewModel(engine: manager, catalog: FakeAppCatalog(registered: [app.bundleIdentifier: registered]))
            try await scanned(viewModel)
            return viewModel
        }

        // Itself and a copy in the Trash are not another copy. (The catalog only lists copies
        // that are still on disk, so a deleted one never reaches the view model.)
        let alone = try await scannedModel(registered: [own, trashed])
        #expect(alone.selectedRelatedFileIDs == [file.id])
        #expect(!alone.selectedAppHasAnotherCopy)

        let twice = try await scannedModel(registered: [own, elsewhere])
        #expect(twice.relatedFiles == [file])
        #expect(twice.selectedRelatedFileIDs.isEmpty)
        #expect(twice.selectedAppHasAnotherCopy)
    }

    @Test func largeMeansADecimalGigabyte() async throws {
        let big = details("/fixture/Big.app", id: "com.fixture.audit.big", name: "Big", size: 1_050_000_000)
        let small = details("/fixture/Small.app", id: "com.fixture.audit.small", name: "Small", size: 999_000_000)
        let model = AppsViewModel(engine: AuditAppManager(apps: [big, small]), catalog: FakeAppCatalog())
        try await scanned(model)

        model.filter = .large

        #expect(model.filteredApplications.map(\.id) == [big.id])
    }

    @Test func daysAreCalendarDays() {
        let startOfToday = Calendar.current.startOfDay(for: Date())
        // A minute before midnight was yesterday, however few hours ago that is.
        #expect(details("/fixture/A.app", lastUsed: startOfToday.addingTimeInterval(-60)).lastUsedText == "Yesterday")
        #expect(details("/fixture/B.app", lastUsed: startOfToday).lastUsedText == "Today")
        #expect(ApplicationDetails.calendarDays(since: startOfToday.addingTimeInterval(-60), now: startOfToday.addingTimeInterval(60)) == 1)
    }

    @Test func anAppWithNoRecordOfBeingOpenedIsNotShownAsOpened() async throws {
        let fixture = try Fixture()
        let bundle = try makeApp(fixture, "Applications/Fresh.app", id: "com.fixture.audit.fresh", name: "Fresh")

        // The scan records when the app arrived. (Whether it was ever opened comes from
        // Spotlight, which reports nothing for an unopened app in an indexed folder but makes
        // up a date for folders outside its index, like this fixture's: not asserted here.)
        _ = bundle
        let apps = await AppUninstallerEngine(home: fixture.home, appDirectories: [fixture.url("Applications").path]).scanApplications()
        let scanned = try #require(apps.first)
        #expect(scanned.addedDate != nil)

        var fresh = details("/fixture/Fresh.app")
        fresh.addedDate = Date()
        #expect(fresh.lastUsedDate == nil)
        #expect(fresh.openedText == "Not opened yet")
        #expect(!fresh.isUnused, "just added, so not unused yet")

        var longHere = details("/fixture/Old.app")
        longHere.addedDate = Date().addingTimeInterval(-90 * 86_400)
        #expect(longHere.isUnused && longHere.unusedText == "Not opened yet")

        var newcomer = details("/fixture/New.app")
        newcomer.addedDate = Date().addingTimeInterval(-10 * 86_400)
        #expect(!newcomer.isUnused)
        #expect(!details("/fixture/Unknown.app").isUnused, "no dates at all: nothing to go by")

        // An app that has been opened goes by that date, whenever it was added.
        var opened = details("/fixture/Used.app", lastUsed: Date().addingTimeInterval(-3 * 86_400))
        opened.addedDate = Date().addingTimeInterval(-400 * 86_400)
        #expect(!opened.isUnused && opened.openedText == "Opened 3 days ago")
    }
}

// MARK: - Refusing an uninstall

@Suite("Functional audit: uninstall refusals")
@MainActor
struct FunctionalAuditUninstallTests {
    private func refusal(_ body: () async throws -> Void) async -> UninstallError? {
        do {
            try await body()
            return nil
        } catch {
            return error as? UninstallError
        }
    }

    @Test func somethingStillRunningFromTheBundleStopsTheMove() async throws {
        let fixture = try Fixture()
        let bundle = try makeApp(fixture, "Applications/Fixture.app", id: "com.fixture.audit.running", name: "Fixture")
        let leftover = try fixture.file("Library/Caches/com.fixture.audit.running/cache")
        let actions = RecordingFileActions()
        let processes = FakeProcessInspector(ProcessSnapshot(commandLines: ["\(bundle.path)/Contents/Library/helper --serve"]))
        let engine = AppUninstallerEngine(home: fixture.home, appDirectories: [fixture.url("Applications").path],
                                          processes: processes, fileActions: actions)
        let app = details(bundle.path, id: "com.fixture.audit.running")
        let files = [ApplicationRelatedFile(id: leftover.path, path: leftover.path, sizeBytes: 1, category: "Caches")]

        let error = await refusal { _ = try await engine.uninstall(app: app, removing: files) }
        guard case .stillRunningInBackground(let name)? = error else {
            Issue.record("Expected a refusal while a helper runs, got \(String(describing: error))")
            return
        }
        #expect(name == "Fixture")
        #expect(error?.localizedDescription.contains("Fixture") == true)
        #expect(error?.localizedDescription.contains("running in the background") == true)
        #expect(actions.moved.isEmpty)

        // Without a readable process list nothing is known to be safe, so nothing moves either.
        processes.set(ProcessSnapshot(executableListAvailable: false, commandLinesAvailable: false))
        let unknown = await refusal { _ = try await engine.uninstall(app: app, removing: files) }
        guard case .runningCheckFailed? = unknown else {
            Issue.record("Expected a refusal without a process list, got \(String(describing: unknown))")
            return
        }
        #expect(unknown?.localizedDescription.contains("couldn't check whether Fixture is still running") == true)
        #expect(actions.moved.isEmpty)

        // Once it has gone, the app goes first and its files after it.
        processes.set(.empty)
        let result = try await engine.uninstall(app: app, removing: files)
        #expect(actions.moved == [bundle.path, leftover.path])
        #expect(result.filesRemoved == 2)
    }

    @Test func onlyProgramsStartedInsideTheBundleCount() {
        let bundle = "/Applications/Foo.app"
        func running(_ lines: [String], apps: [String: Set<String>] = [:]) -> Bool {
            AppUninstallerEngine.hasProcess(inside: bundle, in: ProcessSnapshot(commandLines: lines, runningAppPaths: apps))
        }
        #expect(running(["/Applications/Foo.app/Contents/MacOS/Foo"]))
        #expect(running(["/Applications/Foo.app/Contents/Resources/daemon --system"]))
        #expect(running([], apps: ["com.foo.helper": ["/Applications/Foo.app/Contents/Library/LoginItems/Helper.app"]]))
        #expect(!running([
            "/Applications/Foo.app.old/Contents/MacOS/Foo",
            "/Applications/Foo Helper.app/Contents/MacOS/Helper",
            "/usr/bin/vim /Applications/Foo.app/Contents/Info.plist"
        ], apps: ["com.bar": ["/Applications/Bar.app"]]))
        // Extensions are started and ended by macOS itself, with or without the app open.
        #expect(!running(["/Applications/Foo.app/Contents/PlugIns/Widget.appex/Contents/MacOS/Widget"],
                         apps: ["com.foo.widget": ["/Applications/Foo.app/Contents/PlugIns/Widget.appex"]]))
    }

    @Test func aBundleThisAccountCannotChangeIsLeftAlone() async throws {
        let fixture = try Fixture()
        let bundle = try makeApp(fixture, "Applications/Locked.app", id: "com.fixture.audit.locked", name: "Locked")
        let actions = RecordingFileActions()
        let engine = AppUninstallerEngine(home: fixture.home, appDirectories: [fixture.url("Applications").path],
                                          processes: FakeProcessInspector(), fileActions: actions)
        let app = details(bundle.path, id: "com.fixture.audit.locked", name: "Locked")
        #expect(engine.canMoveToTrash(app))

        // Read-only to this account, as an app installed for all users is.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: bundle.path)
        #expect(!engine.canMoveToTrash(app))
        let error = await refusal { _ = try await engine.uninstall(app: app, removing: []) }
        guard case .needsAdministrator(let name)? = error else {
            Issue.record("Expected a refusal for a bundle that can't be moved, got \(String(describing: error))")
            return
        }
        #expect(name == "Locked")
        #expect(actions.moved.isEmpty)

        // A bundle that has gone is for the move itself to report.
        #expect(engine.canMoveToTrash(details(fixture.url("Applications/Gone.app").path)))
    }

    @Test func anAppThatCannotBeMovedIsNotQuitFirst() async throws {
        let app = details("/fixture/Shared.app", name: "Shared")
        let manager = AuditAppManager(apps: [app])
        manager.files[app.id] = [ApplicationRelatedFile(id: "/fixture/prefs.plist", path: "/fixture/prefs.plist", sizeBytes: 10, category: "Preferences")]
        manager.running = true
        manager.movable = false
        let model = AppsViewModel(engine: manager, catalog: FakeAppCatalog())
        try await scanned(model)

        model.requestUninstall()
        #expect(!model.isConfirming, "there is nothing to confirm")
        #expect(model.errorMessage?.contains("administrator") == true)

        // It can also stop being movable while the confirmation is open.
        manager.movable = true
        model.requestUninstall()
        #expect(model.isConfirming)
        manager.movable = false
        model.confirmUninstall()
        try await Task.sleep(for: .milliseconds(50))
        try await waitFor { !model.isUninstalling }

        #expect(manager.quitCalls == 0)
        #expect(manager.uninstallCalls == 0)
        #expect(model.applications.map(\.id) == [app.id])
        #expect(model.errorMessage?.contains("Shared") == true)
        #expect(model.errorMessage?.contains("Finder") == true)
    }
}

// MARK: - Login Items

@Suite("Functional audit: login items")
@MainActor
struct FunctionalAuditLoginItemsTests {
    @discardableResult
    private func agent(_ fixture: Fixture, _ label: String) throws -> URL {
        let folder = try fixture.dir("Library/LaunchAgents")
        let url = folder.appendingPathComponent("\(label).plist")
        let info: NSDictionary = ["Label": label, "Program": "/usr/local/bin/\(label)", "RunAtLoad": true]
        #expect(info.write(to: url, atomically: true))
        return url
    }

    /// The real control with scripted tools: launchd has no job for the `missing` labels and
    /// answers `status` when asked about them; every other command succeeds with no output.
    /// Nothing reaches the real launchctl or osascript.
    private func scriptedControl(missing: Set<String>, status: Int32 = 113) -> (LiveStartupControl, FakeCommandRunner) {
        let runner = FakeCommandRunner { command in
            if command.arguments.first == "print", let target = command.arguments.last,
               missing.contains(where: { target.hasSuffix("/\($0)") }) {
                return CommandOutput(status: status, stdout: "", stderr: "Could not find service")
            }
            return CommandOutput(status: 0, stdout: "", stderr: "")
        }
        var control = LiveStartupControl()
        control.runner = runner
        return (control, runner)
    }

    private func verbs(_ runner: FakeCommandRunner) -> [String] {
        runner.calls.filter { $0.executable.path == "/bin/launchctl" }.compactMap(\.arguments.first)
    }

    @Test func anEnabledAgentMacOSIsNotLoadingShowsAsOff() async throws {
        let fixture = try Fixture()
        try agent(fixture, "com.example.loaded")
        try agent(fixture, "com.example.blocked")
        let (control, runner) = scriptedControl(missing: ["com.example.blocked"])
        let model = LoginItemsViewModel(control: control, home: fixture.home)

        model.scan()
        try await waitFor { model.hasScanned }

        let loaded = try #require(model.agents.first { $0.label == "com.example.loaded" })
        let blocked = try #require(model.agents.first { $0.label == "com.example.blocked" })
        #expect(loaded.isOn && !loaded.isBlocked)
        #expect(!blocked.isOn && blocked.isBlocked)
        #expect(model.onCount == 1, "an item macOS isn't loading doesn't start on its own")
        #expect(LoginItem.blockedNote.contains("System Settings › General › Login Items"))
        // Reading the list changes nothing.
        #expect(Set(verbs(runner)) == ["print-disabled", "print"])
    }

    @Test func launchctlNotAnsweringLeavesTheItemOn() async throws {
        let fixture = try Fixture()
        try agent(fixture, "com.example.sync")
        let (control, _) = scriptedControl(missing: ["com.example.sync"], status: 1)
        let model = LoginItemsViewModel(control: control, home: fixture.home)

        model.scan()
        try await waitFor { model.hasScanned }

        let item = try #require(model.agents.first)
        #expect(item.isOn && !item.isBlocked)
    }

    @Test func switchingOnAnItemMacOSWillNotLoadIsReported() async throws {
        let fixture = try Fixture()
        let plist = try agent(fixture, "com.example.blocked")
        let item = LoginItem(title: "Blocked", path: plist.path, kind: .userAgent, label: "com.example.blocked", isOn: false)

        let (blocking, blockedRunner) = scriptedControl(missing: ["com.example.blocked"])
        await #expect(throws: StartupControlError.notLoading) { try await blocking.set(item, on: true) }
        #expect(Array(verbs(blockedRunner).prefix(2)) == ["enable", "bootstrap"])
        #expect(verbs(blockedRunner).contains("print"))

        // One that does load is simply on, and switching off asks nothing afterwards.
        let (working, workingRunner) = scriptedControl(missing: [])
        try await working.set(item, on: true)
        try await working.set(item, on: false)
        #expect(verbs(workingRunner) == ["enable", "bootstrap", "print", "disable", "bootout"])
    }

    @Test func aRefusedOnSwitchMovesBackAndPointsToSystemSettings() async throws {
        let fixture = try Fixture()
        try agent(fixture, "com.example.blocked")
        let (control, _) = scriptedControl(missing: ["com.example.blocked"])
        let model = LoginItemsViewModel(control: control, home: fixture.home)
        model.scan()
        try await waitFor { model.hasScanned }
        let blocked = try #require(model.agents.first)
        try #require(!blocked.isOn)

        model.set(blocked, on: true)
        try await waitFor { model.busyIDs.isEmpty }

        let after = try #require(model.agents.first)
        #expect(!after.isOn && after.isBlocked)
        #expect(model.onCount == 0)
        #expect(model.message?.contains("System Settings › General › Login Items") == true)
    }

    @Test func aTurnedOffAppOnADiskThatIsNotConnectedIsRemembered() async throws {
        let fixture = try Fixture()
        let present = try fixture.dir("Applications/Present.app").path
        let deleted = fixture.url("Applications/Deleted.app").path
        let away = "/Volumes/CachePopAudit-\(UUID().uuidString)/Away.app"

        let listing = await LiveLoginItemsListing(home: fixture.home).apps([], remembering: [present, deleted, away])

        #expect(listing.remembered == [present, away])
        #expect(listing.items.map(\.path) == [present, away])
        #expect(listing.items.allSatisfy { !$0.isOn })

        #expect(!LiveLoginItemsListing.isOnMissingVolume("/Applications/Deleted.app"))
        #expect(!LiveLoginItemsListing.isOnMissingVolume("/Volumes"))
        // Deleted from a disk that is connected: really gone.
        if let mounted = (try? FileManager.default.contentsOfDirectory(atPath: "/Volumes"))?.first {
            #expect(!LiveLoginItemsListing.isOnMissingVolume("/Volumes/\(mounted)/Deleted-\(UUID().uuidString).app"))
        }
    }
}
