import Darwin
import Foundation
import Synchronization

/// Where an app keeps files in ~/Library, for "Uninstall completely". Read-only and pure, so
/// tests can run it on a fixture home.
///
/// Every result sits *inside* one of the Library folders below, never one of those folders
/// itself, and never a vendor folder shared by several apps ("Application Support/Google").
nonisolated enum AppLeftovers {
    struct Candidate: Equatable, Sendable {
        let url: URL
        let category: String
        /// Another installed app keeps its data here too, so it starts unticked.
        var isSharedWithAnotherApp = false
    }

    /// Library folders searched, with the label shown for what's found there.
    static let folders: [(path: String, category: String)] = [
        ("Library/Application Support", "Application Support"),
        ("Library/Caches", "Caches"),
        ("Library/Preferences", "Preferences"),
        ("Library/Saved Application State", "Saved State"),
        ("Library/Containers", "Containers"),
        ("Library/Group Containers", "Group Containers"),
        ("Library/HTTPStorages", "HTTP Storage"),
        ("Library/WebKit", "WebKit Data"),
        ("Library/Logs", "Logs"),
        ("Library/LaunchAgents", "Login Item")
    ]

    /// Where one app keeps data under a vendor folder instead of its bundle identifier.
    struct VendorRule: Sendable {
        /// Paths from the home folder. A trailing "*" stands for a version number: the name
        /// must go on with a digit, so "AndroidStudio*" never takes "AndroidStudioPreview2026.1",
        /// which is another app's.
        var paths: [String]
        /// Identifier prefixes (lowercased) of other apps that keep their data in the same
        /// folders. While one of them is installed, what this rule finds starts unticked.
        var sharedWith: [String] = []
        /// Command-line tools and editor extensions that use the same folders, as paths from the
        /// home folder or absolute ones. A trailing "*" matches any name that starts that way
        /// ("openai.chatgpt-*" for every version). While one exists, what this rule finds starts
        /// unticked.
        var sharedWithTools: [String] = []
    }

    /// Where a command-line tool installed by Homebrew, an installer script, npm, Bun or a
    /// Node version manager (nvm, Volta, pnpm, Yarn, asdf, mise, fnm, n) would be. A GUI app
    /// doesn't get the shell's PATH, so the usual places are looked at instead.
    static func commandLocations(_ command: String, npmPackage: String) -> [String] {
        let bins = [
            "/opt/homebrew/bin", "/usr/local/bin", ".local/bin", ".npm-global/bin", ".bun/bin",
            ".nvm/versions/node/*/bin", ".volta/bin", "Library/pnpm", ".local/share/pnpm", ".yarn/bin",
            ".asdf/shims", ".local/share/mise/shims", ".local/share/fnm/node-versions/*/installation/bin",
            "n/bin", ".n/bin"
        ]
        let packages = [
            "/opt/homebrew/lib/node_modules", "/usr/local/lib/node_modules", ".npm-global/lib/node_modules",
            ".nvm/versions/node/*/lib/node_modules", ".volta/tools/image/packages"
        ]
        return bins.map { "\($0)/\(command)" } + packages.map { "\($0)/\(npmPackage)" }
    }

    /// Where an editor extension would be, in VS Code, its Insiders edition, VSCodium, Cursor
    /// or Windsurf.
    static func extensionLocations(_ id: String) -> [String] {
        [".vscode", ".vscode-insiders", ".vscode-oss", ".cursor", ".windsurf"].map { "\($0)/extensions/\(id)-*" }
    }

    /// Where the Codex command and Codex's editor extension would be.
    private static let codexTools = commandLocations("codex", npmPackage: "@openai/codex")
        + extensionLocations("openai.chatgpt")

    /// Where the Claude Code command and its editor extension would be.
    private static let claudeCodeTools = commandLocations("claude", npmPackage: "@anthropic-ai/claude-code")
        + [".claude/local/claude"] + extensionLocations("anthropic.claude-code")

    /// Vendor-folder rules by lowercased bundle identifier.
    static let vendorRules: [String: VendorRule] = {
        var rules: [String: VendorRule] = [
            "com.google.chrome": VendorRule(paths: ["Library/Application Support/Google/Chrome", "Library/Caches/Google/Chrome"]),
            "com.google.chrome.canary": VendorRule(paths: ["Library/Application Support/Google/Chrome Canary", "Library/Caches/Google/Chrome Canary"]),
            "com.brave.browser": VendorRule(paths: ["Library/Application Support/BraveSoftware/Brave-Browser", "Library/Caches/BraveSoftware/Brave-Browser"]),
            "com.microsoft.edgemac": VendorRule(paths: ["Library/Application Support/Microsoft Edge", "Library/Caches/Microsoft Edge"]),
            // Every Firefox edition (Developer Edition, Beta, Nightly) keeps its profiles in the
            // same "Firefox" folder.
            "org.mozilla.firefox": VendorRule(
                paths: ["Library/Application Support/Firefox", "Library/Caches/Firefox"],
                sharedWith: ["org.mozilla.firefox", "org.mozilla.nightly"]
            ),
            "com.google.android.studio": VendorRule(paths: [
                "Library/Application Support/Google/AndroidStudio*",
                "Library/Caches/Google/AndroidStudio*",
                "Library/Logs/Google/AndroidStudio*"
            ]),
            // Apps that keep their data in a folder at the top of the home folder rather than in
            // the Library. Codex's conversations, thread history and settings are in ~/.codex.
            "com.openai.codex": VendorRule(paths: [".codex"], sharedWithTools: codexTools),
            // Claude Code's settings, conversations and memory.
            "com.anthropic.claudefordesktop": VendorRule(paths: [".claude", ".claude.json"], sharedWithTools: claudeCodeTools),
            // Installed extensions, and storage the Insiders edition shares.
            "com.microsoft.vscode": VendorRule(paths: [".vscode", ".vscode-shared"], sharedWith: ["com.microsoft.vscodeinsiders"]),
            // Gemini's own settings stay: other Gemini tools use ~/.gemini too.
            "com.google.antigravity": VendorRule(paths: [".gemini/antigravity"])
        ]
        // JetBrains IDEs keep "JetBrains/IntelliJIdea2026.3" in three Library folders. An older
        // Community edition has its own app ("….ce") but its folders are listed under the main
        // product, so while that edition is installed these start unticked.
        for product in IDECachePolicy.products {
            let paths = ["Application Support", "Caches", "Logs"].map { "Library/\($0)/JetBrains/\(product.folderPrefix)*" }
            rules[product.bundleID, default: VendorRule(paths: [], sharedWith: [product.bundleID + "."])].paths += paths
        }
        return rules
    }()

    /// Folder names several apps share. An app's own name never claims one of these.
    static let sharedVendorNames: Set<String> = [
        "google", "microsoft", "bravesoftware", "jetbrains", "adobe", "mozilla", "apple",
        "openai", "anthropic", "github", "cloudflare", "logs", "caches", "preferences"
    ]

    /// `listings`, when given, keeps each Library folder's entries from one app to the next while
    /// the folder doesn't change; without it every folder is listed afresh.
    static func candidates(bundleID: String, name: String, home: URL, otherBundleIDs: Set<String>,
                           fileManager: FileManager = .default, listings: LibraryListings? = nil) -> [Candidate] {
        let id = bundleID.lowercased()
        let ownName = name.lowercased()
        var found: [Candidate] = []
        var seen = Set<String>()

        func add(_ url: URL, _ category: String, shared: Bool = false) {
            let key = url.standardizedFileURL.path.lowercased()
            guard fileManager.fileExists(atPath: url.path), seen.insert(key).inserted else { return }
            found.append(Candidate(url: url, category: category, isSharedWithAnotherApp: shared))
        }

        // Vendor folders first: a folder the app's own name would claim as well ("Firefox")
        // then keeps the rule's mark that another app shares it.
        if let rule = vendorRules[id] {
            let shared = rule.sharedWith.contains { prefix in
                otherBundleIDs.contains { $0 != id && $0.hasPrefix(prefix) }
            } || rule.sharedWithTools.contains { toolExists($0, home: home, fileManager: fileManager) }
            for pattern in rule.paths {
                guard !Task.isCancelled else { return [] }
                let category = folders.first { pattern.hasPrefix($0.path + "/") }?.category
                    ?? (pattern.hasPrefix("Library/") ? "Application Support" : "Home Folder")
                if pattern.hasSuffix("*") {
                    let prefixURL = home.appendingPathComponent(String(pattern.dropLast()))
                    let parent = prefixURL.deletingLastPathComponent()
                    let start = prefixURL.lastPathComponent.lowercased()
                    for entry in fileManager.children(of: parent) {
                        let entryName = entry.lastPathComponent.lowercased()
                        // The version number must follow at once.
                        guard entryName.hasPrefix(start), let next = entryName.dropFirst(start.count).first,
                              ("0"..."9").contains(next) else { continue }
                        add(entry, category, shared: shared)
                    }
                } else {
                    add(home.appendingPathComponent(pattern), category, shared: shared)
                }
            }
        }

        for folder in folders {
            guard !Task.isCancelled else { return [] }
            let base = home.appendingPathComponent(folder.path, isDirectory: true)
            let entries = listings?.entries(of: base, fileManager: fileManager)
                ?? LibraryListings.list(base, fileManager: fileManager) ?? []
            let inGroupContainers = folder.category == "Group Containers"

            for entry in entries {
                guard !Task.isCancelled else { return [] }
                if !id.isEmpty, belongs(entry.name, to: id, others: otherBundleIDs, inGroupContainers: inGroupContainers) {
                    add(entry.url, folder.category)
                }
            }

            // "Application Support/Obsidian", "Logs/CCleaner": the app's own name, unless that
            // name is a vendor folder other apps use too.
            if !ownName.isEmpty, !ownName.contains("/"), !sharedVendorNames.contains(ownName),
               ["Application Support", "Caches", "Logs"].contains(folder.category),
               let entry = entries.first(where: { $0.name == ownName }) {
                add(entry.url, folder.category)
            }
        }

        return found
    }

    /// Whether a tool in `sharedWithTools` is installed: a path from the home folder or an
    /// absolute one. A "*" at the end of any one folder name matches every name that starts that
    /// way, so ".nvm/versions/node/*/bin/codex" finds the command under any Node version.
    static func toolExists(_ pattern: String, home: URL, fileManager: FileManager = .default) -> Bool {
        let path = pattern.hasPrefix("/") ? pattern : home.appendingPathComponent(pattern).path
        guard path.contains("*") else { return fileManager.fileExists(atPath: path) }
        var current = [URL(fileURLWithPath: "/")]
        for part in path.split(separator: "/").map(String.init) {
            if part.hasSuffix("*") {
                let start = part.dropLast().lowercased()
                current = current.flatMap { folder in
                    fileManager.children(of: folder).filter { $0.lastPathComponent.lowercased().hasPrefix(start) }
                }
            } else {
                current = current.map { $0.appendingPathComponent(part) }
            }
            if current.isEmpty { return false }
        }
        return current.contains { fileManager.fileExists(atPath: $0.path) }
    }

    /// Whether a Library entry is this app's: its identifier exactly, with a file extension
    /// (".plist", ".savedState", ".binarycookies"), or with a further component for a helper
    /// or extension ("…ShipIt", "…Intents") — unless that longer identifier is another
    /// installed app. Group containers may carry a "group." or team-ID prefix.
    static func belongs(_ entryName: String, to bundleID: String, others: Set<String>, inGroupContainers: Bool) -> Bool {
        // Outside group containers a match starts with the identifier itself. Most entries
        // don't, and this runs for every entry of every Library folder for each app.
        guard inGroupContainers || entryName.hasPrefix(bundleID) else { return false }
        var names = [entryName]
        if inGroupContainers {
            if entryName.hasPrefix("group.") { names.append(String(entryName.dropFirst(6))) }
            if let dot = entryName.firstIndex(of: "."), entryName.distance(from: entryName.startIndex, to: dot) == 10 {
                names.append(String(entryName[entryName.index(after: dot)...]))
            }
        }
        // A one-part identifier is too vague to match on.
        guard bundleID.contains(".") else { return false }

        return names.contains { name in
            guard name == bundleID || name.hasPrefix(bundleID + ".") else { return false }
            let rest = name.dropFirst(bundleID.count)
            if rest.isEmpty { return true }
            // Another installed app with a longer identifier owns it.
            return !others.contains { other in
                other.count > bundleID.count && (name == other || name.hasPrefix(other + "."))
            }
        }
    }
}

/// The entries of the Library folders leftovers are looked for in, kept from one app to the
/// next while a folder doesn't change. Measuring every app's Library files listed the same ten
/// folders again for each app: a few thousand entries, hundreds of times over.
///
/// A folder's modification date moves whenever an entry is added, removed or renamed in it, so
/// a listing is reused only while that date is the one read just before the listing was made.
nonisolated final class LibraryListings: Sendable {
    nonisolated struct Entry: Sendable {
        let url: URL
        /// Lowercased, the way names are compared.
        let name: String
    }

    nonisolated private struct Listing: Sendable {
        let seconds: Int
        let nanoseconds: Int
        let entries: [Entry]
    }

    private let listings = Mutex<[String: Listing]>([:])
    private let made = Mutex(0)

    /// How many folders have been listed, rather than taken from what was kept. For tests.
    var listingsMade: Int { made.withLock { $0 } }

    /// `folder`'s entries: the kept ones while the folder hasn't changed, else a new listing.
    func entries(of folder: URL, fileManager: FileManager = .default) -> [Entry] {
        let key = folder.path
        var info = stat()
        // Read before listing: a change made while listing then moves the date past this one,
        // and the next call lists again.
        guard stat(key, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return [] }
        let seconds = info.st_mtimespec.tv_sec, nanoseconds = info.st_mtimespec.tv_nsec
        if let kept = listings.withLock({ $0[key] }), kept.seconds == seconds, kept.nanoseconds == nanoseconds {
            return kept.entries
        }
        made.withLock { $0 += 1 }
        // A folder that couldn't be read isn't kept, so it's tried again next time.
        guard let entries = Self.list(folder, fileManager: fileManager) else { return [] }
        // Nor is one that changed in the last couple of seconds: on a disk that keeps dates to
        // the second, another change in that second wouldn't move the date.
        let changed = Double(seconds) + Double(nanoseconds) / 1_000_000_000
        if Date().timeIntervalSince1970 - changed >= Self.settledAfter {
            listings.withLock { $0[key] = Listing(seconds: seconds, nanoseconds: nanoseconds, entries: entries) }
        }
        return entries
    }

    /// How long a folder has to have stayed unchanged before its listing is kept.
    static let settledAfter: TimeInterval = 2

    /// Lets go of every listing kept.
    func removeAll() { listings.withLock { $0.removeAll() } }

    /// `folder`'s entries, listed now; nil when it can't be read.
    static func list(_ folder: URL, fileManager: FileManager) -> [Entry]? {
        guard let urls = try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: []) else {
            return nil
        }
        return urls.map { Entry(url: $0, name: $0.lastPathComponent.lowercased()) }
    }
}

nonisolated extension NeverCleanList {
    /// The leftover paths this list keeps: one of its folders, inside one, or holding one,
    /// since a folder can't be half moved to the Trash. Looks the listed folders up once.
    func keeps(_ paths: [String]) -> Set<String> {
        guard !folders.isEmpty else { return [] }
        let listed = NeverCleanFolders(self)
        return Set(paths.filter { listed.covers(URL(fileURLWithPath: $0)) })
    }
}
