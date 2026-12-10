import Foundation
import Testing
@testable import CachePop

@Suite("Clean Up: caches of open apps")
struct OpenAppCachesTests {
    private let braveCache = "Library/Caches/BraveSoftware/Brave-Browser/Default/Cache/data_1"
    private let braveOpen = ProcessSnapshot(
        runningAppBundleIDs: ["com.brave.browser.helper", "com.brave.browser"],
        runningAppNames: ["com.brave.browser": "Brave Browser", "com.brave.browser.helper": "Brave Browser Helper (Aperitif)"]
    )

    @Test func anOpenAppsCachesCarryWhereTheAppIsForItsIcon() async throws {
        let helper = "/Applications/Brave Browser.app/Contents/Frameworks/Brave Browser Framework.framework/Helpers/Brave Browser Helper.app"
        var open = braveOpen
        open.runningAppPaths = ["com.brave.browser": ["/Applications/Brave Browser.app"], "com.brave.browser.helper": [helper]]
        let fixture = try Fixture()
        try fixture.file(braveCache, bytes: 12_000_000)
        let engine = CleanupEngine(env: fixture.environment(processes: FakeProcessInspector(open)))
        let item = try #require(await engine.scan().item("general.openApp.bravebrowser"))
        #expect(item.appPath == "/Applications/Brave Browser.app")

        // With only a helper left running, the icon is still the app's.
        let helperOnly = ProcessSnapshot(
            runningAppBundleIDs: ["com.brave.browser.helper"],
            runningAppNames: ["com.brave.browser.helper": "Brave Browser Helper (Aperitif)"],
            runningAppPaths: ["com.brave.browser.helper": [helper]]
        )
        #expect(AppCacheOwnership.bundlePath(ofAppNamed: "Brave Browser", processes: helperOnly) == "/Applications/Brave Browser.app")
        // Where the app is isn't known: no icon rather than a wrong one.
        #expect(AppCacheOwnership.bundlePath(ofAppNamed: "Brave Browser", processes: braveOpen) == nil)
        #expect(AppCacheOwnership.bundlePath(ofAppNamed: "Slack", processes: open) == nil)
    }

    @Test func anOpenAppsCachesAreShownLockedAndUnlockWhenItQuits() async throws {
        let fixture = try Fixture()
        try fixture.file(braveCache, bytes: 12_000_000)
        let processes = FakeProcessInspector(braveOpen)
        let engine = CleanupEngine(env: fixture.environment(processes: processes))

        let scanned = await engine.scan()
        let locked = try #require(scanned.item("general.openApp.bravebrowser"))
        #expect(locked.title == "Brave Browser caches", "Named after the app, not its helper")
        #expect(locked.blockedReason == "Brave Browser is open. Quit it to clean this.")
        #expect(locked.sizeBytes >= 12_000_000 && !locked.entries.isEmpty)
        let group = try #require(scanned.groups.first { $0.kind == .general })
        #expect(group.totalBytes < 12_000_000, "What can't be cleaned yet isn't counted as found")
        #expect(group.notes.contains { $0.contains("more is in the caches of open apps") })

        // Cleaning anyway keeps everything.
        let refused = await engine.clean([.init(item: locked, action: locked.defaultAction)])
        guard case .skipped = refused.entries.first?.outcome else { Issue.record("Expected it to be skipped"); return }
        #expect(fixture.exists(braveCache))

        processes.set(.empty)
        let unlocked = try #require(await engine.refreshRunningApps(in: scanned).item("general.openApp.bravebrowser"))
        #expect(!unlocked.isBlocked)

        // Opened again after it unlocked: kept.
        processes.set(braveOpen)
        _ = await engine.clean([.init(item: unlocked, action: unlocked.defaultAction)])
        #expect(fixture.exists(braveCache))

        processes.set(.empty)
        _ = await engine.clean([.init(item: unlocked, action: unlocked.defaultAction)])
        #expect(!fixture.exists(braveCache))
    }

    @Test @MainActor func alwaysSkippingAnOpenAppKeepsItsCachesOnceItIsClosedToo() async throws {
        let fixture = try Fixture()
        try fixture.file(braveCache, bytes: 12_000_000)
        try fixture.file("Library/Caches/com.example.closed/data")
        let suite = "CachePop.coverage.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults, canChangeLoginItem: false)
        let processes = FakeProcessInspector(braveOpen)
        let engine = CleanupEngine(env: fixture.environment(processes: processes))

        let locked = try #require(await engine.scan().item("general.openApp.bravebrowser"))
        settings.neverClean(item: locked)
        processes.set(.empty)
        let later = await engine.scan(settings: settings.cleanupSettings)

        let caches = try #require(later.item("general.appCaches"))
        #expect(caches.defaultAction.operation.paths == [canonical(fixture.url("Library/Caches/com.example.closed"))])
    }

    @Test func alwaysSkippingAppCachesAlsoHidesOpenApps() async throws {
        let fixture = try Fixture()
        try fixture.file(braveCache, bytes: 12_000_000)
        let settings = CleanupSettings(neverClean: NeverCleanList(itemIDs: ["general.appCaches"]))
        let engine = CleanupEngine(env: fixture.environment(processes: FakeProcessInspector(braveOpen)))

        #expect(await engine.scan(settings: settings).item("general.openApp.bravebrowser") == nil)
    }

    @Test func aRunningExtensionDoesNotLockItsAppsCaches() {
        let id = "net.whatsapp.whatsapp.serviceextension"
        let running = ProcessSnapshot(
            runningAppBundleIDs: [id], runningAppNames: [id: "ServiceExtension"],
            runningAppPaths: [id: ["/Applications/WhatsApp.app/Contents/PlugIns/ServiceExtension.appex"]]
        )
        #expect(AppCacheOwnership.runningOwner(ofFolder: "net.whatsapp.WhatsApp", processes: running) == nil)
        #expect(AppCacheOwnership.runningOwner(ofFolder: "WhatsApp", processes: running) == nil)
        #expect(AppCacheOwnership.runningOwner(ofFolder: "net.whatsapp.WhatsApp.ServiceExtension", processes: running) != nil)

        // A helper that isn't an extension still does: the app may be using the cache.
        var helper = running
        helper.runningAppPaths = [id: ["/Applications/WhatsApp.app/Contents/Helpers/Service.app"]]
        #expect(AppCacheOwnership.runningOwner(ofFolder: "net.whatsapp.WhatsApp", processes: helper) != nil)
    }

    @Test func aRunningExtensionsOwnCachesAreKeptWithoutAskingToQuitIt() async throws {
        let fixture = try Fixture()
        let id = "net.example.chat.extension"
        try fixture.file("Library/Caches/\(id)/data", bytes: 12_000_000)
        let running = ProcessSnapshot(
            runningAppBundleIDs: [id], runningAppNames: [id: "ServiceExtension"],
            runningAppPaths: [id: ["/Applications/Chat.app/Contents/PlugIns/ServiceExtension.appex"]]
        )
        let group = GeneralScanner.scan(await fixture.context(fixture.environment(), processes: running))

        #expect(group.items.isEmpty && group.notes.isEmpty)
    }

    @Test func identifiersWithUncommonFirstPartsAreMatchedToo() {
        let obsidian = ProcessSnapshot(runningAppBundleIDs: ["md.obsidian"], runningAppNames: ["md.obsidian": "Obsidian"])
        #expect(AppCacheOwnership.runningOwner(ofFolder: "md.obsidian.helper", processes: obsidian) == "Obsidian")
        #expect(AppCacheOwnership.runningOwner(ofFolder: "md.other.helper", processes: obsidian) == nil)
    }
}

@Suite("Clean Up: macOS, Xcode and system-folder caches")
struct SystemCacheCoverageTests {
    @Test func onlyTheListedMacOSCachesAreCleaned() async throws {
        let fixture = try Fixture()
        let listed = [
            "Library/Caches/GeoServices/tiles.db", "Library/Caches/com.apple.helpd/index",
            "Library/Containers/com.apple.mediaanalysisd/Data/Library/Caches/models/a.bundle"
        ]
        let kept = [
            "Library/Caches/com.apple.akd/Cache.db", "Library/Caches/PassKit/cards", "Library/Caches/familycircled/family",
            "Library/Caches/CloudKit/records",
            "Library/Containers/com.apple.mediaanalysisd/Data/Documents/state.db",
            "Library/Containers/com.apple.Notes/Data/Library/Caches/notes"
        ]
        for path in listed + kept { try fixture.file(path) }
        let engine = CleanupEngine(env: fixture.environment())

        let item = try #require(await engine.scan().item("general.macOSCaches"))
        #expect(item.isRecommended && item.defaultAction.regeneration == .automatic)
        #expect(Set(item.entries.map(\.title)) == ["Photo analysis", "Maps", "Help"])
        let report = await engine.clean([.init(item: item, action: item.defaultAction)])

        guard case .removed = report.entries.first?.outcome else { Issue.record("Expected it to be removed"); return }
        for path in listed { #expect(!fixture.exists(path), "\(path)") }
        for path in kept { #expect(fixture.exists(path), "\(path)") }
    }

    @Test func appleContainersOpenUpOnlyForTheirExactCachesFolder() throws {
        let fixture = try Fixture()
        func refusal(_ path: String) throws -> String? {
            PathSafety.violation(for: try fixture.file(path), mode: .delete, home: fixture.home)
        }
        let container = "Library/Containers/com.apple.mediaanalysisd/Data"
        #expect(try refusal("\(container)/Library/Caches/model") == nil)
        #expect(try refusal("\(container)/Library/Preferences/a.plist") != nil)
        #expect(try refusal("\(container)/Library/CachesOther/a") != nil)
        #expect(PathSafety.violation(for: fixture.url("\(container)/Library/Caches"), mode: .delete, home: fixture.home) != nil)
        #expect(try refusal("Library/Containers/com.apple.Notes/Data/Library/Caches/a") != nil)

        let deviceService = "Library/Containers/com.apple.CoreDevice.CoreDeviceService/Data/Library/Caches"
        #expect(try refusal("\(deviceService)/AppInstallationBinaryDeltas/app") == nil)
        #expect(try refusal("\(deviceService)/Other/state") != nil)
    }

    @Test func xcodesInstallFilesAreOfferedWhileXcodeIsClosed() async throws {
        let fixture = try Fixture()
        let file = "\(PathSafety.xcodeInstallFiles)/com.example.app/delta"
        try fixture.file(file, bytes: 40_000)

        let open = ProcessSnapshot(runningAppBundleIDs: ["com.apple.dt.xcode"])
        let blocked = XcodeScanner.scan(await fixture.context(fixture.environment(), processes: open))
        #expect(blocked.item("xcode.installFiles")?.isBlocked == true)

        let engine = CleanupEngine(env: fixture.environment())
        let item = try #require(await engine.scan().item("xcode.installFiles"))
        #expect(item.isRecommended && item.detail == "1 app")
        _ = await engine.clean([.init(item: item, action: item.defaultAction)])
        #expect(!fixture.exists(file))
    }

    @Test func onlyOtherMakersAppsFoldersQualifyInTheSystemCacheFolder() throws {
        let fixture = try Fixture()
        let cacheFolder = try fixture.dir("C")
        for path in ["C/com.brave.Browser.helper/metal/a", "C/com.apple.FontRegistry/fonts", "C/com.piggylabs.CachePop/own",
                     "C/com.piggylabs.CachePop.helper/own", "C/clang/ModuleCache/m", "C/loose.one"] {
            try fixture.file(path)
        }
        try fixture.symlink("C/com.example.link", to: fixture.url("C/com.apple.FontRegistry"))

        let found = AppCacheDiscovery.userCacheFolders(in: cacheFolder, excluding: "com.piggylabs.cachepop")
        #expect(found.map(\.lastPathComponent) == ["com.brave.Browser.helper"])
        #expect(AppCacheDiscovery.userCacheFolders(in: nil, excluding: "").isEmpty)

        // The rule is given paths as `realpath` writes them ("/private/var/…").
        let root = try #require(PathSafety.canonicalPath(cacheFolder))
        let home = try #require(PathSafety.canonicalPath(fixture.home))
        func allows(_ path: String) -> Bool {
            PathSafety.isInsideThirdPartyUserCache(root + "/" + path, userCacheFolder: cacheFolder)
        }
        #expect(allows("com.brave.Browser.helper/metal"))
        #expect(!allows("com.brave.Browser.helper"), "Only what's inside, never the folder itself")
        #expect(!allows("com.apple.FontRegistry/fonts"))
        #expect(!allows("clang/ModuleCache"))
        #expect(!PathSafety.isInsideThirdPartyUserCache(home + "/com.example.app/x", userCacheFolder: cacheFolder))
    }

    @Test func cacheFoldersAreNamedAfterTheirApp() {
        let catalog = FakeAppCatalog(registered: [
            "com.microsoft.VSCode": [URL(fileURLWithPath: "/Applications/Visual Studio Code.app")],
            "com.brave.browser": [URL(fileURLWithPath: "/Applications/Brave Browser.app")],
            "com.example.tool.agent": [URL(fileURLWithPath: "/Applications/Tool.app/Contents/Helpers/Agent.app")],
            "com.example.gone": [URL(fileURLWithPath: "/Users/me/.Trash/Gone.app")]
        ])
        func name(_ folder: String) -> String { AppCacheDiscovery.displayName(ofFolder: folder, apps: catalog) }

        #expect(name("com.microsoft.VSCode.ShipIt") == "Visual Studio Code")
        #expect(name("com.microsoft.VSCode.helper") == "Visual Studio Code")
        #expect(name("BraveSoftware") == "Brave Browser")
        #expect(name("com.example.tool.agent") == "Tool", "A helper is named after the app it's in")
        #expect(name("com.example.gone") == "com.example.gone")
        #expect(name("flutter_engine") == "flutter_engine")
    }
}

@Suite("Clean Up: Downloads")
struct DownloadsSectionTests {
    @Test func everyDownloadIsListedLargestFirstAndNeverTicked() async throws {
        let fixture = try Fixture()
        try fixture.file("Downloads/Film.mkv", bytes: 5_000_000)
        try fixture.file("Downloads/Project/source.zip", bytes: 2_000_000)
        try fixture.file("Downloads/notes.txt", bytes: 4_000)
        try fixture.file("Downloads/smaller", bytes: 1_500_000)
        try fixture.file("Downloads/Tool.dmg", bytes: 40_000)
        let engine = CleanupEngine(env: fixture.environment())

        let group = try #require(await engine.scan().groups.first { $0.kind == .downloads })
        // Installers and small files are in among the rest, one row each.
        #expect(group.items.map(\.title) == ["Film.mkv", "Project", "smaller", "Tool.dmg", "notes.txt"])
        #expect(Set(group.items.map(\.id)).count == group.items.count)
        #expect(group.items.allSatisfy { !$0.isRecommended && $0.defaultAction.regeneration == .movedToTrash })
        #expect(group.items.allSatisfy { $0.download != nil })

        let film = try #require(group.items.first)
        let report = await engine.clean([.init(item: film, action: film.defaultAction)])
        #expect(!fixture.exists("Downloads/Film.mkv"))
        #expect(report.entries.first?.trashed.count == 1, "Kept in the Trash, so it can be put back")
    }

    @Test func eachRowShowsWhenTheDownloadWasModified() async throws {
        let fixture = try Fixture()
        let file = try fixture.file("Downloads/Film.mkv", bytes: 5_000)
        let modified = Date(timeIntervalSince1970: 1_750_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)

        let group = DownloadsScanner.scan(await fixture.context(fixture.environment()))

        #expect(group.item("downloads.file.Film.mkv")?.detail == modified.formatted(date: .abbreviated, time: .omitted))
    }

    @Test func installersStayOutForSomeoneWhoSkipsTheirOldRow() async throws {
        let fixture = try Fixture()
        try fixture.file("Downloads/Tool.dmg", bytes: 40_000)
        try fixture.file("Downloads/notes.txt", bytes: 4_000)
        var context = await fixture.context(fixture.environment())
        context.settings.neverClean.itemIDs = ["general.installers"]

        #expect(DownloadsScanner.scan(context).items.map(\.title) == ["notes.txt"])
    }

    @Test func alwaysSkippingOneDownloadLeavesTheOthers() async throws {
        let fixture = try Fixture()
        try fixture.file("Downloads/Film.mkv", bytes: 50_000)
        try fixture.file("Downloads/Tool.dmg", bytes: 40_000)
        var never = NeverCleanList()
        never.itemIDs = ["downloads.file.Film.mkv"]

        let result = await CleanupEngine(env: fixture.environment()).scan(settings: CleanupSettings(neverClean: never))

        #expect(result.groups.first { $0.kind == .downloads }?.items.map(\.title) == ["Tool.dmg"])
    }

    @Test func unfinishedHiddenAndLinkedFilesAreLeftOut() async throws {
        let fixture = try Fixture()
        try fixture.file("Downloads/Done.zip", bytes: 1_200_000)
        for name in ["Chrome.zip.crdownload", "Safari.zip.download/Safari.zip", "Firefox.mkv.part", "Firefox.mkv", ".hidden"] {
            try fixture.file("Downloads/\(name)", bytes: 1_200_000)
        }
        let elsewhere = try fixture.file("Documents/Report.pdf", bytes: 1_200_000)
        try fixture.symlink("Downloads/Report.pdf", to: elsewhere)

        let group = DownloadsScanner.scan(await fixture.context(fixture.environment()))

        #expect(group.items.map(\.title) == ["Done.zip"])
    }

    @Test func aFullFolderStaysReadable() async throws {
        let fixture = try Fixture()
        let extra = 3
        for index in 0..<(DownloadsScanner.maximumRows + extra) {
            try fixture.file("Downloads/file-\(index).bin", bytes: 1_000)
        }
        let group = DownloadsScanner.scan(await fixture.context(fixture.environment()))

        #expect(group.items.filter { $0.id.hasPrefix("downloads.file.") }.count == DownloadsScanner.maximumRows)
        #expect(group.item("downloads.smaller")?.defaultAction.operation.paths.count == extra)
    }

    @Test func onlyASingleDownloadIsShownAsAFile() throws {
        let fixture = try Fixture()
        try fixture.file("Downloads/A.dmg")
        try fixture.file("Downloads/B.pkg")
        let smallest = fixture.downloadsItem(["A.dmg", "B.pkg"])
        let single = CleanupItem(id: "downloads.file.A.dmg", group: .downloads, title: "A.dmg", explanation: "", sizeBytes: 1,
                                 actions: fixture.downloadsItem(["A.dmg"]).actions, isRecommended: false)
        #expect(single.download == fixture.url("Downloads/A.dmg"))
        #expect(smallest.download == nil)
        #expect(fixture.downloadsItem(["A.dmg"]).download == nil, "The row for the smallest downloads can hold just one")

        let backup = CleanupItem(id: "devices.backup", group: .devices, title: "Backup", explanation: "", sizeBytes: 1,
                                 actions: [CleanupAction(id: "trash", title: "", operation: .moveToTrash([fixture.url("Backup")]),
                                                         regeneration: .movedToTrash, explanation: "")],
                                 isRecommended: false)
        #expect(backup.download == nil, "Moved to the Trash too, but not a download")
    }

    @Test func nothingInDownloadsIsEverTickedForYou() {
        let item = CleanupItem(id: "downloads.file.a", group: .downloads, title: "a", explanation: "", sizeBytes: 1,
                               actions: [CleanupAction(id: "trash", title: "", operation: .moveToTrash([]),
                                                       regeneration: .movedToTrash, explanation: "")],
                               isRecommended: true)
        #expect(!RecommendationPolicy.apply(to: item, threshold: nil).isRecommended)
    }
}
