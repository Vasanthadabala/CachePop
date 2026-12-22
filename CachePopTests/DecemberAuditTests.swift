import AppKit
import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
@testable import CachePop

/// The fixes from the audit of 22 December 2026 (docs/audits/2026-12-22-full-audit.md).
@Suite("December audit: Clean Up")
struct DecemberAuditCleanUpTests {
    private let brave = "Library/Caches/BraveSoftware/Brave-Browser/Default/Cache/data"
    private let chrome = "Library/Caches/Google/Chrome/Default/Cache/data"
    private let braveOpen = ProcessSnapshot(runningAppBundleIDs: ["com.brave.browser"], runningAppNames: ["com.brave.browser": "Brave Browser"])

    @Test func aNeverCleanFolderInsideABrowserKeepsTheBrowserLocked() async throws {
        let fixture = try Fixture()
        try fixture.file(brave, bytes: 40_000)
        try fixture.file(chrome, bytes: 20_000)
        let profile = "Library/Application Support/BraveSoftware/Brave-Browser"
        try fixture.file("\(profile)/Local State")
        try fixture.file("\(profile)/Default/Preferences")
        try fixture.file("\(profile)/Default/Code Cache/data")
        let processes = FakeProcessInspector(braveOpen)
        let engine = CleanupEngine(env: fixture.environment(processes: processes))
        let settings = CleanupSettings(neverClean: NeverCleanList(folders: [fixture.url(profile)]))

        let result = await engine.scan(settings: settings)
        let entry = try #require(result.item("general.browserCaches")?.entries.first { $0.title == "Brave Browser" })
        #expect(entry.isBlocked, "Leaving out part of an open browser's caches mustn't unlock the rest")
        #expect(entry.operations["delete"]?.paths == [canonical(fixture.url("Library/Caches/BraveSoftware"))])
        processes.set(.empty)
        #expect(await engine.refreshRunningApps(in: result).item("general.browserCaches")?.lockedEntries.isEmpty == true)
    }

    @Test func skippingWebCachesInAppsStillLeavesOutBrowsersProfiles() async throws {
        let fixture = try Fixture()
        let profile = "Library/Application Support/Google/Chrome"
        try fixture.file("\(profile)/Local State")
        try fixture.file("\(profile)/Default/Preferences")
        try fixture.file("\(profile)/Default/Code Cache/data")
        let engine = CleanupEngine(env: fixture.environment())
        #expect(await engine.scan().item("general.browserCaches") != nil)

        let settings = CleanupSettings(neverClean: NeverCleanList(itemIDs: ["general.appWebCaches"]))
        #expect(await engine.scan(settings: settings).item("general.browserCaches") == nil)
    }

    @Test func aSkippedBrowserIsReportedApartFromWhatWasCleaned() async throws {
        let fixture = try Fixture()
        try fixture.file(brave, bytes: 40_000)
        try fixture.file(chrome, bytes: 20_000)
        let processes = FakeProcessInspector()
        let engine = CleanupEngine(env: fixture.environment(processes: processes))
        let item = try #require(await engine.scan().item("general.browserCaches"))
        processes.set(braveOpen)

        let report = await engine.clean(item.scopedSelections(actionID: nil))

        #expect(report.entries.count == 2 && Set(report.entries.map(\.id)).count == 2, "Rows sharing an ID showed one of them twice")
        #expect(report.skipped.first?.item.title == "Browser caches — Brave Browser")
        #expect(fixture.exists(brave) && !fixture.exists(chrome))
    }

    @Test @MainActor func aBrowserThatLocksAgainLosesItsTick() async throws {
        let fixture = try Fixture()
        try fixture.file(brave, bytes: 40_000)
        try fixture.file(chrome, bytes: 20_000)
        let processes = FakeProcessInspector()
        let engine = CleanupEngine(env: fixture.environment(processes: processes))
        let model = CleanUpViewModel(engine: engine)
        model.apply(await engine.scan())
        let item = try #require(model.result.item("general.browserCaches"))
        let chromeEntry = try #require(item.entries.first { $0.title == "Google Chrome" })
        let braveEntry = try #require(item.entries.first { $0.title == "Brave Browser" })
        model.setSelected(chromeEntry, in: item, false)
        #expect(model.isSelected(braveEntry, in: item))

        processes.set(braveOpen)
        await model.refreshRunningApps()
        #expect(!model.isSelected(item), "Nothing ticked in it can be cleaned")
        processes.set(.empty)
        await model.refreshRunningApps()
        let unlocked = try #require(model.result.item("general.browserCaches"))
        #expect(!model.isSelected(braveEntry, in: unlocked), "Unlocked, but never ticked by itself")
    }

    @Test func aSimulatorWhoseRuntimeCameBackIsKept() async throws {
        let fixture = try Fixture()
        var simctl = FakeSimctl(devices: [FakeDevice(udid: "GONE", name: "iPhone 12", available: false)])
        let item = try #require(await CleanupEngine(env: fixture.environment(simctl: simctl)).scan().item("simulators.unavailable.GONE"))

        simctl.devices[0].available = true
        let runner = simctl.runner()
        let report = await CleanupEngine(env: fixture.environment(simctl: simctl, runner: runner)).clean([.init(item: item, action: item.defaultAction)])
        guard case .skipped(let reason) = report.entries.first?.outcome else { Issue.record("It would have deleted a working simulator"); return }
        #expect(reason.contains("runtime is installed again"))
    }

    @Test func aLoginItemWhoseAppIsBackIsKept() async throws {
        let fixture = try Fixture()
        let program = fixture.url("Applications/Back.app/Contents/MacOS/back")
        for name in ["com.back.agent", "com.gone.agent"] {
            let path = name == "com.back.agent" ? program.path : fixture.url("Applications/Gone.app/gone").path
            let data = try PropertyListSerialization.data(fromPropertyList: ["Label": name, "Program": path], format: .xml, options: 0)
            try FileManager.default.createDirectory(at: fixture.url("Library/LaunchAgents"), withIntermediateDirectories: true)
            try data.write(to: fixture.url("Library/LaunchAgents/\(name).plist"))
        }
        let engine = CleanupEngine(env: fixture.environment())
        let item = try #require(await engine.scan().item(BrokenLoginItemsScanner.itemID))
        #expect(item.defaultAction.operation.paths.count == 2)

        try fixture.file("Applications/Back.app/Contents/MacOS/back")
        _ = await engine.clean([.init(item: item, action: item.defaultAction)])
        #expect(fixture.exists("Library/LaunchAgents/com.back.agent.plist"), "Its app is back, so it's needed")
        #expect(!fixture.exists("Library/LaunchAgents/com.gone.agent.plist"))
    }

    @Test func aQuickScanDoesNotMeasureTheTrash() async throws {
        let fixture = try Fixture()
        try fixture.file(".Trash/old.zip", bytes: 50_000)
        try fixture.file(chrome, bytes: 20_000)
        var context = await fixture.context(fixture.environment())
        #expect(GeneralScanner.scan(context).item("general.trash") != nil)
        context.settings.scope = .quick
        let quick = GeneralScanner.scan(context)
        #expect(quick.item("general.trash") == nil && quick.item("general.browserCaches") != nil)
    }

    /// Swift's shared threads stay free for the menu bar's readings and the fan heat check.
    @Test func foldersAreWalkedOnTheirOwnThreadsAFewAtATime() async {
        final class Count: @unchecked Sendable {
            private let lock = NSLock(); private var now = 0; private(set) var most = 0; private(set) var names: Set<String> = []
            func enter() { lock.withLock { now += 1; most = max(most, now); names.insert(OperationQueue.current?.name ?? "shared") } }
            func leave() { lock.withLock { now -= 1 } }
        }
        let count = Count()
        await withTaskExecutorPreference(FolderWalkExecutor(width: 3)) {
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<12 { group.addTask { count.enter(); usleep(4_000); count.leave() } }
            }
        }
        #expect(count.most <= 3 && count.names == ["CachePop.folderWalks"])
    }
}

@Suite("December audit: Duplicates", .serialized)
struct DecemberAuditDuplicatesTests {
    @Test func twoReceiptsThatDifferInOneLineAreNotTheSamePhoto() async throws {
        let fixture = try Fixture()
        let first = try receipt(fixture.url("Desktop/Screenshot 1.png"), amount: "4,500.00")
        let second = try receipt(fixture.url("Desktop/Screenshot 2.png"), amount: "4,800.00")
        #expect(await find([first, second]).isEmpty, "One digit apart is a different payment")

        let saved = try receipt(fixture.url("Downloads/Screenshot 1.jpg"), amount: "4,500.00", type: "public.jpeg", quality: 0.6, scale: 0.5)
        let sets = await find([first, second, saved])
        #expect(sets.count == 1 && Set(sets[0].files.map(\.name)) == ["Screenshot 1.png", "Screenshot 1.jpg"], "Saved smaller, it's still a copy")
    }

    @Test func whiteDrawingsOnAClearBackgroundDoNotAllMatch() async throws {
        let fixture = try Fixture()
        let first = try picture(fixture.url("Pictures/logo-a.png")) { $0.setFillColor(.white); $0.fillEllipse(in: CGRect(x: 100, y: 100, width: 300, height: 300)) }
        let second = try picture(fixture.url("Pictures/logo-b.png")) { $0.setFillColor(.white); $0.fill(CGRect(x: 500, y: 50, width: 120, height: 400)) }
        #expect(await find([first, second]).isEmpty)
    }

    @Test func aCopyWithoutADateDoesNotJoinTwoDifferentShots() async throws {
        let fixture = try Fixture()
        func scene(_ context: CGContext) {
            context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.8, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 800, height: 500))
            context.setFillColor(CGColor(red: 0.9, green: 0.8, blue: 0.4, alpha: 1)); context.fillEllipse(in: CGRect(x: 500, y: 250, width: 150, height: 150))
        }
        let first = try picture(fixture.url("Pictures/IMG_5243.jpg"), type: "public.jpeg", taken: "2026:03:01 10:00:00", draw: scene)
        let next = try picture(fixture.url("Pictures/IMG_5244.jpg"), type: "public.jpeg", taken: "2026:03:01 10:00:01", draw: scene)
        let shared = try picture(fixture.url("Downloads/Beach.png"), draw: scene)

        let sets = await find([first, next, shared])

        #expect(sets.count <= 1)
        let names = Set(sets.first?.files.map(\.name) ?? [])
        #expect(!(names.contains("IMG_5243.jpg") && names.contains("IMG_5244.jpg")), "Two shots taken a second apart")
    }

    @Test func leasesThatDifferOnAPageInTheMiddleAreNotTheSameDocument() async throws {
        let fixture = try Fixture()
        let pages = (1...8).map { "Page \($0) of the lease between the landlord and the tenant for the flat." }
        var changed = pages
        changed[2] = "Page 3 now says that the rent goes up by ten percent each year of the lease."
        let first = try pdf(fixture.url("Documents/Lease.pdf"), pages: pages, title: "a")
        let same = try pdf(fixture.url("Documents/Lease again.pdf"), pages: pages, title: "b")
        let other = try pdf(fixture.url("Documents/Lease 2.pdf"), pages: changed, title: "c")

        let sets = await find([first, same, other])
        #expect(sets.count == 1 && Set(sets[0].files.map(\.name)) == ["Lease.pdf", "Lease again.pdf"])
    }

    @Test func aFormFilledInForTwoPeopleIsTwoDocuments() async throws {
        let fixture = try Fixture()
        let blank = try pdf(fixture.url("form.pdf"), pages: ["Application form for a library card. Write your full name in the box below."], title: "form")
        func filled(_ name: String) throws -> URL {
            let document = try #require(PDFDocument(url: blank))
            let field = PDFAnnotation(bounds: CGRect(x: 40, y: 600, width: 200, height: 20), forType: .widget, withProperties: nil)
            field.widgetFieldType = .text
            field.fieldName = "name"
            field.widgetStringValue = name
            document.page(at: 0)?.addAnnotation(field)
            let url = fixture.url("Documents/\(name).pdf")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try #require(document.write(to: url))
            return url
        }
        #expect(await find([try filled("Asha"), try filled("Vikram")]).isEmpty)
    }

    /// Reading a picture is the slow part, so one that nothing could be a copy of isn't read,
    /// and the free checks come before the costly one.
    @Test func onlyPossibleCopiesAreCompared() {
        let items = [(1.0, "a"), (1.01, "a"), (1.01, "b"), (2.0, "a")]
        let possible = LikelyCopies.withPossiblePartner(items, by: \.0, reach: { $0 * 1.03 }) { $0.1 == $1.1 }
        #expect(possible.map(\.0) == [1.0, 1.01] && possible.allSatisfy { $0.1 == "a" })

        var compared = 0
        let groups = LikelyCopies.groups(items, by: \.0, reach: { $0 * 1.03 }, mayMatch: { $0.1 == $1.1 }) { _, _ in compared += 1; return true }
        #expect(compared == 1 && groups.count == 1)
    }

    @Test func filesThatAreNotReallyPDFsAreLeftOut() async throws {
        let fixture = try Fixture()
        let broken = try (1...3).map { try fixture.file("Downloads/part \($0).pdf", bytes: 12_000 + $0) }
        #expect(await find(broken).isEmpty)
    }

    @Test func typeScriptIsNotAVideo() {
        #expect(!LargeFilesScanner.isDuplicateKind(URL(fileURLWithPath: "/a/index.ts")))
        #expect(LargeFilesScanner.isDuplicateKind(URL(fileURLWithPath: "/a/clip.mov")))
    }

    // MARK: Files

    private func find(_ urls: [URL]) async -> [DuplicateSet] {
        await LikelyCopies.find(in: urls.map { url in
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            return FoundFile(url: url, size: size, modified: Date(), identity: FileReviewIdentity.read(url))
        }, identical: [])
    }

    private func receipt(_ url: URL, amount: String, type: String = "public.png", quality: Double = 1, scale: Double = 1) throws -> URL {
        try picture(url, width: 1_600, height: 1_200, type: type, quality: quality, scale: scale) { context in
            context.setFillColor(.white); context.fill(CGRect(x: 0, y: 0, width: 1_600, height: 1_200))
            context.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1)); context.fill(CGRect(x: 0, y: 1_130, width: 1_600, height: 70))
            for (index, line) in ["Payment confirmation", "Paid to: Asha Raman", "Amount: \(amount)", "Status: Completed"].enumerated() {
                let text = NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 34),
                                                                         NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor.black])
                context.textPosition = CGPoint(x: 120, y: 1_040 - index * 120)
                CTLineDraw(CTLineCreateWithAttributedString(text), context)
            }
        }
    }

    private func picture(_ url: URL, width: Int = 800, height: Int = 500, type: String = "public.png", taken: String? = nil,
                         quality: Double = 1, scale: Double = 1, draw: (CGContext) -> Void) throws -> URL {
        let context = try #require(CGContext(data: nil, width: Int(Double(width) * scale), height: Int(Double(height) * scale), bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: scale, y: scale)
        draw(context)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let taken { properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: taken] }
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return url
    }

    private func pdf(_ url: URL, pages: [String], title: String) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextTitle: title] as CFDictionary))
        for page in pages {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 40, y: 700)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: page, attributes: [.font: NSFont.systemFont(ofSize: 9)])), context)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }
}

@Suite("December audit: monitoring")
struct DecemberAuditMonitoringTests {
    @Test func trafficDuringCachePopsOwnPauseCountsAndOtherGapsDoNot() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 13))!
        func history(maximumGap: TimeInterval) -> ByteCounters {
            var history = NetworkUsageHistory()
            history.record(reading(1_000), at: start, calendar: calendar)
            history.record(reading(21_000), at: start.addingTimeInterval(7_200), calendar: calendar, maximumGap: maximumGap)
            return history.today(at: start, calendar: calendar)
        }
        #expect(history(maximumGap: NetworkUsageHistory.longestPause).read == 20_000)
        #expect(history(maximumGap: NetworkUsageHistory.longestGap).read == 0)
    }

    @Test @MainActor func theModelCountsWhatWasDownloadedWhileTheDisplaySlept() async {
        var now = Date(timeIntervalSince1970: 1_797_000_000)
        let center = NotificationCenter()
        let model = SystemMonitorViewModel(sampler: StillSampler(),
                                           processor: ProcessorIdentity(name: "Fixture", performanceCores: 1, efficiencyCores: 1, topology: [:]),
                                           processApplications: NoControl(), now: { now }, workspaceNotifications: center)
        model.windowVisibility = { (false, false) }
        model.begin("networkMenuBar")
        defer { model.end("networkMenuBar") }
        var snapshot = SystemSnapshot(hasDetailedReadings: false)
        snapshot.networkReading = reading(1_000)
        model.apply(snapshot)
        center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        for _ in 0..<100 where model.isPresentable { await Task.yield() }
        // The fan heat check goes on meanwhile, and has no traffic to report.
        model.apply(SystemSnapshot(hasDetailedReadings: false))
        now = now.addingTimeInterval(3_600)
        center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        for _ in 0..<100 where !model.isPresentable { await Task.yield() }
        snapshot.networkReading = reading(5_001_000)
        model.apply(snapshot)
        #expect(model.networkUsage.month(at: now).read + model.networkUsage.month(at: now.addingTimeInterval(-3_600)).read >= 5_000_000)
    }

    /// Entering a page restarts the loop, which reads at once: a rate over milliseconds is noise.
    @Test func aReadingRightAfterAnotherRepeatsItsRates() async {
        let sampler = SystemSampler(runner: SilentRunner(), batteryHealthSource: { nil }, environmentSource: { _ in MonitorEnvironment() })
        let first = await sampler.sample(request: MonitorReadRequest(processes: false, details: false))
        let started = Date()
        let second = await sampler.sample(request: MonitorReadRequest(processes: false, details: false))
        guard Date().timeIntervalSince(started) < SystemSampler.shortestInterval / 2 else { return }
        #expect(second.cpu == first.cpu)
    }

    @Test @MainActor func heldFansAreReleasedByAnySensorWhenTheChipIsUnknown() {
        var temperatures = TemperatureSample()
        #expect(FanControlViewModel.heatReading(temperatures) == 0)
        temperatures.sensors = [TemperatureSensor(id: "a", name: "tdie1", group: .other, celsius: 61), TemperatureSensor(id: "b", name: "tdie2", group: .other, celsius: 97)]
        #expect(FanControlViewModel.heatReading(temperatures) == 97)
        temperatures.chip = 70
        #expect(FanControlViewModel.heatReading(temperatures) == 70)
    }

    private func reading(_ bytes: UInt64) -> NetworkReading {
        let counters = ByteCounters(read: bytes, written: 0)
        return NetworkReading(counters: counters, interface: "en0", localAddress: nil, interfaceCounters: ["en0": counters])
    }
}

private actor StillSampler: SystemSampling {
    func sample(includeProcesses: Bool, includeDetails: Bool) async -> SystemSnapshot {
        try? await Task.sleep(for: .seconds(60)); return SystemSnapshot(hasDetailedReadings: false)
    }
}
@MainActor private final class NoControl: ProcessApplicationControlling {
    func canQuit(pid: Int32) -> Bool { false }
    func quit(pid: Int32) {}
    func retainDetails(for processIDs: Set<Int32>) {}
    func releaseDetails() {}
}
private struct SilentRunner: CommandRunning {
    func run(_ command: ToolCommand, timeout: TimeInterval) async throws -> CommandOutput { throw CancellationError() }
}
