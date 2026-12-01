import Foundation
import Testing
@testable import CachePop

/// What "Scan My Mac" offers: only things that are safe to remove, with honest sizes, ticked
/// only when nothing of value can be lost.
@Suite("Functional audit: Clean Up scanners")
struct FunctionalAuditScannerTests {
    private let iOS16 = "com.apple.CoreSimulator.SimRuntime.iOS-16-0"
    private let iOS26 = "com.apple.CoreSimulator.SimRuntime.iOS-26-0"
    private let watchOS27 = "com.apple.CoreSimulator.SimRuntime.watchOS-27-0"

    // MARK: Simulators and runtimes

    @Test func anUnavailableSimulatorIsTickedOnlyWhenItsRuntimeIsGone() async throws {
        let fixture = try Fixture()
        let runner = simctl(
            devices: [
                FakeDevice(udid: "GONE", name: "iPhone 8", runtime: iOS16, available: false),
                FakeDevice(udid: "WAITING", name: "iPhone 15", runtime: iOS26, available: false)
            ],
            // iOS 26 is still downloaded, it just can't be used right now.
            runtimes: [runtime("RT-26", iOS26, state: "Unusable")]
        )

        let group = await SimulatorScanner.scan(await fixture.context(fixture.environment(runner: runner)))

        let gone = try #require(group.item("simulators.unavailable.GONE"))
        #expect(gone.isRecommended)
        #expect(gone.defaultAction.regeneration == .unusable)

        let waiting = try #require(group.item("simulators.unavailable.WAITING"))
        #expect(!waiting.isRecommended, "its runtime can come back, and its apps and data with it")
        #expect(waiting.defaultAction.regeneration == .permanent)
        #expect(waiting.note != nil)
        #expect(waiting.defaultAction.operation == .command(ToolCommand(executable: FakeSimctl.simctlURL, arguments: ["delete", "WAITING"])))
    }

    @Test func anUnavailableSimulatorStartsUntickedWhenRuntimesCannotBeListed() async throws {
        let fixture = try Fixture()
        let runner = simctl(devices: [FakeDevice(udid: "GONE", name: "iPhone 8", runtime: iOS16, available: false)],
                            runtimes: nil)

        let group = await SimulatorScanner.scan(await fixture.context(fixture.environment(runner: runner)))

        let unknown = try #require(group.item("simulators.unavailable.GONE"))
        #expect(!unknown.isRecommended)
    }

    @Test func noRuntimeLooksUnusedWhenSimulatorsCannotBeListed() async throws {
        let fixture = try Fixture()
        let failing = simctl(devices: nil, runtimes: [runtime("RT-26", iOS26)])

        let group = await SimulatorScanner.scan(await fixture.context(fixture.environment(runner: failing)))

        #expect(!group.items.contains { $0.id.hasPrefix("simulators.runtime.") })
        #expect(group.notes.contains { $0.contains("Couldn't list simulators") })

        // Listed, with no simulator on it, the same runtime is offered.
        let listing = simctl(devices: [], runtimes: [runtime("RT-26", iOS26)])
        let listed = await SimulatorScanner.scan(await fixture.context(fixture.environment(runner: listing)))
        #expect(listed.item("simulators.runtime.RT-26") != nil)
    }

    @Test func aRuntimeListedTwiceIsOneRowCountedOnce() async throws {
        let fixture = try Fixture()
        let download = "/System/Library/AssetsV2/watchOSSimulatorRuntime/3f39.asset/AssetData"
        // What simctl printed on the Mac this was found on: one download, a ready entry and an
        // unusable one.
        let runner = simctl(devices: [], runtimes: [
            runtime("A-UNUSABLE", watchOS27, state: "Unusable", path: download),
            runtime("B-READY", watchOS27, path: download),
            runtime("OTHER", iOS26, path: "/System/Library/AssetsV2/iOSSimulatorRuntime/3e80.asset/AssetData", size: 8_000_000_000)
        ])

        let group = await SimulatorScanner.scan(await fixture.context(fixture.environment(runner: runner)))

        let rows = group.items.filter { $0.id.hasPrefix("simulators.runtime.") }
        #expect(Set(rows.map(\.id)) == ["simulators.runtime.B-READY", "simulators.runtime.OTHER"])
        #expect(rows.reduce(0) { $0 + $1.sizeBytes } == 3_800_000_000 + 8_000_000_000)
    }

    @Test func theReadyCopyOfARuntimeIsKeptWhateverTheOrder() {
        // simctl's list is a dictionary, so its order changes from scan to scan. A scan tests
        // one order by chance: these are both.
        func image(_ id: String, state: String, path: String? = "/runtimes/watchOS") -> SimulatorRuntimeImage {
            SimulatorRuntimeImage(identifier: id, runtimeIdentifier: watchOS27, version: "27.0", build: nil,
                                  sizeBytes: 1, deletable: true, lastUsedAt: nil, path: path, state: state)
        }
        func kept(_ images: [SimulatorRuntimeImage]) -> [String] { SimulatorControl.onePerDownload(images).map(\.identifier) }

        let unusable = image("A", state: "Unusable")
        let ready = image("B", state: "Ready")
        #expect(kept([unusable, ready]) == ["B"])
        #expect(kept([ready, unusable]) == ["B"])
        // Both ready: the same one every time.
        let alsoReady = image("C", state: "Ready")
        #expect(kept([alsoReady, ready]) == ["B"])
        #expect(kept([ready, alsoReady]) == ["B"])
        // Without a path there's no telling whether they're the same download, so both stay.
        #expect(kept([image("D", state: "Ready", path: nil), image("E", state: "Ready", path: nil)]) == ["D", "E"])
    }

    // MARK: Deleted apps

    @Test func aPreferenceOrGroupContainerAloneIsNotALeftover() async throws {
        let fixture = try Fixture()
        // macOS's own printing preferences, and a group another developer's app shares: no app
        // with these names was ever here.
        try fixture.file("Library/Preferences/org.cups.PrintingPrefs.plist", bytes: 2_000)
        try fixture.file("Library/Group Containers/group.com.facebook.family/data", bytes: 50_000)
        // A deleted app: preferences next to its own data.
        try fixture.file("Library/Application Support/com.gone.app/store.db", bytes: 1_500_000)
        try fixture.file("Library/Preferences/com.gone.app.plist", bytes: 2_000)
        // Another one that left only a cache folder and its preferences.
        try fixture.file("Library/Caches/com.cached.app/data", bytes: 10_000)
        try fixture.file("Library/Preferences/com.cached.app.plist", bytes: 2_000)
        for path in ["Library/Preferences/org.cups.PrintingPrefs.plist", "Library/Group Containers/group.com.facebook.family",
                     "Library/Application Support/com.gone.app", "Library/Preferences/com.gone.app.plist",
                     "Library/Caches/com.cached.app", "Library/Preferences/com.cached.app.plist"] {
            fixture.age(path, days: 120)
        }

        let group = await LeftoversScanner.scan(await fixture.context(fixture.environment()))

        let offered = Set(group.items.flatMap(\.defaultAction.operation.paths))
        #expect(offered == [
            canonical(fixture.url("Library/Application Support/com.gone.app")),
            canonical(fixture.url("Library/Preferences/com.gone.app.plist")),
            canonical(fixture.url("Library/Preferences/com.cached.app.plist"))
        ])
    }

    @Test func groupsAnInstalledAppIsSignedForAreOwned() throws {
        // WhatsApp's signature: its own groups, and one named after another company.
        let owned = LeftoversScanner.ownedGroupIdentifiers([
            ["group.net.whatsapp.WhatsApp.shared", "group.com.facebook.family"],
            ["ABCDE12345.com.example.notes.shared"],
            []
        ])

        #expect(owned == ["net.whatsapp.whatsapp.shared", "com.facebook.family", "com.example.notes.shared"])
        // The same form the scanner gives the folder in Group Containers.
        let folder = try #require(LeftoversScanner.appIdentifier("group.com.facebook.family", kind: .groupContainer))
        #expect(owned.contains(folder))
    }

    @Test func somethingThatIsNotASignedAppDeclaresNoGroups() throws {
        let fixture = try Fixture()
        let folder = try fixture.dir("Applications/NotAnApp.app")

        #expect(LeftoversScanner.declaredGroups(ofAppAt: folder).isEmpty)
        #expect(LeftoversScanner.declaredGroups(ofAppAt: fixture.url("Applications/Missing.app")).isEmpty)
    }

    @Test func aSignedAppsGroupsAreReadFromItsSignature() {
        // Comes with every Mac. Only its signature is read; nothing is opened or run.
        let notes = URL(fileURLWithPath: "/System/Applications/Notes.app")
        #expect(LeftoversScanner.declaredGroups(ofAppAt: notes).contains("group.com.apple.notes"))
    }

    // MARK: App caches and developer caches

    @Test func toolFoldersThatNeedACommandAreDeveloperCachesNotAppCaches() async throws {
        let fixture = try Fixture()
        try fixture.file("Library/Caches/com.example.app/cache.db", bytes: 20_000)
        try fixture.file("Library/Caches/pypoetry/virtualenvs/site-py3.13/bin/python", bytes: 30_000)
        try fixture.file("Library/Caches/Cypress/14.0.0/Cypress.app/Contents/MacOS/Cypress", bytes: 30_000)
        try fixture.file("Library/Caches/llama.cpp/qwen3-8b.gguf", bytes: 30_000)
        try fixture.file("Library/Caches/ms-playwright-go/1.52.0/package/cli.js", bytes: 30_000)
        try fixture.file("Library/Caches/org.carthage.CarthageKit/dependencies/Alamofire/HEAD", bytes: 30_000)
        try fixture.file("Library/Caches/colima/caches/image.raw", bytes: 30_000)
        try fixture.file("Library/Caches/lima/download/by-url-sha256/aa/data", bytes: 30_000)
        let context = await fixture.context(fixture.environment())

        let appCaches = try #require(GeneralScanner.scan(context).item("general.appCaches"))
        #expect(appCaches.isRecommended)
        #expect(appCaches.defaultAction.operation.paths == [canonical(fixture.url("Library/Caches/com.example.app"))])

        let developer = await DeveloperCacheScanner.scan(context)
        let tools = ["dev.poetry", "dev.cypress", "dev.llamaCpp", "dev.playwrightGo", "dev.carthage", "dev.colima", "dev.lima"]
        #expect(Set(developer.items.map(\.id)) == Set(tools))
        #expect(developer.items.allSatisfy { !$0.isRecommended })
        #expect(developer.item("dev.poetry")?.defaultAction.operation.paths == [canonical(fixture.url("Library/Caches/pypoetry"))])
        // What it takes to get them back is said, not "comes back automatically".
        #expect(developer.item("dev.poetry")?.defaultAction.explanation.contains("poetry install") == true)
        #expect(developer.item("dev.cypress")?.defaultAction.explanation.contains("cypress install") == true)
        #expect(developer.items.allSatisfy { $0.defaultAction.regeneration == .redownloaded })
    }

    @Test func morePackageCachesAreOfferedAndCanBeRemoved() async throws {
        let fixture = try Fixture()
        try fixture.file(".yarn/berry/cache/left-pad-npm-1.3.0.zip", bytes: 20_000)
        try fixture.file(".cargo/registry/src/index.crates.io-6f17d22bba15001f/serde-1.0.0/src/lib.rs", bytes: 20_000)
        try fixture.file(".cargo/git/db/tokio-1a2b3c/HEAD", bytes: 20_000)
        // Go makes a module's files and folders read-only.
        let module = try fixture.file("go/pkg/mod/example.com/tool@v1.2.0/go.mod", bytes: 20_000)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: module.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: module.deletingLastPathComponent().path)
        // Not caches: Cargo's own settings and the tools it installed.
        try fixture.file(".cargo/config.toml", bytes: 1_000)
        try fixture.file(".cargo/bin/ripgrep", bytes: 1_000)
        let env = fixture.environment()

        let group = await DeveloperCacheScanner.scan(await fixture.context(env))

        #expect(Set(group.items.map(\.id)) == ["dev.yarnBerry", "dev.cargoSources", "dev.cargoGit", "dev.goModules"])
        #expect(group.item("dev.cargoSources")?.defaultAction.regeneration == .automatic)
        #expect(group.item("dev.goModules")?.defaultAction.regeneration == .redownloaded)

        // Unticked like every other developer cache once the scan's rules are applied.
        let scanned = await CleanupEngine(env: env).scan()
        #expect(scanned.allItems.filter { $0.group == .developerCaches }.allSatisfy { !$0.isRecommended })

        let report = await CleanupEngine(env: env).clean(group.items.map { CleanupEngine.Selection(item: $0, action: $0.defaultAction) })

        #expect(report.failed.isEmpty)
        #expect(report.skipped.isEmpty)
        for emptied in [".yarn/berry/cache", ".cargo/registry/src", ".cargo/git", "go/pkg/mod"] {
            #expect(fixture.children(emptied).isEmpty, "\(emptied) should be empty")
        }
        #expect(fixture.exists(".cargo/config.toml"))
        #expect(fixture.exists(".cargo/bin/ripgrep"))
    }

    @Test func theCompilersModuleCacheIsOfferedOnlyFromTheAccountsCacheFolder() async throws {
        let fixture = try Fixture()
        // A stand-in for the folder macOS reports, outside the home folder.
        let userCache = fixture.root.appendingPathComponent("user-cache", isDirectory: true)
        let moduleCache = userCache.appendingPathComponent("clang/ModuleCache", isDirectory: true)
        let module = moduleCache.appendingPathComponent("1MTWNDVONU6Q/Foundation-2D8LMZVD367GV.pcm")
        try FileManager.default.createDirectory(at: module.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xAB, count: 40_000).write(to: module)
        let beside = userCache.appendingPathComponent("clang/Other/file")
        try FileManager.default.createDirectory(at: beside.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xAB, count: 1_000).write(to: beside)

        let item = try #require(DeveloperCacheScanner.clangModuleCache(in: userCache, processes: .empty))
        #expect(item.id == "dev.clangModules")
        #expect(item.group == .developerCaches)
        #expect(!item.isRecommended)
        #expect(item.defaultAction.regeneration == .automatic)
        #expect(item.defaultAction.operation.paths == [canonical(moduleCache)])
        #expect(item.sizeBytes == DirectorySizer.size(of: moduleCache).bytes)
        #expect(DeveloperCacheScanner.clangModuleCache(in: userCache, processes: ProcessSnapshot(executableNames: ["clang"]))?.isBlocked == true)
        #expect(DeveloperCacheScanner.clangModuleCache(in: nil, processes: .empty) == nil)

        // A scan of any home folder but the account's own never offers this Mac's real one.
        let group = await DeveloperCacheScanner.scan(await fixture.context(fixture.environment()))
        #expect(group.item("dev.clangModules") == nil)

        // Only strictly inside the module cache, nothing beside it.
        let inside = try #require(PathSafety.canonicalPath(module))
        let folderItself = try #require(PathSafety.canonicalPath(moduleCache))
        let besideIt = try #require(PathSafety.canonicalPath(beside))
        #expect(PathSafety.isInsideClangModuleCache(inside, userCacheFolder: userCache))
        #expect(!PathSafety.isInsideClangModuleCache(folderItself, userCacheFolder: userCache))
        #expect(!PathSafety.isInsideClangModuleCache(besideIt, userCacheFolder: userCache))
        #expect(!PathSafety.isInsideClangModuleCache(inside, userCacheFolder: nil))

        // A folder that merely looks like it, anywhere else, stays off limits.
        #expect(PathSafety.violation(for: module, mode: .delete, home: fixture.home) != nil)

        // The real one, where this Mac has it: deleting inside is allowed, and nothing else.
        let systemFolder = try #require(PathSafety.darwinUserCacheFolder)
        #expect(!systemFolder.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path + "/"))
        if let real = PathSafety.clangModuleCache(in: systemFolder), FileManager.default.fileExists(atPath: real.path) {
            #expect(PathSafety.violation(for: real.appendingPathComponent("Example.pcm"), mode: .delete, home: fixture.home) == nil)
            #expect(PathSafety.violation(for: real.appendingPathComponent("Example.pcm"), mode: .trash, home: fixture.home) != nil)
            #expect(PathSafety.violation(for: real, mode: .delete, home: fixture.home) != nil)
            #expect(PathSafety.violation(for: real.deletingLastPathComponent().appendingPathComponent("Other"), mode: .delete, home: fixture.home) != nil)
        }
    }

    @Test func rowsSayWhatIsNotDownloadedAgain() async throws {
        let fixture = try Fixture()
        let runner = FakeCommandRunner { command in
            guard command.arguments.first == "system" else { return CommandOutput(status: 0, stdout: "", stderr: "") }
            return CommandOutput(status: 0, stdout: #"{"Type":"Images","Reclaimable":"1.2GB (47%)"}"#, stderr: "")
        }

        let docker = await DockerScanner.scan(await fixture.context(fixture.environment(runner: runner, docker: true)))

        let images = try #require(docker.item("dev.docker.images"))
        #expect(!images.isRecommended)
        #expect(images.explanation.contains("built yourself"))

        let maven = try #require(DeveloperCacheScanner.specs.first { $0.id == "maven" })
        #expect(!maven.recommended)
        #expect(maven.explanation.contains("mvn install"))
    }

    // MARK: Deleted projects

    @Test func aFolderLeftInVolumesIsNotAConnectedDrive() throws {
        let fixture = try Fixture()
        let project = "/Volumes/Stale-\(UUID().uuidString)/Code/App"

        // The drive is mounted and the project is gone from it: deleted.
        #expect(ProjectLeftoversScanner.isGone(project, isMountedVolume: { _ in true }))
        // Only an empty folder is left where the drive used to be: the drive isn't connected.
        #expect(!ProjectLeftoversScanner.isGone(project, isMountedVolume: { _ in false }))

        #expect(ProjectLeftoversScanner.isMountedVolume("/"))
        #expect(!ProjectLeftoversScanner.isMountedVolume(fixture.home.path), "a plain folder isn't a mounted disk")
        #expect(!ProjectLeftoversScanner.isMountedVolume("/Volumes/Not-Plugged-In-\(UUID().uuidString)"))
    }

    // MARK: Safari

    @Test func safariCacheIncludesTheOneInItsContainerAndNothingElseThere() async throws {
        let fixture = try Fixture()
        let container = "Library/Containers/com.apple.Safari/Data/Library"
        try fixture.file("Library/Caches/com.apple.Safari/Cache.db", bytes: 30_000)
        try fixture.file("\(container)/Caches/com.apple.Safari/WebKitCache/Version 17/Blobs/blob", bytes: 50_000)
        try fixture.file("\(container)/Preferences/com.apple.Safari.plist", bytes: 2_000)
        try fixture.file("\(container)/Safari/Bookmarks.plist", bytes: 2_000)
        let env = fixture.environment()

        let group = GeneralScanner.scan(await fixture.context(env))

        let safari = try #require(group.item("general.safariCache"))
        #expect(safari.isRecommended)
        #expect(safari.defaultAction.operation.paths == [
            canonical(fixture.url("Library/Caches/com.apple.Safari")),
            canonical(fixture.url("\(container)/Caches"))
        ])
        #expect(safari.sizeBytes == fixture.size("Library/Caches/com.apple.Safari") + fixture.size("\(container)/Caches"))
        #expect(group.item("general.appCaches") == nil, "Safari's cache isn't counted twice")

        let open = ProcessSnapshot(runningAppBundleIDs: ["com.apple.safari"])
        let whileOpen = GeneralScanner.scan(await fixture.context(env, processes: open))
        #expect(whileOpen.item("general.safariCache")?.isBlocked == true)

        // Only inside the container's Caches folder may anything be deleted.
        #expect(PathSafety.violation(for: fixture.url("\(container)/Caches/com.apple.Safari"), mode: .delete, home: fixture.home) == nil)
        #expect(PathSafety.violation(for: fixture.url("\(container)/Caches"), mode: .delete, home: fixture.home) != nil)
        #expect(PathSafety.violation(for: fixture.url("\(container)/Preferences/com.apple.Safari.plist"), mode: .delete, home: fixture.home) != nil)
        #expect(PathSafety.violation(for: fixture.url("\(container)/Safari/Bookmarks.plist"), mode: .delete, home: fixture.home) != nil)

        let report = await CleanupEngine(env: env).clean([.init(item: safari, action: safari.defaultAction)])

        #expect(report.failed.isEmpty)
        #expect(fixture.children("Library/Caches/com.apple.Safari").isEmpty)
        #expect(fixture.children("\(container)/Caches").isEmpty)
        #expect(fixture.exists("\(container)/Preferences/com.apple.Safari.plist"))
        #expect(fixture.exists("\(container)/Safari/Bookmarks.plist"))
    }

    // MARK: Ollama

    @Test func anOllamaModelThatSharesAllItsFilesIsStillListed() async throws {
        let fixture = try Fixture()
        // The same model under two tags: every file is used by both.
        let latest = try ollamaManifest(fixture, "registry.ollama.ai/library/llama3.2/latest", digests: ["sha256:config", "sha256:weights"])
        let tagged = try ollamaManifest(fixture, "registry.ollama.ai/library/llama3.2/3b", digests: ["sha256:config", "sha256:weights"])
        try fixture.file(".ollama/models/blobs/sha256-config", bytes: 1_000)
        try fixture.file(".ollama/models/blobs/sha256-weights", bytes: 500_000)

        let items = LocalModelsScanner.ollama(await fixture.context(fixture.environment()))

        let first = try #require(items.first { $0.id == "dev.ollama.llama3.2:latest" })
        #expect(first.sizeBytes == 0)
        #expect(first.defaultAction.operation.paths == [canonical(latest)], "only its own entry; the files stay for the other tag")
        #expect(first.note?.contains("llama3.2:3b") == true)
        #expect(first.note?.contains("both") == true)

        let second = try #require(items.first { $0.id == "dev.ollama.llama3.2:3b" })
        #expect(second.defaultAction.operation.paths == [canonical(tagged)])
        #expect(second.note?.contains("llama3.2:latest") == true)

        #expect(!items.contains { $0.id == "dev.ollama.unused" }, "files a model uses aren't unused downloads")
    }

    // MARK: Time Machine

    @Test func timeMachineSnapshotsDoNotClaimEverythingMacOSCanReclaim() async throws {
        let fixture = try Fixture()
        let runner = FakeCommandRunner { command in
            command.arguments == ["listlocalsnapshotdates", "/"]
                ? CommandOutput(status: 0, stdout: "Snapshot dates for disk /:\n2026-11-04-101530\n", stderr: "")
                : CommandOutput(status: 0, stdout: "", stderr: "")
        }
        var env = fixture.environment(runner: runner)
        // 60 GB that macOS can free by itself: iCloud files, caches, and one small snapshot.
        env.space = ReclaimableSpace(purgeable: 60_000_000_000)

        let group = await TimeMachineScanner.scan(await fixture.context(env))

        let snapshots = try #require(group.item("general.timeMachineSnapshots"))
        #expect(snapshots.sizeBytes == 0)
        #expect(!snapshots.sizeIsUpperBound)
        #expect(group.totalBytes == 0, "nothing is added to what the scan says it found")
        #expect(snapshots.detail?.hasPrefix("1 snapshot") == true)
        #expect(snapshots.entries.count == 1)
        #expect(snapshots.entries.allSatisfy { $0.sizeBytes == nil })
        #expect(!snapshots.isRecommended)
    }

    // MARK: Helpers

    /// A scripted simctl whose listings can fail (nil) or carry any runtime fields.
    private func simctl(devices: [FakeDevice]?, runtimes: [[String: Any]]?) -> FakeCommandRunner {
        let devicesJSON = devices.map(FakeSimctl.devicesJSON)
        let runtimesJSON = runtimes.map { runtimes in
            FakeSimctl.jsonString(Dictionary(uniqueKeysWithValues: runtimes.map { ($0["identifier"] as? String ?? "", $0) }))
        }
        return FakeCommandRunner { command in
            let failed = CommandOutput(status: 1, stdout: "", stderr: "An error was encountered processing the command.")
            if Array(command.arguments.suffix(3)) == ["list", "devices", "-j"] {
                // The testing and preview sets are empty.
                if command.arguments.first == "--set" {
                    return CommandOutput(status: 0, stdout: FakeSimctl.devicesJSON([]), stderr: "")
                }
                return devicesJSON.map { CommandOutput(status: 0, stdout: $0, stderr: "") } ?? failed
            }
            if command.arguments == ["runtime", "list", "-j"] {
                return runtimesJSON.map { CommandOutput(status: 0, stdout: $0, stderr: "") } ?? failed
            }
            return CommandOutput(status: 0, stdout: "", stderr: "")
        }
    }

    /// One entry of `simctl runtime list -j`.
    private func runtime(_ identifier: String, _ runtimeIdentifier: String, state: String = "Ready",
                         path: String? = nil, size: Int64 = 3_800_000_000) -> [String: Any] {
        var json: [String: Any] = [
            "identifier": identifier, "runtimeIdentifier": runtimeIdentifier, "version": "27.0",
            "build": "24R362", "sizeBytes": size, "deletable": true, "state": state
        ]
        if let path { json["path"] = path }
        return json
    }

    @discardableResult
    private func ollamaManifest(_ fixture: Fixture, _ path: String, digests: [String]) throws -> URL {
        let manifest: [String: Any] = [
            "schemaVersion": 2,
            "config": ["digest": digests[0], "size": 100],
            "layers": digests.dropFirst().map { ["digest": $0, "size": 100] }
        ]
        let url = fixture.url(".ollama/models/manifests/\(path)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: manifest).write(to: url)
        return url
    }
}

/// Free space with a fixed amount macOS says it can reclaim by itself.
private struct ReclaimableSpace: SpaceMeasuring {
    let purgeable: Int64

    func availableBytes() -> Int64? { 100_000_000_000 }
    func purgeableBytes() -> Int64? { purgeable }
}
