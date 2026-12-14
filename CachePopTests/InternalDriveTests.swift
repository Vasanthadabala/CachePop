import Foundation
import Testing
@testable import CachePop

/// CachePop only looks through this Mac's internal drive: projects recorded on an external disk,
/// builds on one and folders chosen there are left alone.
@Suite("Only the internal drive is scanned", .serialized)
struct InternalDriveTests {
    @Test func theHomeFolderAndTemporaryFoldersAreOnTheInternalDrive() throws {
        let fixture = try Fixture()
        #expect(InternalDrive.contains(FileManager.default.homeDirectoryForCurrentUser))
        #expect(InternalDrive.contains(fixture.home))
        #expect(InternalDrive.contains(fixture.home.appendingPathComponent("Not/Made/Yet")),
                "A folder that doesn't exist is judged by the nearest one above it that does")
    }

    @Test func aProjectRecordedOnAnotherDriveIsLeftAlone() async throws {
        let fixture = try Fixture()
        for name in ["Shop", "Site"] {
            try fixture.file("Clients/\(name)/package.json", bytes: 100)
            try fixture.file("Clients/\(name)/node_modules/react/index.js", bytes: 30_000)
            let transcript = try JSONSerialization.data(withJSONObject: ["cwd": fixture.url("Clients/\(name)").path])
            try fixture.dir(".claude/projects/-Clients-\(name)")
            try transcript.write(to: fixture.url(".claude/projects/-Clients-\(name)/session.jsonl"))
        }
        var env = fixture.environment()
        env.isOnInternalDrive = { !$0.path.contains("/Clients/Site") }

        let group = await ProjectBuildScanner.scan(await fixture.context(env))

        #expect(group.items.map(\.title) == ["Shop"], "Site is on another drive")
    }

    @Test func largeFilesLeavesAFolderOnAnotherDriveAndSaysSo() throws {
        let fixture = try Fixture()
        try fixture.file("Inside/big.bin", bytes: 3_000)
        try fixture.file("Outside/big.bin", bytes: 3_000)

        let result = LargeFilesScanner.scan(roots: [fixture.url("Inside"), fixture.url("Outside")], largeThreshold: 1_000,
                                            isOnInternalDrive: { !$0.path.contains("/Outside") })

        #expect(result.largeFiles.map { $0.url.deletingLastPathComponent().lastPathComponent } == ["Inside"])
        #expect(result.externalRoots.map(\.lastPathComponent) == ["Outside"])
    }
}
