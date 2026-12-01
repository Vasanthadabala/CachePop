import Foundation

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
    }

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
            ])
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

    static func candidates(bundleID: String, name: String, home: URL, otherBundleIDs: Set<String>,
                           fileManager: FileManager = .default) -> [Candidate] {
        let id = bundleID.lowercased()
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
            }
            for pattern in rule.paths {
                guard !Task.isCancelled else { return [] }
                let category = folders.first { pattern.hasPrefix($0.path + "/") }?.category ?? "Application Support"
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
            let entries = fileManager.children(of: base)

            for entry in entries {
                guard !Task.isCancelled else { return [] }
                let entryName = entry.lastPathComponent.lowercased()
                if !id.isEmpty, belongs(entryName, to: id, others: otherBundleIDs, inGroupContainers: folder.category == "Group Containers") {
                    add(entry, folder.category)
                }
            }

            // "Application Support/Obsidian", "Logs/CCleaner": the app's own name, unless that
            // name is a vendor folder other apps use too.
            let ownName = name.lowercased()
            if !ownName.isEmpty, !ownName.contains("/"), !sharedVendorNames.contains(ownName),
               ["Application Support", "Caches", "Logs"].contains(folder.category),
               let entry = entries.first(where: { $0.lastPathComponent.lowercased() == ownName }) {
                add(entry, folder.category)
            }
        }

        return found
    }

    /// Whether a Library entry is this app's: its identifier exactly, with a file extension
    /// (".plist", ".savedState", ".binarycookies"), or with a further component for a helper
    /// or extension ("…ShipIt", "…Intents") — unless that longer identifier is another
    /// installed app. Group containers may carry a "group." or team-ID prefix.
    static func belongs(_ entryName: String, to bundleID: String, others: Set<String>, inGroupContainers: Bool) -> Bool {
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
