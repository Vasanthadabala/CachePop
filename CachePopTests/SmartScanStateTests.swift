import Foundation
import Testing
@testable import CachePop

/// Finds what it's given, reports apps opening or quitting when told, and cleans with one outcome.
private final class FakeQuickEngine: CleanupServicing, @unchecked Sendable {
    private let lock = NSLock()
    private let found: CleanupScanResult
    private var refreshed: CleanupScanResult?
    private var outcome: CleanupOutcome

    init(found: CleanupScanResult, outcome: CleanupOutcome = .removed(bytes: 1)) {
        self.found = found
        self.outcome = outcome
    }

    func appsChanged(to result: CleanupScanResult) { lock.withLock { refreshed = result } }
    func cleans(with outcome: CleanupOutcome) { lock.withLock { self.outcome = outcome } }

    func scan(settings: CleanupSettings, onGroup: @escaping @Sendable (CleanupGroup) async -> Void) async -> CleanupScanResult {
        found
    }
    func refreshRunningApps(in result: CleanupScanResult) async -> CleanupScanResult {
        lock.withLock { refreshed } ?? result
    }
    func clean(_ selections: [CleanupSelection], neverClean: NeverCleanList,
               onProgress: @escaping @Sendable (Int, CleanupItem) async -> Void) async -> CleanupReport {
        let outcome = lock.withLock { self.outcome }
        return CleanupReport(entries: selections.map { CleanupItemReport(item: $0.item, action: $0.action, outcome: outcome) })
    }
}

/// What Smart Scan shows as apps open and quit, when Clean Up scans everything, and after a clean.
@Suite("Smart Scan: state around scans and cleans")
@MainActor
struct SmartScanStateTests {
    private func item(_ id: String, bytes: Int64, blockedReason: String? = nil, isWebCache: Bool = false) -> CleanupItem {
        CleanupItem(id: id, group: .general, title: id, explanation: "", sizeBytes: bytes,
                    actions: [CleanupAction(id: "delete", title: "Delete", operation: .deleteContents([]),
                                            regeneration: .automatic, explanation: "")],
                    isRecommended: true, blockedReason: blockedReason, isWebCache: isWebCache)
    }

    private func found(_ items: CleanupItem...) -> CleanupScanResult {
        CleanupScanResult(groups: [CleanupGroup(kind: .general, items: items)])
    }

    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<400 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(predicate(), "It did not get that far.")
    }

    @Test func cleanUpsScanOfEverythingIsNotSmartScans() async throws {
        let cleanUp = CleanUpViewModel(engine: FakeQuickEngine(found: found(item("general.appCaches", bytes: 400))))
        let scan = SmartScanViewModel(cleanUp: cleanUp)

        cleanUp.scan()
        #expect(cleanUp.phase == .scanning && scan.phase == .idle, "The sidebar doesn't say Smart Scan is scanning")
        scan.scan()
        #expect(cleanUp.scope == .everything, "A quick scan doesn't replace Clean Up's own")
        try await waitFor { cleanUp.phase == .review }
        #expect(scan.phase == .idle && scan.tiles.allSatisfy { $0.state == .waiting })

        scan.scan()
        #expect(cleanUp.scope == .quick && scan.phase == .scanning)
        try await waitFor { scan.phase == .results }
        #expect(scan.safeToCleanBytes == 400)
    }

    @Test func rowsLockedByAnOpenAppUnlockWhenItQuits() async throws {
        let open = item("general.safariCache", bytes: 500, blockedReason: "Safari is open. Quit it to clean this.", isWebCache: true)
        let engine = FakeQuickEngine(found: found(open))
        let cleanUp = CleanUpViewModel(engine: engine)
        let scan = SmartScanViewModel(cleanUp: cleanUp)
        scan.scan()
        try await waitFor { scan.phase == .results }

        #expect(scan.lockedCount == 1 && scan.junkFoundBytes == 0 && scan.safeToCleanBytes == 0)
        #expect(scan.tiles.first { $0.id == "web" }?.state == .locked)

        var quit = open
        quit.blockedReason = nil
        engine.appsChanged(to: found(quit))
        // What the page asks for when an app quits.
        await cleanUp.refreshRunningApps()
        #expect(scan.lockedCount == 0 && scan.junkFoundBytes == 500)
        let web = try #require(scan.tiles.first { $0.id == "web" })
        #expect(web.state == .found && web.selection == .off, "Unlocked, but not ticked")
    }

    @Test func afterACleanTheTicksAreForReadingAndSkipsAreCounted() async throws {
        let engine = FakeQuickEngine(found: found(item("general.appCaches", bytes: 400)),
                                outcome: .skipped(reason: "Changed since the scan."))
        let cleanUp = CleanUpViewModel(engine: engine)
        let scan = SmartScanViewModel(cleanUp: cleanUp)
        scan.scan()
        try await waitFor { scan.phase == .results }
        #expect(scan.canChoose)

        cleanUp.requestClean()
        cleanUp.confirmClean()
        #expect(scan.phase == .cleaning && !scan.canChoose)
        try await waitFor { scan.phase == .done }
        #expect(!scan.canChoose)
        #expect(scan.removedNothing && scan.skippedCount == 1 && scan.failedCount == 0)
        // A tile still opens, but a tick there changes nothing now.
        let cleaned = try #require(cleanUp.result.allItems.first)
        cleanUp.setSelected(cleaned, false)
        #expect(cleanUp.isSelected(cleaned))

        scan.startOver()
        engine.cleans(with: .removed(bytes: 400))
        scan.scan()
        try await waitFor { scan.phase == .results }
        cleanUp.requestClean()
        cleanUp.confirmClean()
        try await waitFor { scan.phase == .done }
        #expect(!scan.removedNothing && scan.skippedCount == 0 && scan.failedCount == 0)

        scan.startOver()
        engine.cleans(with: .failed(message: "Couldn't delete it.", removedBytes: 0))
        scan.scan()
        try await waitFor { scan.phase == .results }
        cleanUp.requestClean()
        cleanUp.confirmClean()
        try await waitFor { scan.phase == .done }
        #expect(scan.removedNothing && scan.failedCount == 1)
    }
}
