import Foundation
import Testing
@testable import CachePop

/// Some apps keep their data in a folder at the top of the home folder, not in the Library:
/// uninstalling Codex should find ~/.codex, unless a Codex command or extension still uses it.
@Suite("Apps that keep data in the home folder")
struct AppHomeFolderTests {
    @Test func codexsHomeFolderIsListedWithItsLibraryFiles() throws {
        let fixture = try Fixture()
        try fixture.file(".codex/thread_history_1.sqlite", bytes: 5_000)
        try fixture.file("Library/Caches/com.openai.codex/data", bytes: 100)

        let found = AppLeftovers.candidates(bundleID: "com.openai.codex", name: "ChatGPT", home: fixture.home, otherBundleIDs: [])

        let codex = try #require(found.first { $0.url.lastPathComponent == ".codex" })
        #expect(codex.category == "Home Folder")
        #expect(found.contains { $0.url.lastPathComponent == "com.openai.codex" })
        let commandInstalled = ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"].contains { FileManager.default.fileExists(atPath: $0) }
        if !commandInstalled {
            #expect(!codex.isSharedWithAnotherApp, "Nothing else uses it, so it starts ticked")
        }
    }

    @Test func aCodexEditorExtensionKeepsTheFolderUnticked() throws {
        let fixture = try Fixture()
        try fixture.file(".codex/config.toml", bytes: 100)
        try fixture.dir(".vscode/extensions/openai.chatgpt-26.1.0")

        let found = AppLeftovers.candidates(bundleID: "com.openai.codex", name: "ChatGPT", home: fixture.home, otherBundleIDs: [])

        #expect(found.first { $0.url.lastPathComponent == ".codex" }?.isSharedWithAnotherApp == true)
    }

    @Test func toolsAreFoundByPathAndByNameStart() throws {
        let fixture = try Fixture()
        try fixture.file(".local/bin/claude", bytes: 10)
        try fixture.dir(".cursor/extensions/anthropic.claude-code-2.0.1")

        #expect(AppLeftovers.toolExists(".local/bin/claude", home: fixture.home))
        #expect(AppLeftovers.toolExists(".cursor/extensions/anthropic.claude-code-*", home: fixture.home))
        #expect(!AppLeftovers.toolExists(".vscode/extensions/anthropic.claude-code-*", home: fixture.home))
        #expect(!AppLeftovers.toolExists(".bun/bin/claude", home: fixture.home))
    }

    @Test func anAppWithoutAHomeFolderRuleFindsNothingThere() throws {
        let fixture = try Fixture()
        try fixture.file(".codex/config.toml", bytes: 100)

        let found = AppLeftovers.candidates(bundleID: "com.example.editor", name: "Editor", home: fixture.home, otherBundleIDs: [])

        #expect(!found.contains { $0.category == "Home Folder" })
    }
}

/// The Codex and Claude Code commands are often installed through a Node version manager, where
/// the version is a folder in the middle of the path.
@Suite("Commands installed through version managers")
struct VersionManagerToolTests {
    @Test func aCommandUnderAnyNodeVersionIsFound() throws {
        let fixture = try Fixture()
        try fixture.file(".nvm/versions/node/v22.11.0/bin/codex", bytes: 10)

        #expect(AppLeftovers.toolExists(".nvm/versions/node/*/bin/codex", home: fixture.home))
        #expect(!AppLeftovers.toolExists(".nvm/versions/node/*/bin/claude", home: fixture.home))
    }

    @Test func codexInstalledWithVoltaOrPnpmKeepsItsFolderUnticked() throws {
        for place in [".volta/bin/codex", "Library/pnpm/codex", ".nvm/versions/node/v20.0.0/lib/node_modules/@openai/codex/package.json"] {
            let fixture = try Fixture()
            try fixture.file(".codex/config.toml", bytes: 100)
            try fixture.file(place, bytes: 10)

            let found = AppLeftovers.candidates(bundleID: "com.openai.codex", name: "ChatGPT", home: fixture.home, otherBundleIDs: [])

            #expect(found.first { $0.url.lastPathComponent == ".codex" }?.isSharedWithAnotherApp == true, "Installed at \(place)")
        }
    }

    @Test func everyKnownPlaceIsLookedAt() {
        let places = AppLeftovers.commandLocations("claude", npmPackage: "@anthropic-ai/claude-code")
        for expected in [".volta/bin/claude", ".nvm/versions/node/*/bin/claude", "/opt/homebrew/bin/claude",
                         "/usr/local/lib/node_modules/@anthropic-ai/claude-code", ".asdf/shims/claude"] {
            #expect(places.contains(expected))
        }
        #expect(AppLeftovers.extensionLocations("openai.chatgpt").contains(".cursor/extensions/openai.chatgpt-*"))
    }
}
