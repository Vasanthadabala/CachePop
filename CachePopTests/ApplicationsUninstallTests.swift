import Foundation
import Testing
@testable import CachePop

// MARK: - Fakes and fixtures

/// Scripted apps and Library files. A search waits while its app is `held`, an uninstall while
/// `holdUninstall` is set, and an uninstall reports the app and each file as moved to the Trash.
@MainActor
private final class ScriptedAppManager: ApplicationManaging {
    var apps: [ApplicationDetails]
    var files: [String: [ApplicationRelatedFile]] = [:]
    var held: Set<String> = []
    var holdUninstall = false
    private(set) var searches: [String] = []
    private(set) var removed: [(app: String, files: [String])] = []

    init(apps: [ApplicationDetails]) { self.apps = apps }

    func scanApplications(onProgress: @escaping @MainActor @Sendable (Double) -> Void) async -> [ApplicationDetails] {
        onProgress(1)
        return apps
    }
    func findRelatedFiles(for app: ApplicationDetails, installedBundleIDs: Set<String>?, priority: TaskPriority) async -> [ApplicationRelatedFile] {
        searches.append(app.id)
        while held.contains(app.id) {
            do { try await Task.sleep(for: .milliseconds(5)) } catch { return [] }
        }
        return files[app.id] ?? []
    }
    func isRunning(_ app: ApplicationDetails) -> Bool { false }
    func quitIfRunning(_ app: ApplicationDetails) async -> Bool { true }
    func uninstall(app: ApplicationDetails, removing relatedFiles: [ApplicationRelatedFile]) async throws -> UninstallResult {
        while holdUninstall { try? await Task.sleep(for: .milliseconds(5)) }
        removed.append((app.id, relatedFiles.map(\.id)))
        let trashed = ([app.path] + relatedFiles.map(\.path)).map { path in
            TrashedItem(original: URL(fileURLWithPath: path),
                        trashed: URL(fileURLWithPath: "/fixture-trash").appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent))
        }
        return UninstallResult(app: app, bytesFreed: 0, filesRemoved: 1 + relatedFiles.count, failedPaths: [], trashed: trashed)
    }
}

/// Copies macOS knows of, which can change between calls, as they do once one is trashed.
private final class ChangingCatalog: AppCataloging, @unchecked Sendable {
    private let lock = NSLock()
    private var copies: [String: [URL]]

    init(_ copies: [String: [URL]]) { self.copies = copies }

    func set(_ copies: [String: [URL]]) { lock.withLock { self.copies = copies } }
    func installedBundleIDs() -> Set<String> { [] }
    func isKnown(bundleID: String) -> Bool { false }
    func applicationURLs(bundleID: String) -> [URL] { lock.withLock { copies[bundleID] ?? [] } }
}

/// Puts back everything it's given, except files at `failing` paths, and records the request.
private final class RecordingRestorer: TrashRestoring, @unchecked Sendable {
    private let lock = NSLock()
    private var requested: [TrashedItem] = []
    private var failingPaths: Set<String> = []

    var received: [TrashedItem] { lock.withLock { requested } }
    func fail(_ paths: Set<String>) { lock.withLock { failingPaths = paths } }

    func restore(_ items: [TrashedItem]) async -> RestoreOutcome {
        lock.withLock {
            requested += items
            var outcome = RestoreOutcome()
            for item in items {
                if failingPaths.contains(item.original.path) {
                    outcome.failures.append("\(item.original.lastPathComponent) is no longer in the Trash.")
                } else {
                    outcome.restored.append(item)
                }
            }
            return outcome
        }
    }
}

/// Records what would go to the Trash and moves nothing. Paths in `refused` fail as macOS
/// refuses an app it protects.
@MainActor
private final class MoveRecorder: FileActionPerforming {
    var refused: Set<String> = []
    private(set) var moved: [String] = []

    func moveToTrash(paths: [String], reviewed: [String: FileReviewIdentity]) async -> FileActionResult {
        var errors: [FileActionError] = []
        var trashed: [TrashedItem] = []
        for path in paths {
            if refused.contains(path) {
                errors.append(.permissionDenied(path))
                continue
            }
            moved.append(path)
            trashed.append(TrashedItem(original: URL(fileURLWithPath: path),
                                       trashed: URL(fileURLWithPath: "/fixture-trash").appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent)))
        }
        return FileActionResult(bytesFreed: 0, itemsRemoved: trashed.count, errors: errors, trashed: trashed)
    }
}

@MainActor
private final class MemorySettingsStore: SettingsStoring {
    var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func string(forKey key: String) -> String? { values[key] as? String }
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}

/// Registers, but macOS waits for the user to allow it in System Settings.
@MainActor
private final class ApprovalLoginController: AppLoginControlling {
    var status: AppLoginStatus = .disabled
    func setEnabled(_ enabled: Bool) throws { status = enabled ? .needsApproval : .disabled }
}

private func app(_ path: String, id: String, name: String, size: Int64 = 42) -> ApplicationDetails {
    ApplicationDetails(id: path, name: name, path: path, bundleIdentifier: id, version: "1",
                       sizeBytes: size, lastUsedDate: nil)
}

private func libraryFile(_ path: String, category: String = "Caches") -> ApplicationRelatedFile {
    ApplicationRelatedFile(id: path, path: path, sizeBytes: 10, category: category)
}

/// A minimal app bundle inside the fixture.
@discardableResult
private func makeBundle(_ fixture: Fixture, _ relative: String, id: String, name: String) throws -> URL {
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

/// Scans and waits until the first app's Library files are on screen and every app is measured.
@MainActor
private func scanned(_ model: AppsViewModel) async throws {
    model.scan()
    try await waitFor {
        model.hasScanned && !model.isScanning && !model.isLoadingRelatedFiles && !model.isMeasuringLibraries
    }
}

// MARK: - Leaving and coming back

@Suite("Applications: uninstall follow-up")
@MainActor
struct ApplicationsUninstallTests {
    /// Three apps; the second one's Library search waits until released.
    private func heldModel() async throws -> (AppsViewModel, ScriptedAppManager, [ApplicationDetails]) {
        let apps = [
            app("/fixture/A.app", id: "com.fixture.follow.a", name: "A", size: 900),
            app("/fixture/B.app", id: "com.fixture.follow.b", name: "B", size: 100),
            app("/fixture/C.app", id: "com.fixture.follow.c", name: "C", size: 50)
        ]
        let manager = ScriptedAppManager(apps: apps)
        for item in apps { manager.files[item.id] = [libraryFile("\(item.path)-cache")] }
        manager.held = [apps[1].id]
        let model = AppsViewModel(engine: manager, catalog: FakeAppCatalog(), restorer: RecordingRestorer())
        model.scan()
        try await waitFor { model.hasScanned && model.selectedAppID == apps[0].id && model.canRequestUninstall }
        return (model, manager, apps)
    }

    @Test func comingBackDuringAnUninstallKeepsThePageAndMeasuresTheRest() async throws {
        let (model, manager, apps) = try await heldModel()
        manager.holdUninstall = true
        model.requestUninstall()
        model.confirmUninstall()
        #expect(model.isUninstalling)

        // Away to another section and straight back while the app is still being removed.
        model.resetForNavigation()
        model.cancelPendingReset()
        manager.held = []
        manager.holdUninstall = false
        try await waitFor { !model.isUninstalling && !model.isMeasuringLibraries && !model.isLoadingRelatedFiles }

        #expect(model.hasScanned)
        #expect(model.applications.map(\.id) == [apps[1].id, apps[2].id])
        #expect(model.lastUninstallResult?.app.id == apps[0].id)
        #expect(model.selectedAppID == apps[1].id)
        // C was never selected: only the measuring that leaving stopped could size it.
        #expect(model.applications.first { $0.id == apps[2].id }?.librarySizeBytes == 10)
    }

    @Test func leavingDuringAnUninstallClearsThePageOnceItEnds() async throws {
        let (model, manager, _) = try await heldModel()
        manager.holdUninstall = true
        model.requestUninstall()
        model.confirmUninstall()

        model.resetForNavigation()
        #expect(model.hasScanned, "kept until the uninstall ends")
        manager.held = []
        manager.holdUninstall = false
        try await waitFor { !model.isUninstalling }

        #expect(!model.hasScanned && model.applications.isEmpty)
        #expect(model.lastUninstallResult == nil)
    }

    // MARK: Never Clean

    @Test func neverCleanFilesAreListedButNeverTickedOrMoved() async throws {
        let fixture = try Fixture()
        let caches = try fixture.dir("Library/Caches/com.fixture.follow.kept")
        let support = try fixture.dir("Library/Application Support/com.fixture.follow.kept")
        let inside = try fixture.dir("Library/Application Support/com.fixture.follow.kept/Projects")
        let prefs = try fixture.file("Library/Preferences/com.fixture.follow.kept.plist")
        let kept = app("/fixture/Kept.app", id: "com.fixture.follow.kept", name: "Kept")
        let manager = ScriptedAppManager(apps: [kept])
        manager.files[kept.id] = [
            libraryFile(caches.path), libraryFile(support.path, category: "Application Support"),
            libraryFile(prefs.path, category: "Preferences")
        ]
        var listed = [caches, inside]
        let model = AppsViewModel(engine: manager, catalog: FakeAppCatalog(), restorer: RecordingRestorer())
        model.neverCleanFolders = { listed }

        try await scanned(model)

        // One is listed, the other holds a listed folder: shown, never ticked.
        #expect(model.relatedFiles.count == 3)
        #expect(model.neverCleanFileIDs == [caches.path, support.path])
        #expect(model.selectedRelatedFileIDs == [prefs.path])
        model.toggleRelatedFile(libraryFile(caches.path))
        #expect(model.selectedRelatedFileIDs == [prefs.path])
        model.toggleAllRelatedFiles()
        #expect(model.selectedRelatedFileIDs.isEmpty)
        model.toggleAllRelatedFiles()
        #expect(model.selectedRelatedFileIDs == [prefs.path] && model.allRelatedFilesSelected)

        // Added to the list while the confirmation is open: still kept.
        model.requestUninstall()
        #expect(model.pendingUninstall?.files.map(\.id) == [prefs.path])
        listed.append(prefs)
        model.confirmUninstall()
        try await waitFor { !model.isUninstalling }
        #expect(manager.removed.map(\.app) == [kept.id])
        #expect(manager.removed.first?.files == [])
    }

    // MARK: Another copy

    @Test func afterAnUninstallTheOtherCopyStandsAlone() async throws {
        let release = app("/fixture/Xcode.app", id: "com.fixture.follow.xcode", name: "Xcode", size: 900)
        let beta = app("/fixture/Xcode-beta.app", id: "com.fixture.follow.xcode", name: "Xcode-beta", size: 100)
        let shared = libraryFile("/fixture/com.fixture.follow.xcode.plist", category: "Preferences")
        let manager = ScriptedAppManager(apps: [release, beta])
        manager.files[release.id] = [shared]
        manager.files[beta.id] = [shared]
        let catalog = ChangingCatalog([release.bundleIdentifier: [URL(fileURLWithPath: release.path), URL(fileURLWithPath: beta.path)]])
        let model = AppsViewModel(engine: manager, catalog: catalog, restorer: RecordingRestorer())
        try await scanned(model)
        #expect(model.selectedAppID == release.id)
        #expect(model.selectedAppHasAnotherCopy && model.selectedRelatedFileIDs.isEmpty)

        model.selectedAppID = beta.id
        try await waitFor { model.canRequestUninstall }
        model.requestUninstall()
        // What macOS knows once the beta is in the Trash.
        catalog.set([release.bundleIdentifier: [URL(fileURLWithPath: release.path)]])
        let searchesBefore = manager.searches.filter { $0 == release.id }.count
        model.confirmUninstall()
        try await waitFor { !model.isUninstalling && !model.isLoadingRelatedFiles }

        #expect(model.selectedAppID == release.id)
        #expect(!model.selectedAppHasAnotherCopy)
        #expect(model.selectedRelatedFileIDs == [shared.id])
        #expect(manager.searches.filter { $0 == release.id }.count == searchesBefore + 1, "its files are looked for again")
    }

    // MARK: Put Back

    @Test func putBackListsTheAppAgain() async throws {
        let back = app("/fixture/Back.app", id: "com.fixture.follow.back", name: "Back", size: 900)
        let other = app("/fixture/Other.app", id: "com.fixture.follow.other", name: "Other", size: 100)
        let cache = libraryFile("/fixture/com.fixture.follow.back")
        let manager = ScriptedAppManager(apps: [back, other])
        manager.files[back.id] = [cache]
        let restorer = RecordingRestorer()
        let model = AppsViewModel(engine: manager, catalog: FakeAppCatalog(), restorer: restorer)
        try await scanned(model)
        #expect(!model.canPutBack)

        model.requestUninstall()
        model.confirmUninstall()
        try await waitFor { !model.isUninstalling }
        #expect(model.applications.map(\.id) == [other.id])
        #expect(model.canPutBack)

        model.putBack()
        try await waitFor { !model.isPuttingBack && !model.isLoadingRelatedFiles }

        #expect(restorer.received.map(\.original.path) == [back.path, cache.path])
        #expect(Set(model.applications.map(\.id)) == [back.id, other.id])
        #expect(model.selectedAppID == back.id)
        #expect(model.relatedFiles.map(\.id) == [cache.id])
        #expect(model.lastUninstallResult == nil && !model.canPutBack)
        #expect(model.putBackMessage?.contains("Back") == true)
        #expect(model.errorMessage == nil)
    }

    @Test func aPartialPutBackSaysWhatStayed() async throws {
        let back = app("/fixture/Half.app", id: "com.fixture.follow.half", name: "Half")
        let cache = libraryFile("/fixture/com.fixture.follow.half")
        let manager = ScriptedAppManager(apps: [back])
        manager.files[back.id] = [cache]
        let restorer = RecordingRestorer()
        restorer.fail([cache.path])
        let model = AppsViewModel(engine: manager, catalog: FakeAppCatalog(), restorer: restorer)
        try await scanned(model)
        model.requestUninstall()
        model.confirmUninstall()
        try await waitFor { !model.isUninstalling }

        model.putBack()
        try await waitFor { !model.isPuttingBack && !model.isLoadingRelatedFiles }

        #expect(model.applications.map(\.id) == [back.id], "the app itself came back")
        #expect(model.putBackMessage == nil)
        #expect(model.errorMessage?.contains("Put back 1 of 2") == true)
    }
}

// MARK: - The engine

@Suite("Applications: what the uninstaller refuses and remembers")
@MainActor
struct ApplicationsUninstallEngineTests {
    @Test func aLinkToAnAppIsLeftAlone() async throws {
        let fixture = try Fixture()
        let real = try makeBundle(fixture, "Elsewhere/Linked.app", id: "com.fixture.follow.linked", name: "Linked")
        try fixture.symlink("Applications/Linked.app", to: real)
        let leftover = try fixture.file("Library/Caches/com.fixture.follow.linked/cache")
        let actions = MoveRecorder()
        let engine = AppUninstallerEngine(home: fixture.home, appDirectories: [fixture.url("Applications").path],
                                          processes: FakeProcessInspector(), fileActions: actions)
        let link = app(fixture.url("Applications/Linked.app").path, id: "com.fixture.follow.linked", name: "Linked")

        guard case .isLink(let name, let target)? = engine.moveRefusal(for: link) else {
            Issue.record("Expected a link to be refused, got \(String(describing: engine.moveRefusal(for: link)))")
            return
        }
        #expect(name == "Linked")
        #expect(canonical(URL(fileURLWithPath: target)) == canonical(real))

        do {
            _ = try await engine.uninstall(app: link, removing: [libraryFile(leftover.path)])
            Issue.record("A link must not be uninstalled")
        } catch {
            #expect(error.localizedDescription.contains("only a link"))
        }
        #expect(actions.moved.isEmpty)

        // The app it points to is an ordinary app.
        #expect(engine.moveRefusal(for: app(real.path, id: "com.fixture.follow.linked", name: "Linked")) == nil)
    }

    @Test func anAppMacOSProtectsPointsToAppManagement() async throws {
        let fixture = try Fixture()
        let bundle = try makeBundle(fixture, "Applications/Guarded.app", id: "com.fixture.follow.guarded", name: "Guarded")
        let leftover = try fixture.file("Library/Caches/com.fixture.follow.guarded/cache")
        let actions = MoveRecorder()
        actions.refused = [bundle.path]
        let engine = AppUninstallerEngine(home: fixture.home, appDirectories: [fixture.url("Applications").path],
                                          processes: FakeProcessInspector(), fileActions: actions)
        let guarded = app(bundle.path, id: "com.fixture.follow.guarded", name: "Guarded")
        let files = [libraryFile(leftover.path)]

        do {
            _ = try await engine.uninstall(app: guarded, removing: files)
            Issue.record("A refused move must be reported")
        } catch {
            guard case .appNotMoved(_, let detail)? = error as? UninstallError else {
                Issue.record("Expected the app not to move, got \(error)")
                return
            }
            #expect(detail.contains("App Management"))
        }
        #expect(actions.moved.isEmpty, "its files stay while the app does")

        // Allowed, the app and its files are remembered where they went, for Put Back.
        actions.refused = []
        let result = try await engine.uninstall(app: guarded, removing: files)
        #expect(result.trashed.map(\.original.path) == [bundle.path, leftover.path])
    }
}

// MARK: - Settings

@Suite("Settings: open at login")
@MainActor
struct OpenAtLoginApprovalTests {
    @Test func approvingInSystemSettingsClearsTheAdvice() {
        let login = ApprovalLoginController()
        let settings = AppSettings(store: MemorySettingsStore(), loginItem: login, canChangeLoginItem: true)

        settings.opensAtLogin = true
        #expect(!settings.opensAtLogin)
        #expect(settings.loginItemError?.contains("System Settings") == true)

        // Back in CachePop before allowing it: the advice stays.
        settings.refreshLoginItem()
        #expect(settings.loginItemError != nil)

        // Allowed in System Settings, then back in CachePop.
        login.status = .enabled
        settings.refreshLoginItem()
        #expect(settings.opensAtLogin)
        #expect(settings.loginItemError == nil)
    }
}
