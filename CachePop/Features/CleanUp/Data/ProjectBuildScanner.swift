import Foundation

/// Build output that tools leave inside project folders: Xcode derived data kept beside a
/// project, SwiftPM's `.build`, `node_modules`, and Gradle, Cargo and CocoaPods output.
///
/// Projects can be anywhere, including other disks, so nothing here searches a disk. It looks
/// only inside folders already known to hold projects: the ones the user's own tools record
/// (Xcode, Claude Code, Codex and VS Code-based editors) and a few folders in home that are
/// conventionally used for code. A folder is offered for what it is, never for its name alone:
/// `node_modules` needs a `package.json` beside it, and derived data has to look like derived
/// data all the way through. A folder that also holds anything else (a disk image, a saved
/// log) is never offered whole; only the recognised parts inside it are.
///
/// Everything is offered unticked and only ever moved to the Trash. `PathSafety` asks
/// `kind(of:)` again right before each folder is moved.
nonisolated enum ProjectBuildScanner {
    nonisolated enum Kind: String, Sendable, CaseIterable {
        case derivedData
        case sourcePackages
        case swiftPM
        case nodeModules
        case nextJS
        case turbo
        case gradleBuild
        case gradleCache
        case pods
        case cargo

        var title: String {
            switch self {
            case .derivedData:    "Xcode derived data"
            case .sourcePackages: "Swift package checkouts"
            case .swiftPM:        "Swift package build"
            case .nodeModules:    "node_modules"
            case .nextJS:         "Next.js build"
            case .turbo:          "Turborepo cache"
            case .gradleBuild:    "Gradle build"
            case .gradleCache:    "Gradle project cache"
            case .pods:           "CocoaPods"
            case .cargo:          "Cargo build"
            }
        }
    }

    /// One folder to move, and what it is.
    nonisolated struct Found: Sendable, Equatable {
        let url: URL
        let kind: Kind
    }

    // MARK: Limits

    /// How far below a project folder to look. Derived data in a custom location is usually
    /// one or two folders down ("build/TestDerivedData").
    static let maximumDepth = 5
    /// Folders listed per scan, so a huge tree can't hold the scan up.
    static let folderBudget = 30_000

    /// Folders in home that conventionally hold code. None of them is one macOS asks about.
    static let conventionalFolders = ["Developer", "Projects", "Code", "dev", "src", "GitHub", "Workspace", "repos", "git", "Sites"]

    /// Folders macOS asks about before an app may read them. Projects inside them are only
    /// looked at with Full Disk Access, so a scan never raises that question by itself.
    static let askedAboutFolders = ["Desktop", "Documents", "Downloads"]

    // MARK: Recognising build output

    /// Folders Xcode makes inside derived data, and inside a project's own build folder.
    static let derivedDataFolders: Set<String> = [
        "Build", "Index.noindex", "Index", "Logs", "ModuleCache.noindex", "SDKStatCaches.noindex",
        "SourcePackages", "CompilationCache.noindex", "SymbolCache.noindex", "TextIndex", "TestResults",
        "SDKExplicitPrecompiledModules", "ExplicitPrecompiledModules", "SwiftExplicitPrecompiledModules",
        "EagerLinkingTBDs", "SharedPrecompiledHeaders", "XCBuildData", "PackageFrameworks"
    ]

    /// Files Xcode keeps beside those folders. They never count as something to move.
    static let derivedDataFiles: Set<String> = [
        "info.plist", "scm.plist", ".DS_Store", "OpenQuickly-ReferencedFrameworks.index-v1"
    ]

    /// The platform a build products folder is named after: "Debug-iphonesimulator".
    static let productPlatforms: Set<String> = [
        "iphoneos", "iphonesimulator", "watchos", "watchsimulator", "appletvos", "appletvsimulator",
        "xros", "xrsimulator", "maccatalyst", "macosx"
    ]

    /// Folders SwiftPM makes where it's told to keep package checkouts.
    static let sourcePackageNames: Set<String> = ["checkouts", "repositories", "artifacts", "workspace-state.json", ".DS_Store"]

    /// Never looked inside: other tools' data, and packages that only look like folders.
    static let skippedFolders: Set<String> = ["node_modules", "Pods", "Carthage", "vendor", "venv", "Library"]
    static let packageExtensions: Set<String> = [
        "app", "xcodeproj", "xcworkspace", "xcarchive", "framework", "xcframework", "bundle",
        "photoslibrary", "xcassets", "lproj", "playground", "appex", "kext", "plugin"
    ]

    /// What kind of build output `url` is, or nil when it isn't recognisably any. Used by the
    /// scan, and again by `PathSafety` right before a folder is moved to the Trash.
    static func kind(of url: URL) -> Kind? {
        guard url.isFileURL, !url.pathComponents.contains(".."), isRealDirectory(url) else { return nil }
        let folder = canonical(url)
        guard isAllowedLocation(folder) else { return nil }
        return kind(ofFolder: folder, parentHasEvidence: nil)
    }

    /// `parentHasEvidence` saves looking the parent up again for each of its folders.
    private static func kind(ofFolder folder: URL, parentHasEvidence: Bool?) -> Kind? {
        let name = folder.lastPathComponent
        let parent = folder.deletingLastPathComponent()
        switch name {
        case "node_modules":
            return has("package.json", in: parent) ? .nodeModules : nil
        case ".build":
            return has("Package.swift", in: parent) ? .swiftPM : nil
        case ".next":
            return has("package.json", in: parent) ? .nextJS : nil
        case ".turbo":
            return has("package.json", in: parent) || has("turbo.json", in: parent) ? .turbo : nil
        case "Pods":
            return has("Podfile", in: parent) ? .pods : nil
        case "target":
            // Cargo marks its own output folder; a folder merely named "target" isn't enough.
            guard has("Cargo.toml", in: parent),
                  has("CACHEDIR.TAG", in: folder) || has(".rustc_info.json", in: folder) else { return nil }
            return .cargo
        case ".gradle":
            return isGradleProject(parent) ? .gradleCache : nil
        case "build" where has("build.gradle", in: parent) || has("build.gradle.kts", in: parent):
            return .gradleBuild
        default:
            break
        }
        if isDerivedDataRoot(folder) { return .derivedData }
        if isSourcePackages(folder) { return .sourcePackages }
        // One of Xcode's folders inside a build folder that also holds other things.
        if isDerivedDataFolderName(name), parentHasEvidence ?? hasDerivedDataEvidence(parent) { return .derivedData }
        return nil
    }

    /// Proof that Xcode built into `folder`: its intermediates, its build database, or the
    /// record it writes of which project the derived data belongs to.
    static func hasDerivedDataEvidence(_ folder: URL) -> Bool {
        let manager = FileManager.default
        if manager.isDirectory(folder.appendingPathComponent("Build/Intermediates.noindex")) { return true }
        if manager.isDirectory(folder.appendingPathComponent("XCBuildData")) { return true }
        let info = folder.appendingPathComponent("info.plist")
        return MetadataReader.propertyList(from: info)?["WorkspacePath"] is String
    }

    /// Derived data and nothing else: Xcode built into it, and everything in it is something
    /// Xcode puts there. One unknown file, and it isn't offered whole.
    static func isDerivedDataRoot(_ folder: URL, allowsNested: Bool = true) -> Bool {
        guard hasDerivedDataEvidence(folder) else { return false }
        let children = FileManager.default.children(of: folder)
        guard !children.isEmpty else { return false }
        return children.allSatisfy { child in
            let name = child.lastPathComponent
            if derivedDataFiles.contains(name) { return true }
            guard isRealDirectory(child) else { return false }
            if isDerivedDataFolderName(name) { return true }
            // Builds are often kept one inside another: "Build/DerivedData".
            return allowsNested && (isDerivedDataRoot(child, allowsNested: false) || isSourcePackages(child))
        }
    }

    /// "Build", "Habito.build", "Debug-iphonesimulator", "Release".
    static func isDerivedDataFolderName(_ name: String) -> Bool {
        if derivedDataFolders.contains(name) || name == "Debug" || name == "Release" { return true }
        if name.hasSuffix(".build"), name.count > ".build".count { return true }
        guard let dash = name.lastIndex(of: "-") else { return false }
        return productPlatforms.contains(String(name[name.index(after: dash)...]))
    }

    /// Where SwiftPM was told to keep its checkouts ("-clonedSourcePackagesDirPath").
    static func isSourcePackages(_ folder: URL) -> Bool {
        guard has("workspace-state.json", in: folder) else { return false }
        let names = Set(FileManager.default.children(of: folder).map(\.lastPathComponent))
        return names.contains("workspace-state.json") && names.contains("checkouts") && names.isSubset(of: sourcePackageNames)
    }

    private static func isGradleProject(_ folder: URL) -> Bool {
        ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"].contains { has($0, in: folder) }
    }

    /// Never in the system's or a tool's own folders, however the folder is named there:
    /// npm's own `node_modules` and an editor's extensions look exactly like a project's.
    static func isAllowedLocation(_ folder: URL) -> Bool {
        let path = folder.path
        let parts = folder.pathComponents
        // At least "/Users/me/project/node_modules": never at the top of a home folder or disk.
        guard parts.count >= 5 else { return false }
        for prefix in ["/System/", "/Library/", "/Applications/", "/usr/", "/bin/", "/sbin/", "/opt/", "/cores/", "/etc/"]
        where path.hasPrefix(prefix) {
            return false
        }
        for ancestor in parts.dropFirst().dropLast() {
            let lower = ancestor.lowercased()
            // Hidden folders hold tools' own installs ("~/.nvm", "~/.vscode/extensions").
            if ancestor.hasPrefix(".") || ancestor == "Library" || ancestor == "Applications" { return false }
            if ancestor == "node_modules" || ancestor == "Pods" { return false }
            if let dot = lower.lastIndex(of: "."), packageExtensions.contains(String(lower[lower.index(after: dot)...])) { return false }
        }
        return true
    }

    // MARK: Scan

    /// Whether a process's command line names `folder` or something in it, as a dev server
    /// (`node …/node_modules/.bin/next dev`) or the compiler of a Cargo build (`--out-dir …/target`) does.
    static func mentions(_ commandLine: String, folder: String) -> Bool {
        commandLine.contains(folder + "/") || commandLine.contains(folder + " ") || commandLine.hasSuffix(folder)
    }

    static func scan(_ context: ScanContext) async -> CleanupGroup {
        var visited = Set<String>()
        var budget = folderBudget
        var byProject: [String: (folder: URL, found: [Found])] = [:]

        // Deepest first: a folder reached from a project of its own is searched from there,
        // rather than skipped as too deep below a folder that holds many projects.
        let roots = projectRoots(context).sorted { $0.path.count > $1.path.count }
        for root in roots {
            guard !Task.isCancelled else { break }
            // Below zero: folders were left unlooked at.
            guard budget > 0 else {
                budget = -1
                break
            }
            for found in artefacts(in: root, visited: &visited, budget: &budget) {
                let project = projectFolder(of: found.url, within: root)
                byProject[project.path, default: (project, [])].found.append(found)
            }
        }

        // Measuring is most of the work (a project's derived data can be tens of gigabytes), so
        // the projects are measured side by side.
        let processes = context.processes
        let home = context.env.home
        var items: [CleanupItem] = []
        await withTaskGroup(of: CleanupItem?.self) { group in
            for project in byProject.values {
                group.addTask {
                    let blocked = inUseReason(for: .projectBuilds(folder: project.folder.path), processes: processes)
                    return item(project: project.folder, found: project.found, home: home, blockedReason: blocked)
                }
            }
            for await item in group {
                if let item { items.append(item) }
            }
        }
        // Size first, then name, so the order is the same on every scan.
        items.sort { ($0.sizeBytes, $1.title) > ($1.sizeBytes, $0.title) }
        let notes = budget < 0 ? ["Stopped after \(folderBudget.formatted()) folders, so some projects may be missing."] : []
        return CleanupGroup(kind: .projects, items: items, notes: notes)
    }

    /// Every piece of build output under `root`, without going inside any of them. `budget`
    /// ends below zero when folders were left unlooked at.
    static func artefacts(in root: URL, visited: inout Set<String>, budget: inout Int) -> [Found] {
        var found: [Found] = []
        // A root that is itself build output is someone's working folder, not a project.
        guard kind(of: root) == nil else { return [] }
        var pending: [(folder: URL, depth: Int)] = [(canonical(root), 0)]
        while let (folder, depth) = pending.popLast() {
            guard !Task.isCancelled else { break }
            guard visited.insert(folder.path).inserted else { continue }
            guard budget > 0 else {
                budget = -1
                break
            }
            budget -= 1
            // Each folder's listing goes as soon as it's been looked through. Kept to the end of
            // the search, 4,000 folders' took 50 MB, and there can be 30,000.
            autoreleasepool {
                let evidence = hasDerivedDataEvidence(folder)
                for listed in FileManager.default.children(of: folder) where isRealDirectory(listed) {
                    // Built from the folder's own path: a listing can spell the same place another
                    // way ("/private/var" for "/var"), and everything here is compared by path.
                    let name = listed.lastPathComponent
                    let child = folder.appendingPathComponent(name, isDirectory: true)
                    if isAllowedLocation(child), let kind = kind(ofFolder: child, parentHasEvidence: evidence) {
                        found.append(Found(url: child, kind: kind))
                        continue
                    }
                    guard depth < maximumDepth, !name.hasPrefix("."), !skippedFolders.contains(name),
                          !packageExtensions.contains(child.pathExtension.lowercased()) else { continue }
                    pending.append((child, depth + 1))
                }
            }
        }
        return found
    }

    // MARK: Projects

    /// What marks a folder as the top of a project.
    static let projectMarkers: Set<String> = [
        "Package.swift", "package.json", "Podfile", "Cargo.toml", "settings.gradle", "settings.gradle.kts", "pubspec.yaml"
    ]

    /// The project a piece of build output belongs to: the repository it's in, or else the
    /// nearest folder above it that holds a project file. Never above `root`.
    static func projectFolder(of artefact: URL, within root: URL) -> URL {
        let top = canonical(root).path
        var candidates: [URL] = []
        var folder = artefact.deletingLastPathComponent()
        while folder.path.hasPrefix(top), candidates.count < 8 {
            candidates.append(folder)
            if folder.path == top { break }
            folder.deleteLastPathComponent()
        }
        let manager = FileManager.default
        if let repository = candidates.first(where: { manager.fileExists(atPath: $0.appendingPathComponent(".git").path) }) {
            return repository
        }
        let marked = candidates.first { candidate in
            manager.children(of: candidate).contains {
                projectMarkers.contains($0.lastPathComponent) || ["xcodeproj", "xcworkspace"].contains($0.pathExtension)
            }
        }
        return marked ?? artefact.deletingLastPathComponent()
    }

    /// Folders that hold projects: the conventional ones in home, and every folder a tool has
    /// recorded working in. Only ones that exist, and never a whole home folder or disk.
    static func projectRoots(_ context: ScanContext) -> [URL] {
        let home = context.env.home
        let isOwnHome = home.standardizedFileURL.path == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let readsAskedAboutFolders = !isOwnHome || FullDiskAccessProbe.probeFullDiskAccess()
        let homePath = canonical(home).path

        var candidates = conventionalFolders.map { home.appendingPathComponent($0, isDirectory: true) }
        candidates += xcodeProjects(home: home)
        candidates += ProjectLeftoversScanner.recordedProjects(home: home, shared: context.shared)
            .map { URL(fileURLWithPath: $0, isDirectory: true) }

        var seen = Set<String>()
        return candidates.compactMap { candidate in
            guard !Task.isCancelled, isRealDirectory(candidate) else { return nil }
            let root = canonical(candidate)
            let parts = root.pathComponents
            // Not a disk, a home folder, or anything hidden or belonging to a tool.
            guard parts.count >= 4, root.path != homePath, !(parts.count == 3 && parts[1] == "Users"),
                  !(parts.count == 3 && parts[1] == "Volumes"),
                  !parts.dropFirst().contains(where: { $0.hasPrefix(".") || $0 == "Library" }) else { return nil }
            // A project recorded on an external disk is left alone: only the internal drive is scanned.
            guard context.env.isOnInternalDrive(root) else { return nil }
            if isOwnHome {
                // Scratch folders tools work in, which come and go.
                if ["/private/", "/tmp/", "/var/"].contains(where: root.path.hasPrefix) { return nil }
                let insideAsked = askedAboutFolders.contains { root.path == homePath + "/" + $0 || root.path.hasPrefix(homePath + "/" + $0 + "/") }
                if insideAsked, !readsAskedAboutFolders { return nil }
            }
            return seen.insert(root.path).inserted ? root : nil
        }
    }

    /// The folders of the projects Xcode has built, from the record in each one's derived data.
    static func xcodeProjects(home: URL) -> [URL] {
        let derivedData = home.appendingPathComponent("Library/Developer/Xcode/DerivedData", isDirectory: true)
        return FileManager.default.children(of: derivedData).compactMap { folder in
            guard !Task.isCancelled,
                  let path = MetadataReader.propertyList(from: folder.appendingPathComponent("info.plist"))?["WorkspacePath"] as? String,
                  path.hasPrefix("/") else { return nil }
            var project = URL(fileURLWithPath: path)
            // "App.xcodeproj/project.xcworkspace" and "App.xcworkspace" both sit in the project folder.
            while ["xcodeproj", "xcworkspace"].contains(project.pathExtension) { project.deleteLastPathComponent() }
            return project
        }
    }

    // MARK: Items

    static func item(project: URL, found: [Found], home: URL, blockedReason: String?) -> CleanupItem? {
        // Xcode's folders inside one mixed build folder are one line: "build".
        var groups: [String: (title: String, kind: Kind, urls: [URL])] = [:]
        for artefact in found {
            let isPart = artefact.kind == .derivedData && !isDerivedDataRoot(artefact.url)
                && isDerivedDataFolderName(artefact.url.lastPathComponent)
            let shown = isPart ? artefact.url.deletingLastPathComponent() : artefact.url
            groups[shown.path, default: (relativePath(of: shown, in: project), artefact.kind, [])].urls.append(artefact.url)
        }

        var entries: [CleanupEntry] = []
        var total = SizeInfo.zero
        var kinds: [Kind] = []
        for group in groups.values {
            guard !Task.isCancelled else { return nil }
            let urls = inMovingOrder(group.urls)
            let size = DirectorySizer.size(ofAll: urls)
            guard size.bytes > 0 else { continue }
            total = total + size
            if !kinds.contains(group.kind) { kinds.append(group.kind) }
            entries.append(CleanupEntry(
                id: urls[0].path,
                title: group.title,
                detail: ([group.kind.title] + urls.map(\.path)).joined(separator: "\n"),
                sizeBytes: size.bytes,
                operations: ["trash": .moveToTrash(urls)],
                location: urls.count == 1 ? urls[0] : urls[0].deletingLastPathComponent()
            ))
        }
        guard total.bytes > 0, !entries.isEmpty else { return nil }
        entries.sort { ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0) }

        let names = Kind.allCases.filter(kinds.contains).map(\.title)
        return CleanupItem(
            id: "projects.\(project.path)",
            group: .projects,
            title: project.lastPathComponent,
            explanation: "Build output inside this project folder. Your tools make it again the next time you build or install packages, which can take a while for a large project. Your source files aren't touched.",
            detail: [names.joined(separator: ", "), shortPath(project, home: home)].joined(separator: " · "),
            sizeBytes: total.bytes,
            sizeIsUpperBound: total.hasSharedFiles,
            actions: [CleanupAction(
                id: "trash",
                title: "Move to Trash",
                operation: .moveToTrash(entries.flatMap { entry -> [URL] in
                    if case .moveToTrash(let urls)? = entry.operations["trash"] { return urls }
                    return []
                }),
                regeneration: .movedToTrash,
                explanation: "Moved to the Trash, so you can put it back. Space is freed when the Trash is emptied."
            )],
            isRecommended: false,
            blockedReason: blockedReason,
            inUseCheck: .projectBuilds(folder: project.path),
            entries: entries
        )
    }

    /// Xcode's folders in a mixed build folder are recognised by the proof beside them, so the
    /// two folders that are that proof ("Build" and "XCBuildData") have to be moved last.
    static func inMovingOrder(_ urls: [URL]) -> [URL] {
        func rank(_ url: URL) -> Int {
            switch url.lastPathComponent {
            case "Build": 2
            case "XCBuildData": 1
            default: 0
            }
        }
        return urls.sorted { (rank($0), $0.path) < (rank($1), $1.path) }
    }

    /// "build/TestDerivedData", or the folder's own name when it isn't inside the project.
    static func relativePath(of folder: URL, in project: URL) -> String {
        let prefix = project.path + "/"
        return folder.path.hasPrefix(prefix) ? String(folder.path.dropFirst(prefix.count)) : folder.lastPathComponent
    }

    /// "~/Code/App" for a project in home, the full path otherwise.
    static func shortPath(_ url: URL, home: URL) -> String {
        let homePath = canonical(home).path
        return url.path.hasPrefix(homePath + "/") ? "~" + url.path.dropFirst(homePath.count) : url.path
    }

    // MARK: Helpers

    /// One spelling for each place, with links followed, so that paths can be compared.
    static func canonical(_ url: URL) -> URL {
        URL(fileURLWithPath: PathSafety.canonicalPath(url) ?? url.standardizedFileURL.path, isDirectory: true)
    }

    private static func has(_ name: String, in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    private static func isRealDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
}
