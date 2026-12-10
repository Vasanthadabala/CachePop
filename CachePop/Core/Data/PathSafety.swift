import Foundation

/// The last line of defence before anything is removed.
///
/// Every file the cleaner deletes or trashes must be in a known location under the home folder
/// and outside the protected ones (documents, Mail, keychains, Photos…), apart from narrow
/// exceptions for items such as Safari's cache. Paths are canonicalised first, so a symlink or
/// `..` can't smuggle a deletion out of an allowed folder.
///
/// Three exceptions reach outside the home folder:
/// - clang's module cache and other makers' apps' own folders, in the account's cache folder
///   under /var/folders. Delete only.
/// - Reviewed app builds in custom build folders. Trash only.
/// - Build output inside project folders, each identified by what it is. Trash only.
nonisolated enum PathSafety {
    nonisolated enum Mode: Sendable {
        case delete
        case trash
    }

    nonisolated struct Root: Sendable {
        let relativePath: String
        let allowsPermanentDelete: Bool
    }

    /// The ordinary places the cleaner removes files from, relative to the home folder. The
    /// exceptions below allow a few more, each one narrow.
    static let roots: [Root] = [
        Root(relativePath: "Library/Developer/Xcode/DerivedData", allowsPermanentDelete: true),
        Root(relativePath: "Library/Developer/Xcode/iOS DeviceSupport", allowsPermanentDelete: true),
        Root(relativePath: "Library/Developer/Xcode/watchOS DeviceSupport", allowsPermanentDelete: true),
        Root(relativePath: "Library/Developer/Xcode/tvOS DeviceSupport", allowsPermanentDelete: true),
        Root(relativePath: "Library/Developer/Xcode/visionOS DeviceSupport", allowsPermanentDelete: true),
        Root(relativePath: "Library/Developer/Xcode/xrOS DeviceSupport", allowsPermanentDelete: true),
        Root(relativePath: "Library/Developer/Xcode/macOS DeviceSupport", allowsPermanentDelete: true),
        Root(relativePath: "Library/Developer/Xcode/DocumentationCache", allowsPermanentDelete: true),
        // Crash reports Xcode copied from devices (DeviceLogs since Xcode 15).
        Root(relativePath: "Library/Developer/Xcode/DeviceLogs", allowsPermanentDelete: true),
        Root(relativePath: "Library/Developer/Xcode/iOS Device Logs", allowsPermanentDelete: true),
        Root(relativePath: "Library/Developer/Xcode/Archives", allowsPermanentDelete: false),
        Root(relativePath: "Library/Developer/CoreSimulator/Caches", allowsPermanentDelete: true),
        Root(relativePath: "Library/Caches", allowsPermanentDelete: true),
        Root(relativePath: "Library/Logs", allowsPermanentDelete: true),
        Root(relativePath: ".npm", allowsPermanentDelete: true),
        Root(relativePath: ".gradle/caches", allowsPermanentDelete: true),
        Root(relativePath: ".gradle/wrapper/dists", allowsPermanentDelete: true),
        Root(relativePath: ".cache", allowsPermanentDelete: true),
        Root(relativePath: ".cocoapods/repos", allowsPermanentDelete: true),
        Root(relativePath: ".m2/repository", allowsPermanentDelete: true),
        Root(relativePath: ".cargo/registry/cache", allowsPermanentDelete: true),
        Root(relativePath: ".cargo/registry/src", allowsPermanentDelete: true),
        Root(relativePath: ".cargo/git", allowsPermanentDelete: true),
        Root(relativePath: ".yarn/berry/cache", allowsPermanentDelete: true),
        Root(relativePath: "go/pkg/mod", allowsPermanentDelete: true),
        Root(relativePath: ".bun/install/cache", allowsPermanentDelete: true),
        Root(relativePath: ".android/cache", allowsPermanentDelete: true),
        Root(relativePath: ".pub-cache", allowsPermanentDelete: true),
        // Codex's caches only; the rest of ~/.codex (conversations, images) is never touched.
        Root(relativePath: ".codex/cache", allowsPermanentDelete: true),
        Root(relativePath: ".codex/.tmp", allowsPermanentDelete: true),
        Root(relativePath: ".codex/plugins/cache", allowsPermanentDelete: true),
        // Coding tools' conversations, for projects that are gone or untouched for a month, and
        // the images Codex made in them. The user's own, so Trash only.
        Root(relativePath: ".claude/projects", allowsPermanentDelete: false),
        Root(relativePath: ".codex/sessions", allowsPermanentDelete: false),
        Root(relativePath: ".codex/generated_images", allowsPermanentDelete: false),
        Root(relativePath: ".Trash", allowsPermanentDelete: true),
        // Android emulators and the system images they boot from.
        Root(relativePath: ".android/avd", allowsPermanentDelete: true),
        Root(relativePath: "Library/Android/sdk/system-images", allowsPermanentDelete: true),
        // iOS and iPadOS restore files Finder downloaded.
        Root(relativePath: "Library/iTunes/iPhone Software Updates", allowsPermanentDelete: true),
        Root(relativePath: "Library/iTunes/iPad Software Updates", allowsPermanentDelete: true),
        Root(relativePath: "Library/iTunes/iPod Software Updates", allowsPermanentDelete: true),
        // Models downloaded to run on this Mac.
        Root(relativePath: ".ollama/models", allowsPermanentDelete: true),
        Root(relativePath: ".lmstudio/models", allowsPermanentDelete: true),
        // Login items whose program is gone. Trash only, so they can be put back.
        Root(relativePath: "Library/LaunchAgents", allowsPermanentDelete: false),
        // User-visible files are only ever moved to the Trash, never deleted outright.
        Root(relativePath: "Downloads", allowsPermanentDelete: false)
    ]

    /// Folders inside protected places that may still be cleaned, strictly inside.
    static let protectedFolderExceptions: [Root] = [
        // Copies Mail made of attachments you opened; the messages keep the originals.
        Root(relativePath: "Library/Containers/com.apple.mail/Data/Library/Mail Downloads", allowsPermanentDelete: true),
        // Safari's cache, which it keeps in its own container. Nothing else in there.
        Root(relativePath: "Library/Containers/com.apple.Safari/Data/Library/Caches", allowsPermanentDelete: true),
        Root(relativePath: xcodeInstallFiles, allowsPermanentDelete: true)
    ] + macOSContainerCaches.map { Root(relativePath: $0, allowsPermanentDelete: true) }

    /// Copies of apps Xcode installed on devices, kept so the next install sends only changes.
    static let xcodeInstallFiles =
        "Library/Containers/com.apple.CoreDevice.CoreDeviceService/Data/Library/Caches/AppInstallationBinaryDeltas"

    /// Caches macOS keeps in its own containers and builds again by itself. Only these exact
    /// Caches folders: the rest of those containers, and every other Apple container, stays.
    static let macOSContainerCaches: [String] = [
        "com.apple.mediaanalysisd", "com.apple.photoanalysisd", "com.apple.geod",
        "com.apple.AvatarUI.AvatarPickerMemojiPicker"
    ].map { "Library/Containers/\($0)/Data/Library/Caches" }

    /// The cache folder macOS gives each account outside its home (under /var/folders), as the
    /// system reports it. Nil when it can't be read.
    static let darwinUserCacheFolder: URL? = {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count)
        guard length > 0, length <= buffer.count else { return nil }
        return URL(fileURLWithPath: String(cString: buffer), isDirectory: true)
    }()

    /// The compiler's module cache inside that folder. It and other makers' apps' own folders
    /// there are the only places outside the home folder the cleaner may delete from.
    static func clangModuleCache(in userCacheFolder: URL?) -> URL? {
        userCacheFolder?.appendingPathComponent("clang/ModuleCache", isDirectory: true)
    }

    /// True when the canonical `path` is strictly inside the compiler's module cache.
    static func isInsideClangModuleCache(_ path: String, userCacheFolder: URL? = darwinUserCacheFolder) -> Bool {
        guard let folder = clangModuleCache(in: userCacheFolder), let root = fixedFolders.canonicalPath(folder) else { return false }
        return path.hasPrefix(root + "/")
    }

    /// True when the canonical `path` is strictly inside another maker's app's folder in the
    /// account's cache folder ("com.brave.Browser.helper/…"). Apple's folders never qualify:
    /// fonts, icons and the Dock keep theirs there while they run.
    static func isInsideThirdPartyUserCache(_ path: String, userCacheFolder: URL? = darwinUserCacheFolder) -> Bool {
        guard let userCacheFolder, let root = fixedFolders.canonicalPath(userCacheFolder), path.hasPrefix(root + "/") else { return false }
        let parts = path.dropFirst(root.count + 1).split(separator: "/")
        return parts.count >= 2 && isThirdPartyContainer(parts[0].lowercased())
    }

    /// Inside protected folders, exactly one level down: places that hold one app's or one
    /// device's data each. These may only ever be moved to the Trash, and only entries that
    /// look like an app identifier (never Apple's own).
    static let trashOnlyAppDataRoots: [String] = [
        "Library/Application Support", "Library/Containers", "Library/Group Containers",
        "Library/Preferences", "Library/Saved Application State", "Library/HTTPStorages",
        "Library/WebKit"
    ]

    /// Device backups Finder made, one folder per device. Trash only.
    static let deviceBackupsRoot = "Library/Application Support/MobileSync/Backup"

    /// Never touched, even if a cache root somehow pointed inside them.
    static let protectedPaths: [String] = [
        "Documents", "Desktop", "Pictures", "Movies", "Music", "Public",
        "Library/Mail", "Library/Keychains", "Library/Messages", "Library/Photos",
        "Library/Mobile Documents", "Library/CloudStorage", "Library/Application Support",
        "Library/Containers", "Library/Group Containers", "Library/Preferences",
        "Library/Safari", "Library/Cookies", "Library/Accounts",
        ".ssh", ".gnupg", ".config"
    ]

    /// Source and personal-data markers. A path containing one of these is refused even inside
    /// a cache root — a stray project checkout in `~/.cache` must not be deleted. The Trash is
    /// the one exception: what's in it has already been thrown away.
    static let protectedNameFragments: [String] = [
        ".photoslibrary/", ".keychain/", ".keychain-db/", ".git/"
    ]

    /// Android Studio's system directory mixes disposable caches with recovery history.
    /// Unknown children, plugins and LocalHistory are deliberately absent.
    static let androidStudioCacheFolderNames: Set<String> = [
        "caches", "index", "tmp", "compiler", "compile-server", "global-model-cache",
        "lint", "gmaven.index", "sdk_index"
    ]

    /// Returns nil when `target` may be removed in `mode`, otherwise the reason it may not.
    static func violation(for target: URL, mode: Mode, home: URL, appBuildBundleID: String? = nil,
                          isProjectBuild: Bool = false) -> String? {
        // `standardizedFileURL` drops ".." without following links, but the cleaner removes
        // `target` itself, which the system resolves through them: "cache/link/../x" would be
        // checked as "cache/x" yet remove "<link's target>/../x". Refuse such paths outright.
        guard !target.pathComponents.contains("..") else {
            return "Refused an unusual path: \(target.path)"
        }
        let standardized = target.standardizedFileURL
        let name = standardized.lastPathComponent
        guard !name.isEmpty, name != ".", name != "..", name != "/" else {
            return "Refused an unusual path: \(target.path)"
        }

        // Only a reviewed app-build item may use this exception. Everything else still has to
        // pass the rules below. Never allow permanent deletion here.
        if let appBuildBundleID {
            guard mode == .trash, AppBuildScanner.isDisposableBuild(target, expectedBundleID: appBuildBundleID) else {
                return "\(name) is no longer a disposable app build. Scan again before cleaning it."
            }
            return nil
        }

        // Only an item from the project builds scan may use this exception, and the folder has
        // to be build output still: a project may have changed since the scan. Trash only.
        if isProjectBuild {
            guard mode == .trash, ProjectBuildScanner.kind(of: target) != nil else {
                return "\(name) no longer looks like build output. Scan again before cleaning it."
            }
            return nil
        }

        guard let realHome = fixedFolders.canonicalPath(home),
              let parent = canonicalPath(standardized.deletingLastPathComponent()) else {
            return "\(target.path) no longer exists."
        }

        let fullPath = parent.hasSuffix("/") ? parent + name : parent + "/" + name
        // The account's cache folder isn't in the home folder, so the rules below don't reach
        // it. Only modules the compiler builds again and other makers' apps' caches qualify.
        if mode == .delete, isInsideClangModuleCache(fullPath) || isInsideThirdPartyUserCache(fullPath) {
            let lower = fullPath.lowercased() + "/"
            return protectedNameFragments.contains { lower.contains($0) } ? "\(name) looks like personal data or source code." : nil
        }
        let homePrefix = realHome.lowercased() + "/"
        guard fullPath.lowercased().hasPrefix(homePrefix) else {
            return "\(target.path) is outside your home folder."
        }

        let relative = String(fullPath.dropFirst(homePrefix.count))
        let relativeLower = relative.lowercased()

        if mode == .delete {
            let google = "library/caches/google"
            if relativeLower == google || relativeLower == "library/caches/jetbrains" {
                return "Shared IDE and vendor cache folders are never removed as a whole."
            }
            let parts = relativeLower.split(separator: "/").map(String.init)
            if parts.count >= 4, parts.prefix(3).joined(separator: "/") == google,
               parts[3].hasPrefix("androidstudio"),
               (parts.count < 5 || !androidStudioCacheFolderNames.contains(parts[4])) {
                return "Android Studio's Local History, settings and plugins are kept."
            }
            if parts.count >= 4, parts.prefix(3).joined(separator: "/") == "library/caches/jetbrains",
               (IDECachePolicy.product(for: parts[3]) == nil || parts.count < 5 || !androidStudioCacheFolderNames.contains(parts[4])) {
                return "IDE Local History, settings, plugins and unknown data are kept."
            }
            // Do not follow a cache parent redirected after scanning, even into another
            // otherwise eligible cache. The selected app may differ from the new owner.
            let requestedHome = home.standardizedFileURL.path
            let requested = standardized.path
            if requested.lowercased().hasPrefix(requestedHome.lowercased() + "/") {
                let expected = realHome + requested.dropFirst(requestedHome.count)
                if fullPath.lowercased() != expected.lowercased() {
                    return "The cache location changed. Scan again before cleaning it."
                }
            }
        }

        // What's already in the Trash was thrown away by the user, so emptying it may delete a
        // photo library, keychain or checkout there. Every rule below still applies to it.
        if !relativeLower.hasPrefix(".trash/") {
            for fragment in protectedNameFragments where (relativeLower + "/").contains(fragment) {
                return "\(name) looks like personal data or source code."
            }
        }
        // A checkout itself has no `.git/` in its path, only inside it.
        let cache = ".cache/"
        if mode == .delete, relativeLower.hasPrefix(cache), !relativeLower.dropFirst(cache.count).contains("/"),
           isCheckout(URL(fileURLWithPath: fullPath)) {
            return "\(name) looks like personal data or source code."
        }

        if let exception = protectedFolderExceptions.first(where: { relativeLower.hasPrefix($0.relativePath.lowercased() + "/") }) {
            return mode == .delete && !exception.allowsPermanentDelete ? "\(name) is only ever moved to the Trash." : nil
        }

        if let allowedMode = appSupportException(relativeLower: relativeLower) {
            let supportParts = relative.split(separator: "/").dropFirst(2).map(String.init)
            if let layout = nestedWebCacheLayout(supportParts.map { $0.lowercased() }) {
                let root = URL(fileURLWithPath: realHome).appendingPathComponent(
                    "Library/Application Support/" + supportParts.prefix(layout.rootLength).joined(separator: "/")
                )
                let markers = Set(FileManager.default.children(of: root).map { $0.lastPathComponent.lowercased() })
                guard codeEditorFolderNames.contains(root.lastPathComponent.lowercased()) || !markers.isDisjoint(with: chromiumMarkers) else {
                    return "Couldn't confirm this app's web cache. Scan again before cleaning it."
                }
                if layout.hasProfile {
                    let profile = root.appendingPathComponent(supportParts[layout.rootLength])
                    guard FileManager.default.fileExists(atPath: profile.appendingPathComponent("Preferences").path) else {
                        return "This browser profile changed. Scan again before cleaning it."
                    }
                }
            }
            return mode == .delete && allowedMode == .trash ? "\(name) is only ever moved to the Trash." : nil
        }

        let containerParts = relativeLower.split(separator: "/").map(String.init)
        if containerParts.count >= 7, containerParts[0] == "library", containerParts[1] == "containers",
           isThirdPartyContainer(containerParts[2]), Array(containerParts[3...5]) == ["data", "library", "caches"] {
            return nil
        }

        if let allowed = trashOnlyException(relativeLower: relativeLower, name: name) {
            guard allowed else { return "\(name) belongs to macOS and is never cleaned." }
            return mode == .trash ? nil : "\(name) is only ever moved to the Trash."
        }

        for protected in protectedPaths {
            let protectedLower = protected.lowercased()
            if relativeLower == protectedLower || relativeLower.hasPrefix(protectedLower + "/") {
                return "\(protected) is protected and never cleaned."
            }
        }

        guard let root = roots.first(where: { relativeLower.hasPrefix($0.relativePath.lowercased() + "/") }) else {
            return "\(name) isn't in a location CachePop cleans."
        }

        // What Claude Code remembers about a project, read again in every later session. Only a
        // deleted project's whole folder may go, never the memory of one that's still there.
        let claudeParts = relativeLower.split(separator: "/")
        if claudeParts.count >= 4, claudeParts[0] == ".claude", claudeParts[1] == "projects", claudeParts[3] == "memory" {
            return "Claude Code's memory for a project is never cleaned."
        }

        if mode == .delete, !root.allowsPermanentDelete {
            return "Files in \(root.relativePath) are only ever moved to the Trash."
        }

        return nil
    }

    /// Chromium's cache folders, which web-technology apps (Claude, VS Code, Slack…) keep in
    /// their Application Support folder. Lowercased.
    static let appWebCacheFolderNames: Set<String> = [
        "cache", "code cache", "gpucache", "gpupersistentcache", "dawngraphitecache", "dawnwebgpucache",
        "graphitedawncache", "shadercache", "grshadercache"
    ]

    /// VS Code-based editors' Application Support folders, and their extra cache folders.
    static let codeEditorFolderNames: Set<String> = [
        "code", "code - insiders", "cursor", "windsurf", "antigravity", "vscodium", "kiro", "trae", "void"
    ]
    static let codeEditorCacheFolderNames: Set<String> = ["cacheddata", "cachedextensionvsixs", "cachedprofilesdata"]

    static let chromiumVendorPaths: Set<String> = [
        "google/chrome", "google/chrome canary", "bravesoftware/brave-browser", "arc/user data"
    ]

    /// Files Chromium leaves in an app's folder. An app folder needs one of these before its
    /// "Cache" folder counts as a web cache; a folder merely named Cache isn't enough.
    static let chromiumMarkers: Set<String> = [
        "local storage", "local state", "network persistent state", "preferences", "session storage"
    ]

    static func isChromiumProfile(_ name: String) -> Bool {
        ["default", "guest profile", "system profile"].contains(name)
            || name.range(of: "^profile [0-9]+$", options: .regularExpression) != nil
    }

    static func isThirdPartyContainer(_ id: String) -> Bool {
        id.split(separator: ".").count >= 3 && !id.hasPrefix("com.apple.") && !id.contains("/")
    }

    private static func nestedWebCacheLayout(_ parts: [String]) -> (rootLength: Int, hasProfile: Bool)? {
        for rootLength in [1, 2] where parts.count > rootLength {
            if rootLength == 2, !chromiumVendorPaths.contains(parts.prefix(2).joined(separator: "/")) { continue }
            let tail = Array(parts.dropFirst(rootLength))
            if rootLength == 2, tail.count >= 2, appWebCacheFolderNames.contains(tail[0]) { return (rootLength, false) }
            if tail.count >= 3, isChromiumProfile(tail[0]), appWebCacheFolderNames.contains(tail[1]) { return (rootLength, true) }
        }
        return nil
    }

    /// The few places inside Application Support CachePop may clean, and how:
    /// - inside an app's web cache folder ("Claude/Cache/…"): delete;
    /// - one editor workspace entry ("Code/User/workspaceStorage/<id>"): Trash only;
    /// - inside Google's update downloads ("Google/GoogleUpdater/crx_cache/…"): delete.
    /// nil when none applies. Apple's own folders never qualify.
    static func appSupportException(relativeLower: String) -> Mode? {
        let prefix = "library/application support/"
        guard relativeLower.hasPrefix(prefix) else { return nil }
        let parts = relativeLower.dropFirst(prefix.count).split(separator: "/").map(String.init)
        guard let app = parts.first, !app.hasPrefix("com.apple"), !app.hasPrefix("apple") else { return nil }

        if parts.count >= 3, appWebCacheFolderNames.contains(parts[1]) { return .delete }
        if nestedWebCacheLayout(parts) != nil { return .delete }
        if parts.count >= 3, codeEditorFolderNames.contains(app), codeEditorCacheFolderNames.contains(parts[1]) { return .delete }
        if parts.count == 4, codeEditorFolderNames.contains(app), parts[1] == "user", parts[2] == "workspacestorage" { return .trash }
        if parts.count >= 4, app == "google", parts[1] == "googleupdater", parts[2] == "crx_cache" { return .delete }
        return nil
    }

    /// nil when `relativeLower` isn't directly inside a trash-only root; otherwise whether the
    /// entry may be moved to the Trash.
    private static func trashOnlyException(relativeLower: String, name: String) -> Bool? {
        let backups = deviceBackupsRoot.lowercased() + "/"
        if relativeLower.hasPrefix(backups) {
            return !relativeLower.dropFirst(backups.count).contains("/")
        }
        for root in trashOnlyAppDataRoots {
            let prefix = root.lowercased() + "/"
            guard relativeLower.hasPrefix(prefix), !relativeLower.dropFirst(prefix.count).contains("/") else { continue }
            return looksLikeThirdPartyIdentifier(name)
        }
        return nil
    }

    /// "com.figma.Desktop", "ABCDE12345.com.foo.shared", "com.foo.app.plist" — but not Apple's
    /// own entries or plain names such as "AddressBook".
    static func looksLikeThirdPartyIdentifier(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard !lower.hasPrefix("."), lower.contains("."), !lower.contains("com.apple."),
              !lower.hasPrefix("apple"), !lower.hasPrefix("systemgroup.") else { return false }
        return lower.split(separator: ".").count >= 3
    }

    /// A folder holding Git's data: someone's checkout, whatever it's named and wherever it is.
    static func isCheckout(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path)
    }

    /// `realpath(3)`: resolves symlinks and `..`, and keeps `/private` prefixes consistent.
    static func canonicalPath(_ url: URL) -> String? {
        guard let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The home folder and the account's cache folders, which every check starts from. Looked up
    /// once rather than for each file: a clean can remove tens of thousands, and each lookup
    /// reads every folder on the way (the account's cache folder is eight deep, through a link).
    static let fixedFolders = FixedFolders()

    nonisolated final class FixedFolders: @unchecked Sendable {
        /// Ample for one home and the account's two cache folders. Tests use a home each.
        static let capacity = 16
        private let lock = NSLock()
        private var paths: [String: String] = [:]

        var count: Int { lock.withLock { paths.count } }

        /// `canonicalPath` of `url`, remembered once it exists.
        func canonicalPath(_ url: URL) -> String? {
            let key = url.path
            if let known = lock.withLock({ paths[key] }) { return known }
            guard let resolved = PathSafety.canonicalPath(url) else { return nil }
            lock.withLock {
                if paths.count >= Self.capacity { paths.removeAll() }
                paths[key] = resolved
            }
            return resolved
        }
    }
}
