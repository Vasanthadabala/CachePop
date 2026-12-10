import Foundation
import Testing
@testable import CachePop

/// Startup items whose Open at Login list only arrives when told to, counting each check begun.
private actor HeldOpenAtLogin: StartupControlling {
    private(set) var checks = 0
    private var pending: [CheckedContinuation<[OpenAtLoginApp], any Error>] = []

    var waiting: Int { pending.count }

    func overrides() async -> LaunchOverrides {
        checks += 1
        return LaunchOverrides()
    }
    func openAtLoginApps() async throws -> [OpenAtLoginApp] {
        try await withCheckedThrowingContinuation { continuation in
            pending.append(continuation)
        }
    }
    func set(_ item: LoginItem, on: Bool) async throws {}
    func finishAll() {
        let waiting = pending
        pending = []
        waiting.forEach { $0.resume(returning: []) }
    }
}

@Suite("Resource audit: applications and the app shell", .serialized)
struct AppsShellResourceTests {
    /// Library folders that haven't changed for a while, as on a real Mac.
    private func settle(_ urls: [URL]) throws {
        for url in urls where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: url.path)
        }
    }

    @Test func aLibraryFolderIsListedAgainOnlyOnceItChanges() throws {
        let fixture = try Fixture()
        let caches = try fixture.dir("Library/Caches")
        try fixture.dir("Library/Caches/com.example.one")
        try settle([caches])
        let listings = LibraryListings()

        #expect(listings.entries(of: caches).map(\.name) == ["com.example.one"])
        #expect(listings.entries(of: caches).map(\.name) == ["com.example.one"])
        #expect(listings.listingsMade == 1, "an unchanged folder is listed once")

        try fixture.dir("Library/Caches/com.example.Two")
        #expect(Set(listings.entries(of: caches).map(\.name)) == ["com.example.one", "com.example.two"])
        #expect(listings.listingsMade == 2, "a new entry is seen at once")

        // Just changed, so it isn't kept yet: another change in the same second must show.
        _ = listings.entries(of: caches)
        #expect(listings.listingsMade == 3)

        try settle([caches])
        _ = listings.entries(of: caches)
        _ = listings.entries(of: caches)
        #expect(listings.listingsMade == 4)
        listings.removeAll()
        _ = listings.entries(of: caches)
        #expect(listings.listingsMade == 5, "released listings are made again")
        #expect(listings.entries(of: fixture.url("Library/Missing")).isEmpty)
    }

    @Test func keptListingsFindTheSameFilesForEveryApp() throws {
        let fixture = try Fixture()
        for entry in [
            "Library/Application Support/com.example.App/", "Library/Application Support/Example/",
            "Library/Caches/com.example.App.ShipIt/", "Library/Caches/com.example.Other/",
            "Library/Containers/com.example.Other/", "Library/Group Containers/group.com.example.App.shared/"
        ] {
            try fixture.dir(entry)
        }
        try fixture.file("Library/Preferences/com.example.App.plist", bytes: 1)
        try fixture.file("Library/Preferences/com.example.Other.plist", bytes: 1)
        try settle(AppLeftovers.folders.map { fixture.url($0.path) })
        let listings = LibraryListings()

        func found(_ id: String, _ name: String, kept: LibraryListings?) -> [AppLeftovers.Candidate] {
            AppLeftovers.candidates(bundleID: id, name: name, home: fixture.home, otherBundleIDs: [], listings: kept)
        }
        let app = found("com.example.App", "Example", kept: listings)
        let made = listings.listingsMade
        let other = found("com.example.Other", "Other", kept: listings)

        #expect(app == found("com.example.App", "Example", kept: nil))
        #expect(other == found("com.example.Other", "Other", kept: nil))
        #expect(app.count == 5 && other.count == 3)
        #expect(made > 0 && listings.listingsMade == made, "the second app's search lists nothing again")
    }

    @Test func infoPlistsAreReadWhereBundleLooksForThem() throws {
        let fixture = try Fixture()
        func plist(_ relative: String, _ info: [String: Any], format: PropertyListSerialization.PropertyListFormat = .xml) throws {
            let url = try fixture.file(relative, bytes: 0)
            try PropertyListSerialization.data(fromPropertyList: info, format: format, options: 0).write(to: url)
        }
        try plist("Mac.app/Contents/Info.plist", ["CFBundleIdentifier": "com.example.Mac", "CFBundleName": "Mac"], format: .binary)
        try plist("Both.app/Contents/Info.plist", ["CFBundleIdentifier": "com.example.generic"])
        try plist("Both.app/Contents/Info-macos.plist", ["CFBundleIdentifier": "com.example.macos"])
        try plist("Phone.app/Wrapper/Phone.app/Info.plist", ["CFBundleIdentifier": "com.example.Phone"])
        try fixture.symlink("Phone.app/WrappedBundle", to: fixture.url("Phone.app/Wrapper/Phone.app"))
        try fixture.dir("Empty.app/Contents")
        try fixture.file("File.app", bytes: 1)

        #expect(BundleInfoReader.identifier(at: fixture.url("Mac.app")) == "com.example.Mac")
        #expect(BundleInfoReader.info(at: fixture.url("Mac.app"))?["CFBundleName"] as? String == "Mac")
        #expect(BundleInfoReader.identifier(at: fixture.url("Both.app")) == "com.example.macos")
        #expect(BundleInfoReader.identifier(at: fixture.url("Phone.app")) == "com.example.Phone")
        // A bundle folder with no Info.plist is still a bundle, with nothing in it, as `Bundle` has it.
        #expect(BundleInfoReader.info(at: fixture.url("Empty.app"))?.isEmpty == true)
        #expect(BundleInfoReader.identifier(at: fixture.url("Empty.app")) == nil)
        #expect(BundleInfoReader.info(at: fixture.url("File.app")) == nil)
        #expect(BundleInfoReader.info(at: fixture.url("Missing.app")) == nil)
    }

    @Test func processSnapshotsAreWorkedOutFromWhatWasRead() async throws {
        let fixture = try Fixture()
        let real = try fixture.dir("Elsewhere/Tool.app")
        try fixture.symlink("Applications/Tool.app", to: real)
        let apps = [
            LiveProcessInspector.RunningApp(identifier: "com.example.Tool", name: "Tool", bundleURL: fixture.url("Applications/Tool.app")),
            LiveProcessInspector.RunningApp(identifier: "COM.EXAMPLE.TOOL", name: "Second copy", bundleURL: nil),
            LiveProcessInspector.RunningApp(identifier: "com.example.Plain", name: nil, bundleURL: nil)
        ]
        let snapshot = await LiveProcessInspector.snapshot(names: "/usr/bin/swift-frontend\n launchd \n",
                                                           commandLines: "/bin/zsh -l\n/usr/bin/java -jar gradle.jar\n", apps: apps)

        #expect(snapshot.executableListAvailable && snapshot.commandLinesAvailable)
        #expect(snapshot.executableNames == ["swift-frontend", "launchd"])
        #expect(snapshot.commandLines == ["/bin/zsh -l", "/usr/bin/java -jar gradle.jar"])
        #expect(snapshot.runningAppBundleIDs == ["com.example.tool", "com.example.plain"])
        #expect(snapshot.runningAppNames == ["com.example.tool": "Tool", "com.example.plain": "com.example.plain"])
        // The link is followed, and a copy with no location still keeps the app blocked.
        #expect(snapshot.runningAppPaths["com.example.tool"] == [real.resolvingSymlinksInPath().path, ""])
        #expect(snapshot.runningAppPaths["com.example.plain"] == [""])

        // A list that couldn't be read is never mistaken for an idle Mac.
        let unread = await LiveProcessInspector.snapshot(names: nil, commandLines: nil, apps: [])
        #expect(!unread.executableListAvailable && !unread.commandLinesAvailable)
    }

    @MainActor
    @Test func holdingCommandRDoesNotRestartALoginItemsCheck() async throws {
        let fixture = try Fixture()
        let suite = "CachePop.shell.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let control = HeldOpenAtLogin()
        let model = AppModel(environment: fixture.environment(),
                             settings: AppSettings(defaults: try #require(UserDefaults(suiteName: suite)), canChangeLoginItem: false),
                             history: CleanHistory(inMemory: true), notifications: SilentNotifications(),
                             fanController: InertFanController(), startupControl: control)
        model.section = .loginItems
        model.rescanCurrentSection()
        for _ in 0..<200 where await control.waiting == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await control.waiting == 1)

        // ⌘R held down: the menu repeats it.
        for _ in 0..<5 { model.rescanCurrentSection() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await control.checks == 1)
        #expect(model.loginItems.isScanning)

        await control.finishAll()
        for _ in 0..<200 where model.loginItems.isScanning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!model.loginItems.isScanning)

        // Once it's done, ⌘R checks again.
        model.rescanCurrentSection()
        for _ in 0..<200 where await control.waiting == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await control.checks == 2)
        await control.finishAll()
        for _ in 0..<200 where model.loginItems.isScanning { try await Task.sleep(for: .milliseconds(5)) }
    }
}
