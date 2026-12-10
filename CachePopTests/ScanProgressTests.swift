import Foundation
import Testing
@testable import CachePop

/// The percentage in the middle of Smart Scan's and Login Items' rings.
@Suite("Scan progress", .serialized)
@MainActor
struct ScanProgressTests {
    @Test func aReporterSendsEachWholePercentOnceAndNeverGoesBack() {
        let sent = Sent()
        let reporter = ScanProgressReporter { sent.append($0) }
        for fraction in [0.001, 0.004, 0.25, 0.251, 0.2, 0.5, 1.2] { reporter.report(fraction) }
        #expect(sent.values == [0, 0.25, 0.5, 1])
    }

    @Test func aQuickScanClimbsToAHundredPercent() async throws {
        let fixture = try Fixture()
        _ = try fixture.file("Library/Caches/com.example.one/data", bytes: 200_000)
        _ = try fixture.file("Library/Caches/com.example.two/data", bytes: 300_000)
        _ = try fixture.file("Library/Logs/old.log", bytes: 50_000, modified: Date().addingTimeInterval(-40 * 86_400))
        var settings = CleanupSettings.standard
        settings.scope = .quick
        let sent = Sent()

        let result = await CleanupEngine(env: fixture.environment())
            .scan(settings: settings, onProgress: { sent.append($0) }, onGroup: { _ in })

        #expect(!result.allItems.isEmpty)
        let values = sent.values
        #expect((values.first ?? 1) < 0.1 && values.last == 1, "Starts near nothing and ends full: \(values)")
        #expect(values == values.sorted() && Set(values).count == values.count, "Only forward, each step once")
        #expect(values.count >= 5, "Moves in steps, not straight from nothing to full")
    }

    @Test func smartScansRingStartsEmptyAndEndsFull() async throws {
        let fixture = try Fixture()
        _ = try fixture.file("Library/Caches/com.example.app/data", bytes: 400_000)
        let model = CleanUpViewModel(engine: CleanupEngine(env: fixture.environment()))
        let scan = SmartScanViewModel(cleanUp: model)

        scan.scan()
        #expect(scan.phase == .scanning && scan.scanProgress == 0)
        try await waitUntil { scan.phase == .results }
        #expect(scan.scanProgress == 1)
    }

    @Test func theLoginItemsCheckEndsAtAHundredPercent() async throws {
        let fixture = try Fixture()
        let model = LoginItemsViewModel(control: DemoStartupControl(), home: fixture.home)

        model.scan()
        #expect(model.isScanning && model.scanProgress == 0)
        try await waitUntil { model.hasScanned }
        #expect(model.scanProgress == 1 && !model.isScanning)
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<800 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(predicate(), "It didn't finish.")
    }
}

/// What a reporter sent, in order.
private final class Sent: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Double] = []

    func append(_ value: Double) { lock.withLock { list.append(value) } }
    var values: [Double] { lock.withLock { list } }
}
