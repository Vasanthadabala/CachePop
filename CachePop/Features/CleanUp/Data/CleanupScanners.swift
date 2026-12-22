import Foundation

/// What every scanner gets: where home is, what's running, and which tools exist.
nonisolated struct ScanContext: Sendable {
    let env: CleanupEnvironment
    let processes: ProcessSnapshot
    let tools: ToolPaths
    var settings: CleanupSettings = .standard
    /// Where a scan that can say how far it has got reports it (Smart Scan's quick scan).
    var progress: ScanProgressReporter?
    /// What more than one scanner reads, read once for this scan.
    var shared = SharedScanReads()

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// How far the scan has got, from 0 to 1.
    func report(_ fraction: Double) { progress?.report(fraction) }

    /// The installed apps' identifiers. Xcode's extra builds, App caches and deleted apps'
    /// leftovers each need them, and reading them means reading every app's Info.plist.
    func installedBundleIDs() -> Set<String> { shared.installedBundleIDs(env.apps) }
}

/// What several scanners read, read once for a whole scan. They run side by side and ask at
/// about the same time, so the first to ask reads and the others wait for its answer instead of
/// reading it again. A new one comes with each scan, so nothing is kept from one to the next.
nonisolated final class SharedScanReads: @unchecked Sendable {
    private let appsLock = NSLock()
    private var installed: Set<String>?
    private let projectsLock = NSLock()
    /// By folder path. A folder whose transcripts name no folder is kept as nil.
    private var cwds: [String: String?] = [:]
    /// By database path.
    private var codexThreads: [String: [(String, String)]] = [:]

    func installedBundleIDs(_ apps: any AppCataloging) -> Set<String> {
        appsLock.withLock {
            if let installed { return installed }
            let read = apps.installedBundleIDs()
            // A stopped read can end early, so it isn't kept.
            if !Task.isCancelled { installed = read }
            return read
        }
    }

    /// `ProjectLeftoversScanner.recordedCwd(inTranscriptsOf:)`, which reads up to 1.5 MB of a
    /// project's transcripts. Project builds, AI tool history and deleted projects each ask.
    func recordedCwd(inTranscriptsOf folder: URL) -> String? {
        projectsLock.withLock {
            if let known = cwds[folder.path] { return known }
            let cwd = ProjectLeftoversScanner.recordedCwd(inTranscriptsOf: folder)
            if !Task.isCancelled { cwds.updateValue(cwd, forKey: folder.path) }
            return cwd
        }
    }

    /// `ProjectLeftoversScanner.threads(in:)`: every conversation in Codex's database.
    func codexThreads(in database: URL) -> [(String, String)] {
        projectsLock.withLock {
            if let known = codexThreads[database.path] { return known }
            let threads = ProjectLeftoversScanner.threads(in: database)
            if !Task.isCancelled { codexThreads[database.path] = threads }
            return threads
        }
    }
}

/// Hands a scan's progress on at most once per whole percent, and never backwards, so a scan
/// that measures hundreds of folders doesn't send hundreds of updates.
nonisolated final class ScanProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private var lastPercent = -1
    private let send: @Sendable (Double) -> Void

    init(_ send: @escaping @Sendable (Double) -> Void) {
        self.send = send
    }

    func report(_ fraction: Double) {
        let percent = Int((min(max(fraction, 0), 1) * 100).rounded(.down))
        let isNew = lock.withLock {
            guard percent > lastPercent else { return false }
            lastPercent = percent
            return true
        }
        if isNew { send(Double(percent) / 100) }
    }
}

nonisolated enum ScanFormatting {
    /// "Largest: Google 1.3 GB, Brave 814 MB"
    static func largest(_ entries: [(name: String, bytes: Int64)], limit: Int = 3) -> String? {
        let top = entries.filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }.prefix(limit)
        guard !top.isEmpty else { return nil }
        return "Largest: " + top.map { "\($0.name) \(ByteSize.string($0.bytes))" }.joined(separator: ", ")
    }

    static func count(_ count: Int, _ singular: String, _ plural: String? = nil) -> String {
        "\(count) \(count == 1 ? singular : (plural ?? singular + "s"))"
    }

    static func relative(_ date: Date?, now: Date) -> String? {
        guard let date else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

// MARK: - Xcode

nonisolated enum XcodeScanner {
    /// Archives older than this are offered (never preselected).
    static let archiveAge: TimeInterval = 90 * 86_400

    static let deviceSupportFolders: [(folder: String, platform: String, devices: String)] = [
        ("iOS DeviceSupport", "iOS", "iPhones and iPads"),
        ("watchOS DeviceSupport", "watchOS", "Apple Watches"),
        ("tvOS DeviceSupport", "tvOS", "Apple TVs"),
        ("visionOS DeviceSupport", "visionOS", "Vision Pro devices"),
        ("xrOS DeviceSupport", "visionOS", "Vision Pro devices"),
        ("macOS DeviceSupport", "macOS", "Macs")
    ]

    /// What Xcode keeps of each app it put on a device, so the next install sends only changes.
    static func installFiles(_ context: ScanContext) -> CleanupItem? {
        let folder = context.env.path(PathSafety.xcodeInstallFiles)
        let apps = FileManager.default.children(of: folder)
        let size = DirectorySizer.size(of: folder)
        guard size.bytes > 0 else { return nil }
        let check = InUseCheck.runningApp(bundleIDPrefixes: ["com.apple.dt.xcode"], name: "Xcode")
        return CleanupItem(
            id: "xcode.installFiles",
            group: .xcode,
            title: "Device install files",
            explanation: "Copies of the apps Xcode put on your devices, kept so the next install only sends what changed. The next install of each app sends the whole app again.",
            detail: ScanFormatting.count(apps.count, "app"),
            sizeBytes: size.bytes,
            sizeIsUpperBound: size.hasSharedFiles,
            actions: [CleanupAction(
                id: "delete",
                title: "Delete",
                operation: .deleteContents([folder]),
                regeneration: .automatic,
                explanation: "Deleted. Xcode makes them again the next time it installs each app."
            )],
            isRecommended: true,
            blockedReason: inUseReason(for: check, processes: context.processes),
            inUseCheck: check
        )
    }

    static func scan(_ context: ScanContext) -> CleanupGroup {
        let env = context.env
        let xcode = env.path("Library/Developer/Xcode")
        var items: [CleanupItem] = []

        // Derived data
        let derivedData = xcode.appendingPathComponent("DerivedData")
        let projects = FileManager.default.children(of: derivedData)
            .map { (url: $0, size: DirectorySizer.size(of: $0)) }
        let derivedTotal = projects.reduce(SizeInfo.zero) { $0 + $1.size }
        if derivedTotal.bytes > 0 {
            let projectCount = projects.filter { !$0.url.lastPathComponent.hasSuffix(".noindex") }.count
            let largest = ScanFormatting.largest(projects.map { (projectName($0.url.lastPathComponent), $0.size.bytes) })
            items.append(CleanupItem(
                id: "xcode.derivedData",
                group: .xcode,
                title: "Derived data",
                explanation: "Build products, intermediate files and indexes for every project you've built. Xcode rebuilds them; the first build afterwards is slower.",
                detail: [ScanFormatting.count(projectCount, "project"), largest].compactMap { $0 }.joined(separator: " · "),
                sizeBytes: derivedTotal.bytes,
                actions: [CleanupAction(
                    id: "delete",
                    title: "Delete",
                    operation: .deleteContents([derivedData]),
                    regeneration: .automatic,
                    explanation: "Deleted. Xcode rebuilds it on the next build."
                )],
                isRecommended: true,
                blockedReason: context.processes.runningBuildTool.map { "A build is running (\($0)). Clean again when it finishes." },
                inUseCheck: .buildTools,
                entries: projects.map { project in
                    CleanupEntry(id: project.url.path, title: projectName(project.url.lastPathComponent),
                                 detail: project.url.path, sizeBytes: project.size.bytes,
                                 operations: ["delete": .delete([project.url])], location: project.url)
                }.sorted { ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0) }
            ))
        }

        // Device support
        for entry in deviceSupportFolders {
            let folder = xcode.appendingPathComponent(entry.folder)
            let versions = FileManager.default.children(of: folder).filter { FileManager.default.isDirectory($0) }
            let size = DirectorySizer.size(of: folder)
            guard size.bytes > 0 else { continue }

            let names = versions.map(\.lastPathComponent).sorted { $0.localizedStandardCompare($1) == .orderedDescending }
            let listed = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? "…" : "")
            items.append(CleanupItem(
                id: "xcode.deviceSupport.\(entry.folder)",
                group: .xcode,
                title: "\(entry.platform) device support",
                explanation: "Debug symbols Xcode copied from \(entry.devices) you've connected. Copied again the next time you connect that device, which takes a few minutes.",
                detail: [ScanFormatting.count(versions.count, "version"), listed].filter { !$0.isEmpty }.joined(separator: " · "),
                sizeBytes: size.bytes,
                actions: [CleanupAction(
                    id: "delete",
                    title: "Delete",
                    operation: .deleteContents([folder]),
                    regeneration: .onDeviceConnect,
                    explanation: "Deleted. Xcode copies the symbols again when the device connects."
                )],
                isRecommended: true
            ))
        }

        if let logs = deviceLogs(context) { items.append(logs) }

        // Xcode's own caches
        let cachesFolder = env.path("Library/Caches")
        let xcodeCacheFolders = FileManager.default.children(of: cachesFolder)
            .filter { $0.lastPathComponent.lowercased().hasPrefix("com.apple.dt.") }
            + [xcode.appendingPathComponent("DocumentationCache")].filter { context.exists($0) }
        let xcodeCacheSize = DirectorySizer.size(ofAll: xcodeCacheFolders)
        if xcodeCacheSize.bytes > 0 {
            let xcodeOpen = context.processes.runningAppBundleIDs.contains("com.apple.dt.xcode")
            items.append(CleanupItem(
                id: "xcode.caches",
                group: .xcode,
                title: "Xcode caches",
                explanation: "Download, documentation and module caches Xcode keeps. Xcode re-creates what it needs.",
                sizeBytes: xcodeCacheSize.bytes,
                actions: [CleanupAction(
                    id: "delete",
                    title: "Delete",
                    operation: .deleteContents(xcodeCacheFolders),
                    regeneration: .automatic,
                    explanation: "Deleted. Xcode re-creates them."
                )],
                isRecommended: true,
                blockedReason: xcodeOpen ? "Xcode is open. Quit Xcode to clear its caches." : nil,
                inUseCheck: .runningApp(bundleIDPrefixes: ["com.apple.dt.xcode"], name: "Xcode")
            ))
        }

        if let installFiles = installFiles(context) { items.append(installFiles) }

        // Old archives
        let archives = oldArchives(in: xcode.appendingPathComponent("Archives"), now: env.now())
        if !archives.isEmpty {
            let size = DirectorySizer.size(ofAll: archives.map(\.url))
            let names = archives.map(\.name)
            let listed = Array(Set(names)).sorted().prefix(3).joined(separator: ", ")
            items.append(CleanupItem(
                id: "xcode.archives",
                group: .xcode,
                title: "Archives older than 3 months",
                explanation: "Builds you archived for release, with the debug symbols needed to read their crash reports and re-export them. They don't come back.",
                detail: [ScanFormatting.count(archives.count, "archive"), listed].joined(separator: " · "),
                sizeBytes: size.bytes,
                actions: [CleanupAction(
                    id: "trash",
                    title: "Move to Trash",
                    operation: .moveToTrash(archives.map(\.url)),
                    regeneration: .movedToTrash,
                    explanation: "Moved to the Trash, so you can still put them back."
                )],
                isRecommended: false,
                warning: "Keep archives of versions people still use — you need them to read those crash reports."
            ))
        }

        let extraBuilds = AppBuildScanner.scan(context)
        return CleanupGroup(kind: .xcode, items: recommendedFirst(items + extraBuilds.items), notes: extraBuilds.notes)
    }

    /// "CachePop-aszqbgiyscwhnvbbvpxkjsuycqlx" → "CachePop".
    static func projectName(_ folder: String) -> String {
        guard let dash = folder.range(of: "-", options: .backwards) else { return folder }
        let suffix = folder[dash.upperBound...]
        if suffix.count >= 20, suffix.allSatisfy({ $0.isLowercase && $0.isLetter }) {
            return String(folder[..<dash.lowerBound])
        }
        return folder
    }

    nonisolated struct Archive {
        let url: URL
        let name: String
        let date: Date
    }

    static func oldArchives(in folder: URL, now: Date) -> [Archive] {
        let fileManager = FileManager.default
        let candidates = fileManager.children(of: folder).flatMap { child -> [URL] in
            if child.pathExtension == "xcarchive" { return [child] }
            return fileManager.children(of: child).filter { $0.pathExtension == "xcarchive" }
        }

        return candidates.compactMap { url -> Archive? in
            let info = MetadataReader.propertyList(from: url.appendingPathComponent("Info.plist"))
            let created = info?["CreationDate"] as? Date
                ?? (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate)
                ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            guard let created, now.timeIntervalSince(created) > archiveAge else { return nil }
            let name = info?["Name"] as? String ?? url.deletingPathExtension().lastPathComponent
            return Archive(url: url, name: name, date: created)
        }
        .sorted { $0.date < $1.date }
    }
}

// MARK: - Simulators

nonisolated enum SimulatorScanner {
    static func scan(_ context: ScanContext) async -> CleanupGroup {
        let env = context.env
        var bulk: [CleanupItem] = []
        var runtimes: [CleanupItem] = []
        var deviceItems: [CleanupItem] = []
        var notes: [String] = []

        let control = context.tools.simctl.map { SimulatorControl(simctl: $0, runner: env.commands) }
        var devices: [SimulatorDevice] = []
        // False when simctl couldn't list them. An empty list would then make every runtime
        // look unused.
        var devicesListed = false
        if let control {
            do {
                devices = try await control.devices()
                devicesListed = true
            } catch {
                notes.append("Couldn't list simulators with simctl, so they're not shown.")
            }
        } else {
            notes.append("Xcode isn't installed or selected, so simulators can't be listed or removed.")
        }
        let anyBooted = devices.contains(where: \.isBooted)

        // Simulator caches: plain files, but only cleaned once simctl says no simulator is running.
        let caches = env.path("Library/Developer/CoreSimulator/Caches")
        let cacheSize = DirectorySizer.size(of: caches)
        if cacheSize.bytes > 0 {
            bulk.append(CleanupItem(
                id: "simulators.caches",
                group: .simulators,
                title: "Simulator caches",
                explanation: "Shared caches simulators build when they boot. Re-created the next time a simulator starts.",
                sizeBytes: cacheSize.bytes,
                actions: [CleanupAction(
                    id: "delete",
                    title: "Delete",
                    operation: .deleteContents([caches]),
                    regeneration: .automatic,
                    explanation: "Deleted. Rebuilt when a simulator boots."
                )],
                isRecommended: true,
                blockedReason: control == nil ? "Needs Xcode to check that no simulator is running."
                    : anyBooted ? "A simulator is running. Shut it down, then clean." : nil,
                inUseCheck: .anySimulator
            ))
        }

        guard let control else {
            return CleanupGroup(kind: .simulators, items: bulk, notes: notes)
        }

        // Every clone has its own card and a command targeting only its scanned UDID.
        for (set, parentID, label) in [
            (SimulatorDeviceSet.testing, "simulators.testingClones", "Test clone"),
            (.previews, "simulators.previews", "SwiftUI preview")
        ] {
            guard let folder = Self.folder(of: set, home: env.home), context.exists(folder) else { continue }
            guard let listed = try? await control.devices(in: set) else {
                notes.append("Couldn't list \(label.lowercased()) simulators. Scan again to include them.")
                continue
            }
            for device in listed {
                bulk.append(individualClone(device, control: control, set: set, parentID: parentID,
                                            label: label, folder: folder, now: env.now(),
                                            setIsBooted: listed.contains(where: \.isBooted)))
            }
        }

        // Nil when simctl couldn't list the runtimes.
        let images = try? await control.runtimeImages()

        // Unavailable simulators are individual targets too, never `delete unavailable`.
        for device in devices where !device.available {
            // Its runtime is really gone only when no download of it is left. One that is still
            // on disk but not mounted or usable can work again, and the simulator with it.
            let runtimeIsGone = images.map { images in
                !images.contains { $0.runtimeIdentifier == nil || $0.runtimeIdentifier == device.runtimeIdentifier }
            } ?? false
            bulk.append(individualClone(device, control: control, set: .standard,
                                        parentID: unavailableID, label: "Runtime unavailable",
                                        folder: env.path("Library/Developer/CoreSimulator/Devices"),
                                        now: env.now(), setIsBooted: device.isBooted,
                                        runtimeIsGone: runtimeIsGone))
        }

        // Runtimes no simulator uses. Only when the simulators could be listed.
        if devicesListed, let images {
            let used = Set(devices.map(\.runtimeIdentifier))
            for image in SimulatorControl.onePerDownload(images) {
                let size = image.sizeBytes ?? 0
                guard size > 0, image.deletable != false else { continue }
                guard let runtimeID = image.runtimeIdentifier, !used.contains(runtimeID) else { continue }

                let name = SimulatorControl.runtimeName(runtimeID)
                let lastUsed = ScanFormatting.relative(SimulatorControl.date(image.lastUsedAt), now: env.now())
                runtimes.append(CleanupItem(
                    id: "simulators.runtime.\(image.identifier)",
                    group: .simulators,
                    title: "\(name) runtime",
                    explanation: "No simulator uses this runtime. If you need it again, download it in Xcode › Settings › Components.",
                    detail: [image.build.map { "Build \($0)" }, lastUsed.map { "Last used \($0)" }].compactMap { $0 }.joined(separator: " · "),
                    sizeBytes: size,
                    actions: [CleanupAction(
                        id: "delete",
                        title: "Delete",
                        operation: .command(control.command(["runtime", "delete", image.identifier])),
                        regeneration: .redownloaded,
                        explanation: "Deletes the runtime with simctl runtime delete."
                    )],
                    isRecommended: false
                ))
            }
        }

        // Individual simulators
        for device in devices where device.available {
            let runtime = SimulatorControl.runtimeName(device.runtimeIdentifier)
            let lastUsed = ScanFormatting.relative(SimulatorControl.date(device.lastUsedAt), now: env.now())
            deviceItems.append(CleanupItem(
                id: deviceIDPrefix + device.udid,
                group: .simulators,
                title: device.name,
                explanation: "Apps and data installed on this simulator.",
                detail: [runtime, device.isBooted ? "Booted" : "Shut down", lastUsed.map { "Used \($0)" }]
                    .compactMap { $0 }
                    .joined(separator: " · "),
                sizeBytes: deviceSize(device),
                sizeIsUpperBound: true,
                actions: [
                    CleanupAction(
                        id: "erase",
                        title: "Erase",
                        operation: .command(control.command(["erase", device.udid])),
                        regeneration: .permanent,
                        explanation: "Removes its apps and data. The simulator stays."
                    ),
                    CleanupAction(
                        id: "delete",
                        title: "Delete",
                        operation: .command(control.command(["delete", device.udid])),
                        regeneration: .permanent,
                        explanation: "Removes the simulator. Create a new one in Xcode if you need it."
                    )
                ],
                isRecommended: false,
                blockedReason: device.isBooted ? "Booted. Shut it down to erase or delete it." : nil,
                inUseCheck: .simulator(udid: device.udid), affectedFolders: [env.path("Library/Developer/CoreSimulator/Devices/\(device.udid)")]
            ))
        }

        return CleanupGroup(
            kind: .simulators,
            items: recommendedFirst(bulk) + runtimes.sorted { $0.sizeBytes > $1.sizeBytes } + deviceItems.sorted { $0.sizeBytes > $1.sizeBytes },
            notes: notes
        )
    }

    private static let deviceIDPrefix = "simulators.device."
    static let unavailableID = "simulators.unavailable"

    /// Where the test clones' and preview simulators' sets keep their simulators. Nil for the
    /// standard set, which simctl always lists.
    static func folder(of set: SimulatorDeviceSet, home: URL) -> URL? {
        switch set {
        case .standard: nil
        case .testing: home.appendingPathComponent("Library/Developer/XCTestDevices", isDirectory: true)
        case .previews: home.appendingPathComponent("Library/Developer/Xcode/UserData/Previews/Simulator Devices", isDirectory: true)
        }
    }

    /// A simulator is listed under one ID while its runtime is installed and another once it's
    /// removed. This is the other one, so skipping the simulator under either keeps it.
    static func otherID(of id: String) -> String? {
        let unavailablePrefix = unavailableID + "."
        if id.hasPrefix(deviceIDPrefix) { return unavailablePrefix + id.dropFirst(deviceIDPrefix.count) }
        if id.hasPrefix(unavailablePrefix) { return deviceIDPrefix + id.dropFirst(unavailablePrefix.count) }
        return nil
    }

    static func deviceSize(_ device: SimulatorDevice) -> Int64 {
        if let size = device.dataPathSize { return size }
        guard let path = device.dataPath else { return 0 }
        return DirectorySizer.size(of: URL(fileURLWithPath: path)).bytes
    }

    private static func individualClone(_ device: SimulatorDevice, control: SimulatorControl,
                                         set: SimulatorDeviceSet, parentID: String, label: String,
                                         folder: URL, now: Date, setIsBooted: Bool,
                                         runtimeIsGone: Bool = true) -> CleanupItem {
        let measured = device.dataPathSize ?? device.dataPath.map {
            DirectorySizer.size(of: URL(fileURLWithPath: $0)).bytes
        } ?? DirectorySizer.size(of: folder.appendingPathComponent(device.udid)).bytes
        let runtime = SimulatorControl.runtimeName(device.runtimeIdentifier)
        let used = ScanFormatting.relative(SimulatorControl.date(device.lastUsedAt), now: now)
        // An unavailable simulator whose runtime may return keeps its apps and data until then,
        // so deleting it loses them: it starts unticked.
        let mayWorkAgain = set == .standard && !runtimeIsGone
        let explanation = set != .standard ? "A simulator Xcode re-creates when it needs it."
            : mayWorkAgain ? "Its runtime can't be used right now. If the runtime works again, so does this simulator, with its apps and data."
            : "Its runtime is no longer available."
        return CleanupItem(
            id: parentID + "." + device.udid, group: .simulators, title: device.name,
            explanation: explanation,
            detail: [runtime, label, device.isBooted ? "Booted" : "Shut down", used.map { "Used \($0)" }]
                .compactMap { $0 }.joined(separator: " · "),
            sizeBytes: measured, sizeIsUpperBound: true,
            actions: [CleanupAction(id: "delete", title: "Delete",
                                    operation: .command(control.command(["delete", device.udid], set: set)),
                                    regeneration: set != .standard ? .automatic : mayWorkAgain ? .permanent : .unusable,
                                    explanation: "Deletes only this simulator.")],
            isRecommended: !mayWorkAgain,
            note: mayWorkAgain ? "Unticked because its runtime may come back." : nil,
            blockedReason: setIsBooted ? "A simulator in this set is running. Shut it down before cleaning." : nil,
            inUseCheck: set == .standard ? .simulator(udid: device.udid) : .simulatorSet(set),
            parentID: parentID, affectedFolders: [folder.appendingPathComponent(device.udid)]
        )
    }

}

// MARK: - Developer caches

nonisolated enum DeveloperCacheScanner {
    nonisolated struct Spec: Sendable {
        let id: String
        let title: String
        let relativePath: String
        let explanation: String
        var regeneration: Regeneration = .redownloaded
        var recommended = true
        var inUseCheck: InUseCheck = .none
        /// More folders cleaned with this one, as one item.
        var extraPaths: [String] = []
        /// What you have to do to get it back, when it doesn't come back without a command.
        var afterDeleting: String? = nil

        var relativePaths: [String] { [relativePath] + extraPaths }
    }

    static let specs: [Spec] = [
        Spec(id: "npm", title: "npm cache", relativePath: ".npm",
             explanation: "Packages npm has downloaded before. npm fetches them again on the next install."),
        Spec(id: "yarn", title: "Yarn cache", relativePath: "Library/Caches/Yarn",
             explanation: "Packages Yarn has downloaded before. Fetched again on the next install."),
        Spec(id: "yarnBerry", title: "Yarn cache (version 2 and later)", relativePath: ".yarn/berry/cache",
             explanation: "Packages newer versions of Yarn have downloaded before. Fetched again on the next install."),
        Spec(id: "bun", title: "Bun cache", relativePath: ".bun/install/cache",
             explanation: "Packages Bun has downloaded before. Fetched again on the next install."),
        // Gradle is unticked by default: it's the slowest to rebuild, and the next Android or
        // Java build re-downloads everything before it can start.
        Spec(id: "gradleCaches", title: "Gradle caches", relativePath: ".gradle/caches",
             explanation: "Dependencies and build outputs Gradle keeps for Android and Java projects. The next build downloads and rebuilds them, which can take several minutes.",
             recommended: false,
             inUseCheck: .gradleDaemon),
        Spec(id: "gradleWrapper", title: "Gradle versions", relativePath: ".gradle/wrapper/dists",
             explanation: "Gradle releases your projects' wrappers downloaded. The next build downloads the version it needs before it can start.",
             recommended: false,
             inUseCheck: .gradleDaemon),
        Spec(id: "swiftpm", title: "Swift Package Manager cache", relativePath: "Library/Caches/org.swift.swiftpm",
             explanation: "Swift packages cached by Xcode and swift build. Fetched again when a project resolves its packages.",
             inUseCheck: .buildTools),
        Spec(id: "cocoapods", title: "CocoaPods cache", relativePath: "Library/Caches/CocoaPods",
             explanation: "Pods CocoaPods has downloaded before. Fetched again on the next pod install."),
        Spec(id: "cocoapodsRepos", title: "CocoaPods spec repos", relativePath: ".cocoapods/repos",
             explanation: "A local copy of the CocoaPods spec index. Cloned again on the next pod install, which can take a while.",
             recommended: false),
        Spec(id: "pip", title: "pip cache", relativePath: "Library/Caches/pip",
             explanation: "Python packages pip has downloaded before. Fetched again on the next install."),
        Spec(id: "goBuild", title: "Go build cache", relativePath: "Library/Caches/go-build",
             explanation: "Compiled Go packages. Rebuilt on the next go build.", regeneration: .automatic),
        Spec(id: "goModules", title: "Go module cache", relativePath: "go/pkg/mod",
             explanation: "Modules Go downloaded for your projects. Downloaded again on the next go build."),
        Spec(id: "cargo", title: "Cargo downloads", relativePath: ".cargo/registry/cache",
             explanation: "Crate archives Cargo downloaded. Fetched again when a build needs them."),
        Spec(id: "cargoSources", title: "Cargo sources", relativePath: ".cargo/registry/src",
             explanation: "Crate sources Cargo unpacked from its downloads. Unpacked again when a build needs them.",
             regeneration: .automatic),
        Spec(id: "cargoGit", title: "Cargo git dependencies", relativePath: ".cargo/git",
             explanation: "Repositories Cargo cloned for dependencies that come from git. Cloned again when a build needs them."),
        Spec(id: "maven", title: "Maven repository", relativePath: ".m2/repository",
             explanation: "Java libraries Maven downloaded. Fetched again on the next build, so keep it if you build offline. Anything you installed yourself with mvn install isn't downloaded again.",
             recommended: false),
        Spec(id: "pub", title: "Dart and Flutter packages", relativePath: ".pub-cache",
             explanation: "Packages pub downloaded, plus globally activated tools. Run flutter pub get again afterwards.",
             recommended: false),
        Spec(id: "android", title: "Android SDK cache", relativePath: ".android/cache",
             explanation: "Download metadata the Android SDK tools keep. Re-created automatically.", regeneration: .automatic),
        Spec(id: "nodeGyp", title: "node-gyp headers", relativePath: "Library/Caches/node-gyp",
             explanation: "Node.js headers for building native modules. Downloaded again when needed."),
        Spec(id: "electron", title: "Electron downloads", relativePath: "Library/Caches/electron",
             explanation: "Electron builds fetched by npm installs. Downloaded again when needed."),
        Spec(id: "playwright", title: "Playwright browsers", relativePath: "Library/Caches/ms-playwright",
             explanation: "Browsers Playwright installed for testing. Reinstall them with npx playwright install.",
             recommended: false),
        Spec(id: "deno", title: "Deno cache", relativePath: "Library/Caches/deno",
             explanation: "Modules Deno downloaded. Fetched again when a script needs them."),
        // Tool folders in ~/Library/Caches that take a command or a long download to get back.
        // Listed here so they aren't part of App caches, which starts ticked.
        Spec(id: "poetry", title: "Poetry environments", relativePath: "Library/Caches/pypoetry",
             explanation: "The virtual environments Poetry made for your Python projects, and its downloads. Run poetry install in each project to set them up again.",
             recommended: false,
             afterDeleting: "Run poetry install in each project to set them up again."),
        Spec(id: "cypress", title: "Cypress app", relativePath: "Library/Caches/Cypress",
             explanation: "The Cypress test runner your projects downloaded. Reinstall it with npx cypress install.",
             recommended: false,
             afterDeleting: "Reinstall it with npx cypress install."),
        Spec(id: "playwrightGo", title: "Playwright for Go", relativePath: "Library/Caches/ms-playwright-go",
             explanation: "The Playwright driver and browsers installed for Go tests. Reinstall them with playwright-go's install command.",
             recommended: false,
             afterDeleting: "Reinstall them with playwright-go's install command."),
        Spec(id: "llamaCpp", title: "llama.cpp models", relativePath: "Library/Caches/llama.cpp",
             explanation: "Models llama.cpp downloaded to run on this Mac. Downloaded again the next time you run them, which can take a while.",
             recommended: false),
        Spec(id: "carthage", title: "Carthage cache", relativePath: "Library/Caches/org.carthage.CarthageKit",
             explanation: "Dependencies Carthage downloaded and built. Run carthage bootstrap in each project to fetch and build them again.",
             recommended: false,
             afterDeleting: "Run carthage bootstrap in each project to fetch and build them again."),
        Spec(id: "colima", title: "Colima downloads", relativePath: "Library/Caches/colima",
             explanation: "Disk images Colima downloaded for its virtual machines. Downloaded again when a machine is created.",
             recommended: false),
        Spec(id: "lima", title: "Lima downloads", relativePath: "Library/Caches/lima",
             explanation: "Disk images Lima downloaded for its virtual machines. Downloaded again when a machine is created.",
             recommended: false),
        // Only Codex's caches. Its conversations and generated images are the user's own:
        // `AssistantHistoryScanner` lists old ones, unticked and for the Trash only.
        Spec(id: "codex", title: "Codex caches", relativePath: ".codex/cache",
             explanation: "The plugin catalog, temporary files and plugin downloads Codex keeps. Codex fetches them again when it needs them. Your conversations and generated images aren't touched.",
             inUseCheck: .runningApp(bundleIDPrefixes: ["com.openai.codex"], executableNames: ["codex"], name: "Codex"),
             extraPaths: [".codex/.tmp", ".codex/plugins/cache"])
    ]

    /// Folders in `~/Library/Caches` handled here, so App caches doesn't count them twice.
    static var libraryCacheFolderNames: Set<String> {
        Set(specs.compactMap { spec in
            spec.relativePath.hasPrefix("Library/Caches/")
                ? String(spec.relativePath.dropFirst("Library/Caches/".count)).lowercased()
                : nil
        } + ["homebrew", "jetbrains"])
    }

    /// `~/.cache` folders that are pure caches. Anything else there is offered unticked,
    /// because some tools keep slow-to-fetch downloads (models, browsers) in it.
    static let knownSafeXDGCaches: Set<String> = [
        "pip", "yarn", "pre-commit", "node-gyp", "typescript", "uv", "pypoetry", "ruff", "mypy",
        "black", "jedi", "go-build", "golangci-lint", "prisma", "turbo", "nx", "selenium", "pnpm"
    ]

    /// `~/.cache` folders another scanner reports in its own way.
    static let xdgHandledElsewhere: Set<String> = ["lm-studio"]

    static func scan(_ context: ScanContext) async -> CleanupGroup {
        let env = context.env
        var items: [CleanupItem] = []

        for spec in specs {
            let urls = spec.relativePaths.map(env.path).filter { FileManager.default.fileExists(atPath: $0.path) }
            let size = urls.map(DirectorySizer.size(of:)).reduce(SizeInfo.zero, +)
            guard size.bytes > 0 else { continue }

            items.append(CleanupItem(
                id: "dev.\(spec.id)",
                group: .developerCaches,
                title: spec.title,
                explanation: spec.explanation,
                sizeBytes: size.bytes,
                sizeIsUpperBound: size.hasSharedFiles,
                actions: [CleanupAction(
                    id: "delete",
                    title: "Delete",
                    operation: .deleteContents(urls),
                    regeneration: spec.regeneration,
                    explanation: "Deleted. \(spec.afterDeleting ?? spec.regeneration.label + ".")"
                )],
                isRecommended: spec.recommended,
                blockedReason: inUseReason(for: spec.inUseCheck, processes: context.processes),
                inUseCheck: spec.inUseCheck
            ))
        }

        // The compiler's module cache belongs to the logged-in account, not to a home folder, so
        // it's only offered when that account's own home is the one being scanned.
        if env.home.standardizedFileURL.path == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
           let modules = clangModuleCache(in: PathSafety.darwinUserCacheFolder, processes: context.processes) {
            items.append(modules)
        }

        // ~/.cache, one folder per tool
        let xdg = env.path(".cache")
        for folder in FileManager.default.children(of: xdg) where FileManager.default.isDirectory(folder) {
            // Its models get a row each below; the rest of the folder holds its chats.
            guard !xdgHandledElsewhere.contains(folder.lastPathComponent.lowercased()) else { continue }
            // A checkout kept here is someone's work, not a tool's cache.
            guard !PathSafety.isCheckout(folder) else { continue }
            let size = DirectorySizer.size(of: folder)
            guard size.bytes > 0 else { continue }
            let name = folder.lastPathComponent
            let known = knownSafeXDGCaches.contains(name.lowercased())
            items.append(CleanupItem(
                id: "dev.xdg.\(name)",
                group: .developerCaches,
                title: "\(name) (~/.cache)",
                explanation: known
                    ? "Cache files the \(name) tool keeps. Re-created when the tool runs."
                    : "A cache folder made by a command-line tool. Usually re-created when needed, but some tools keep large downloads here.",
                sizeBytes: size.bytes,
                sizeIsUpperBound: size.hasSharedFiles,
                actions: [CleanupAction(
                    id: "delete",
                    title: "Delete",
                    operation: .delete([folder]),
                    regeneration: known ? .automatic : .redownloaded,
                    explanation: "Deleted. The tool re-creates it when it needs it."
                )],
                isRecommended: known
            ))
        }

        items += LocalModelsScanner.scan(context)

        // Homebrew
        if let brew = context.tools.brew {
            let dryRun = ToolCommand(executable: brew, arguments: ["cleanup", "--dry-run"], environment: homebrewEnvironment)
            if let output = try? await env.commands.run(dryRun, timeout: 120), output.succeeded {
                let bytes = HomebrewOutput.reclaimableBytes(fromDryRun: output.stdout + "\n" + output.stderr)
                if bytes > 0 {
                    items.append(CleanupItem(
                        id: "dev.homebrew",
                        group: .developerCaches,
                        title: "Homebrew",
                        explanation: "Old versions of installed formulae and casks, and downloads Homebrew keeps. Runs brew cleanup.",
                        sizeBytes: bytes,
                        actions: [CleanupAction(
                            id: "cleanup",
                            title: "Clean up",
                            operation: .command(ToolCommand(executable: brew, arguments: ["cleanup"], environment: homebrewEnvironment)),
                            regeneration: .redownloaded,
                            explanation: "Runs brew cleanup. Current versions stay installed."
                        )],
                        isRecommended: true, affectedFolders: [env.path("Library/Caches/Homebrew"), brew.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Cellar")]
                    ))
                }
            }
        }

        return CleanupGroup(kind: .developerCaches, items: recommendedFirst(items))
    }

    /// What the compiler keeps for builds outside Xcode's derived data (swift build, clang, the
    /// debugger), in the account's cache folder under /var/folders rather than in home.
    static func clangModuleCache(in userCacheFolder: URL?, processes: ProcessSnapshot) -> CleanupItem? {
        guard let folder = PathSafety.clangModuleCache(in: userCacheFolder) else { return nil }
        let size = DirectorySizer.size(of: folder)
        guard size.bytes > 0 else { return nil }
        return CleanupItem(
            id: "dev.clangModules",
            group: .developerCaches,
            title: "Clang module cache",
            explanation: "Modules the compiler built ahead of time for command-line builds. Built again on the next build.",
            sizeBytes: size.bytes,
            sizeIsUpperBound: size.hasSharedFiles,
            actions: [CleanupAction(
                id: "delete",
                title: "Delete",
                operation: .deleteContents([folder]),
                regeneration: .automatic,
                explanation: "Deleted. \(Regeneration.automatic.label)."
            )],
            isRecommended: false,
            blockedReason: inUseReason(for: .buildTools, processes: processes),
            inUseCheck: .buildTools
        )
    }

    static let homebrewEnvironment = [
        "HOMEBREW_NO_AUTO_UPDATE": "1",
        "HOMEBREW_NO_ANALYTICS": "1",
        "HOMEBREW_NO_ENV_HINTS": "1"
    ]
}

// MARK: - App caches, logs and Trash

nonisolated enum GeneralScanner {
    /// Caches macOS manages itself. Clearing them gains little and can sign you out of things.
    static let appleCacheFolders: Set<String> = [
        "cloudkit", "familycircle", "familycircled", "geoservices", "passkit", "gamekit", "metadata", "siritts"
    ]

    /// Caches of open apps that are at least this big get a row of their own, blocked until
    /// the app quits. Smaller ones are only mentioned in a note.
    static let openAppRowMinimum: Int64 = 10_000_000

    static func scan(_ context: ScanContext) -> CleanupGroup {
        var items: [CleanupItem] = []
        var notes: [String] = []
        // The caches of apps that are open, by app name.
        var openApps: [String: [URL]] = [:]

        // Every browser's caches, open or not, for one Browser caches item.
        var browsers = BrowserCacheSources()

        // How far a quick scan has got: app caches take about half the time, so they report
        // folder by folder up to 0.5 themselves, and each later step a share of the rest.
        items += appCaches(context, openApps: &openApps, browsers: &browsers)
        context.report(0.5)
        let webCaches = appWebCaches(context, openApps: &openApps, browsers: &browsers)
        // Safari's cache is a browser's like the others, unless CachePop can't see it: then it
        // keeps its own row, which asks for Full Disk Access.
        if let safari = safariCache(context) {
            if safari.needsFullDiskAccess {
                items.append(safari)
            } else if !context.settings.neverClean.itemIDs.contains(safari.id),
                      case .deleteContents(let folders) = safari.defaultAction.operation {
                browsers.add("Safari", folders: folders, bytes: safari.sizeBytes, inUseCheck: safariCheck)
            }
        }
        let browserItem = browserCaches(context, browsers)
        if let browserItem { items.append(browserItem) }
        if let webCaches { items.append(webCaches) }
        context.report(0.6)
        if let macOS = macOSCaches(context) { items.append(macOS) }
        context.report(0.68)
        let open = openAppCaches(openApps, home: context.env.home, processes: context.processes)
        items += open.items
        if !open.smaller.isEmpty {
            let names = open.smaller
            let listed = names.prefix(4).joined(separator: ", ") + (names.count > 4 ? " and \(names.count - 4) more" : "")
            notes.append("Small caches of open apps are left alone: \(listed). Quit them and scan again to include them.")
        }
        // Open browsers' caches are locked inside Browser caches rather than in rows of their own.
        let lockedBrowserBytes = browserItem.map { $0.isBlocked ? $0.sizeBytes : $0.sizeBytes - $0.availableBytes } ?? 0
        let lockedBytes = open.items.reduce(lockedBrowserBytes) { $0 + $1.sizeBytes }
        if lockedBytes > 0 {
            notes.append("\(ByteSize.string(lockedBytes)) more is in the caches of open apps. Quit an app and its caches unlock.")
        }
        context.report(0.72)
        if let updates = googleUpdateDownloads(context) { items.append(updates) }
        context.report(0.8)
        // A quick scan lists neither these nor the Trash, so it doesn't measure them either: a
        // Trash holding a few projects' node_modules took seconds.
        let isFull = context.settings.scope == .everything
        if isFull, let mail = mailAttachments(context) { items.append(mail) }
        context.report(0.84)
        if let logs = oldLogs(context) { items.append(logs) }
        context.report(0.93)
        if isFull, let trash = trash(context) { items.append(trash) }
        context.report(0.96)

        return CleanupGroup(kind: .general, items: recommendedFirst(items), notes: notes)
    }

    /// Caches macOS keeps for itself that it builds or downloads again, and that hold nothing
    /// about your accounts. Listed one by one: macOS has many more, and some sign you out, or
    /// hold fonts and icons it's using.
    static let macOSCacheFolders: [(title: String, paths: [String])] = [
        ("Photo analysis", ["com.apple.mediaanalysisd", "com.apple.photoanalysisd"].map(containerCaches)),
        ("Maps", ["Library/Caches/GeoServices", containerCaches("com.apple.geod")]),
        ("Memoji", [containerCaches("com.apple.AvatarUI.AvatarPickerMemojiPicker")]),
        ("Help", ["Library/Caches/com.apple.helpd"]),
        ("Siri suggestions", ["Library/Caches/com.apple.parsecd"]),
        ("Python", ["Library/Caches/com.apple.python"]),
        ("Tips", ["Library/Caches/com.apple.tipsd"])
    ]

    private static func containerCaches(_ container: String) -> String {
        "Library/Containers/\(container)/Data/Library/Caches"
    }

    static func macOSCaches(_ context: ScanContext) -> CleanupItem? {
        let found: [(title: String, folders: [URL], bytes: Int64)] = macOSCacheFolders.compactMap { cache in
            let folders = cache.paths.map(context.env.path).filter { FileManager.default.isDirectory($0) }
            let bytes = folders.map(DirectorySizer.size(of:)).reduce(SizeInfo.zero, +).bytes
            return bytes > 0 ? (cache.title, folders, bytes) : nil
        }
        guard !found.isEmpty else { return nil }
        return CleanupItem(
            id: "general.macOSCaches",
            group: .general,
            title: "macOS caches",
            explanation: "Photo-analysis models, map tiles, Help pages, Siri suggestions and similar files macOS keeps to work faster. macOS makes or downloads them again as it needs them. Caches for your accounts, Wallet and iCloud aren't touched.",
            detail: ScanFormatting.largest(found.map { ($0.title, $0.bytes) }),
            sizeBytes: found.reduce(Int64(0)) { $0 + $1.bytes },
            actions: [CleanupAction(
                id: "delete",
                title: "Delete",
                operation: .deleteContents(found.flatMap(\.folders)),
                regeneration: .automatic,
                explanation: "Deleted. macOS makes them again."
            )],
            isRecommended: true,
            entries: found.map { cache in
                CleanupEntry(id: "macOS.\(cache.title)", title: cache.title,
                             detail: cache.folders.map(\.path).joined(separator: "\n"), sizeBytes: cache.bytes,
                             operations: ["delete": .deleteContents(cache.folders)],
                             location: cache.folders.count == 1 ? cache.folders.first : nil)
            }.sorted { ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0) }
        )
    }

    /// A row for each open app with sizeable caches, blocked while the app is open, and the
    /// names of the open apps whose caches are too small for one.
    static func openAppCaches(_ openApps: [String: [URL]], home: URL,
                              processes: ProcessSnapshot = ProcessSnapshot()) -> (items: [CleanupItem], smaller: [String]) {
        // "Application Support/Claude/GPUCache": enough of the path to tell an app's caches apart.
        let library = home.appendingPathComponent("Library").path + "/"
        func title(_ cache: URL) -> String {
            cache.path.hasPrefix(library) ? String(cache.path.dropFirst(library.count)) : cache.lastPathComponent
        }
        var items: [CleanupItem] = []
        var smaller: [String] = []
        for (app, folders) in openApps.sorted(by: { $0.key < $1.key }) {
            let sized = folders.map { (url: $0, bytes: DirectorySizer.size(of: $0).bytes) }.filter { $0.bytes > 0 }
            let total = sized.reduce(Int64(0)) { $0 + $1.bytes }
            guard total >= openAppRowMinimum else {
                smaller.append(app)
                continue
            }
            let owners = Set(sized.map { AppCacheOwnership.ownerFolderName(of: $0.url) }).sorted()
            items.append(CleanupItem(
                id: "general.openApp.\(AppCacheOwnership.normalized(app))",
                group: .general,
                title: "\(app) caches",
                explanation: "Temporary files \(app) keeps so it loads faster. It makes them again as it needs them. They can only be deleted while \(app) is closed.",
                sizeBytes: total,
                actions: [CleanupAction(
                    id: "delete",
                    title: "Delete",
                    operation: .deleteContents(sized.map(\.url)),
                    regeneration: .automatic,
                    explanation: "Deleted. \(app) makes its caches again."
                )],
                isRecommended: true,
                blockedReason: "\(app) is open. Quit it to clean this.",
                inUseCheck: .openAppCaches(ownerFolders: owners),
                // Listed now: blocked rows get no entries of their own, and this one can unlock.
                entries: sized.map { cache in
                    CleanupEntry(id: cache.url.path, title: title(cache.url), detail: cache.url.path,
                                 sizeBytes: cache.bytes, operations: ["delete": .deleteContents([cache.url])],
                                 location: cache.url)
                }.sorted { ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0) },
                appPath: AppCacheOwnership.bundlePath(ofAppNamed: app, processes: processes),
                // A browser's caches, or ones a web-based app keeps beside its settings.
                isWebCache: AppCacheOwnership.isBrowser(app)
                    || sized.contains { $0.url.path.contains("/Library/Application Support/") }
            ))
        }
        return (items, smaller)
    }

    /// Apps' caches. Browsers' go to `browsers` instead, open or not: a browser's caches are
    /// listed with the other browsers', and Smart Scan shows them as web caches.
    static func appCaches(_ context: ScanContext, openApps: inout [String: [URL]],
                          browsers: inout BrowserCacheSources) -> [CleanupItem] {
        let caches = context.env.path("Library/Caches")
        let ownBundleID = (Bundle.main.bundleIdentifier ?? "").lowercased()
        let excluded = DeveloperCacheScanner.libraryCacheFolderNames.union(appleCacheFolders)

        var eligible: [(url: URL, bytes: Int64, app: String)] = []
        var unreadable = 0

        // Shared vendor folders need one owner per app. Never offer Google's parent, which
        // would also erase Android Studio's Local History when Chrome is closed.
        let folders = FileManager.default.children(of: caches).flatMap { folder -> [URL] in
            guard folder.lastPathComponent.lowercased() == "google" else { return [folder] }
            return FileManager.default.children(of: folder).filter {
                !$0.lastPathComponent.lowercased().hasPrefix("androidstudio")
            }
        } + IDECacheScanner.cacheFolders(
            home: context.env.home,
            includesJetBrains: !context.settings.neverClean.itemIDs.contains("dev.jetbrains"),
            includesAndroidStudio: !context.settings.neverClean.itemIDs.contains("general.androidStudioCaches")
        ) + AppCacheDiscovery.sandboxCaches(context) + userCacheFolders(context, excluding: ownBundleID)
        // Skipping App caches for good also leaves out the caches of open apps.
        let isSkipped = context.settings.neverClean.itemIDs.contains("general.appCaches")
        for (index, folder) in folders.enumerated() where FileManager.default.isDirectory(folder) {
            context.report(0.05 + 0.45 * Double(index) / Double(folders.count))
            let name = folder.lastPathComponent.lowercased()
            if excluded.contains(name) || name.hasPrefix("com.apple.") || name == ownBundleID { continue }
            let ownerFolder = AppCacheOwnership.ownerFolderName(of: folder)
            // A running extension keeps its caches. Nobody can quit one, so it isn't mentioned.
            if context.processes.isAppExtension(ownerFolder.lowercased()) { continue }
            let folderName = folder.lastPathComponent == "Caches" ? ownerFolder : folder.lastPathComponent
            let app = IDECachePolicy.displayName(for: ownerFolder)
                ?? AppCacheDiscovery.displayName(ofFolder: folderName, apps: context.env.apps)
            let owner = AppCacheOwnership.runningOwner(ofFolder: ownerFolder, processes: context.processes)
            let isBrowser = IDECachePolicy.displayName(for: ownerFolder) == nil
                && (AppCacheOwnership.isBrowser(app) || AppCacheOwnership.isBrowser(ownerFolder)
                    || owner.map(AppCacheOwnership.isBrowser) == true)
            if let owner, !isBrowser {
                if !isSkipped { openApps[owner, default: []].append(folder) }
                continue
            }
            let size = DirectorySizer.size(of: folder)
            if size.hasUnreadableParts && size.bytes == 0 { unreadable += 1 }
            guard size.bytes > 0 else { continue }
            if isBrowser {
                // An open browser's are listed too, locked until it quits.
                browsers.add(AppCacheOwnership.browserName(ofFolder: folderName, apps: context.env.apps),
                             folders: [folder], bytes: size.bytes)
            } else {
                eligible.append((folder, size.bytes, app))
            }
        }

        func item(id: String, title: String, explanation: String, cleaned: String, owner: String,
                  isWebCache: Bool, caches: [(url: URL, bytes: Int64, app: String)]) -> CleanupItem? {
            let total = caches.reduce(Int64(0)) { $0 + $1.bytes }
            guard total > 0 else { return nil }
            let apps = Dictionary(grouping: caches, by: \.app).map { name, entries in
                (name, entries.reduce(Int64(0)) { $0 + $1.bytes })
            }
            return CleanupItem(
                id: id,
                group: .general,
                title: title,
                explanation: explanation,
                detail: [ScanFormatting.count(apps.count, owner), ScanFormatting.largest(apps)].compactMap { $0 }.joined(separator: " · "),
                sizeBytes: total,
                actions: [CleanupAction(
                    id: "delete",
                    title: "Delete",
                    operation: .deleteContents(caches.map(\.url)),
                    regeneration: .automatic,
                    explanation: cleaned
                )],
                isRecommended: true,
                inUseCheck: .appCacheOwners,
                entries: Dictionary(grouping: caches, by: \.app).map { app, caches in
                    CleanupEntry(id: app, title: app, detail: caches.map { $0.url.path }.joined(separator: "\n"),
                                 sizeBytes: caches.reduce(0) { $0 + $1.bytes },
                                 operations: ["delete": .deleteContents(caches.map(\.url))],
                                 location: caches.count == 1 ? caches.first?.url : nil)
                }.sorted { ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0) },
                isWebCache: isWebCache
            )
        }

        let studioNote = eligible.contains { IDECachePolicy.displayName(for: AppCacheOwnership.ownerFolderName(of: $0.url)) != nil }
            ? " IDE Local History, settings and plugins are kept; indexes rebuild afterwards." : ""
        return [
            item(id: "general.appCaches", title: "App caches",
                 explanation: "Temporary files apps keep so they load faster. Apps re-create what they need; the first launch afterwards may be a little slower." + studioNote,
                 cleaned: "Deleted. Apps re-create their caches.", owner: "app", isWebCache: false, caches: eligible)
        ].compactMap { $0 }
    }

    /// Every browser's caches as one item, a browser to an entry: its folders in
    /// ~/Library/Caches, its profiles' caches in Application Support, and Safari's. An open
    /// browser's entry is locked until it quits, while the others can still be cleaned.
    static func browserCaches(_ context: ScanContext, _ browsers: BrowserCacheSources) -> CleanupItem? {
        // Skipping App caches for good used to cover browsers' too, so it still does.
        let skipped = context.settings.neverClean.itemIDs
        guard !skipped.contains("general.appCaches"), !skipped.contains("general.browserCaches") else { return nil }
        let sources = browsers.sources.filter { $0.bytes > 0 }
        guard !sources.isEmpty else { return nil }
        var item = CleanupItem(
            id: "general.browserCaches",
            group: .general,
            title: "Browser caches",
            explanation: "Pages, scripts and images your browsers keep so sites load faster. They're saved again as you browse. History, bookmarks and sign-ins aren't part of this.",
            detail: [ScanFormatting.count(sources.count, "browser"),
                     ScanFormatting.largest(sources.map { ($0.name, $0.bytes) })].compactMap { $0 }.joined(separator: " · "),
            sizeBytes: sources.reduce(Int64(0)) { $0 + $1.bytes },
            actions: [CleanupAction(
                id: "delete",
                title: "Delete",
                operation: .deleteContents(sources.flatMap(\.folders)),
                regeneration: .automatic,
                explanation: "Deleted. Browsers save pages again as you browse."
            )],
            isRecommended: true,
            inUseCheck: .appCacheOwners,
            entries: sources.map { source in
                CleanupEntry(id: source.name, title: source.name,
                             detail: source.folders.map(\.path).joined(separator: "\n"), sizeBytes: source.bytes,
                             operations: ["delete": .deleteContents(source.folders)],
                             location: source.folders.count == 1 ? source.folders.first : nil,
                             inUseCheck: source.check)
            }.sorted { ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0) },
            isWebCache: true
        )
        EntryLocks.apply(to: &item, processes: context.processes)
        return item
    }

    /// Apps' folders in the account's cache folder outside home, which belongs to the logged-in
    /// account: only when that account's own home is the one being scanned.
    private static func userCacheFolders(_ context: ScanContext, excluding ownBundleID: String) -> [URL] {
        guard context.env.home.standardizedFileURL.path
                == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path else { return [] }
        return AppCacheDiscovery.userCacheFolders(in: PathSafety.darwinUserCacheFolder, excluding: ownBundleID)
    }

    /// Page, script and graphics caches that apps built on web technology (Electron and
    /// Chromium: Claude, VS Code, Obsidian, Slack…) keep in Application Support rather than in
    /// ~/Library/Caches. Skipped for apps that are open.
    static func appWebCaches(_ context: ScanContext, openApps: inout [String: [URL]],
                             browsers: inout BrowserCacheSources) -> CleanupItem? {
        let isSkipped = context.settings.neverClean.itemIDs.contains("general.appWebCaches")
        let ownName = (Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "CachePop").lowercased()
        var eligible: [(app: String, caches: [URL], bytes: Int64)] = []

        for caches in AppCacheDiscovery.webApps(home: context.env.home, excluding: ownName) {
            guard let first = caches.first else { continue }
            let name = AppCacheOwnership.ownerFolderName(of: first)
            let owner = AppCacheOwnership.runningOwner(ofFolder: name, processes: context.processes)
            // A browser's profile caches are listed with its other caches, under Browser caches.
            if AppCacheOwnership.isBrowser(name) || owner.map(AppCacheOwnership.isBrowser) == true {
                // They used to be in this row, so skipping it for good still leaves them out.
                guard !isSkipped else { continue }
                let bytes = caches.map(DirectorySizer.size(of:)).reduce(SizeInfo.zero, +).bytes
                if bytes > 0 {
                    browsers.add(AppCacheOwnership.browserName(ofFolder: name, apps: context.env.apps), folders: caches, bytes: bytes)
                }
                continue
            }
            if let owner {
                if !isSkipped { openApps[owner, default: []] += caches }
                continue
            }
            let bytes = caches.map(DirectorySizer.size(of:)).reduce(SizeInfo.zero, +).bytes
            if bytes > 0 { eligible.append((name, caches, bytes)) }
        }

        let total = eligible.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > 0 else { return nil }
        let largest = ScanFormatting.largest(eligible.map { ($0.app, $0.bytes) })
        return CleanupItem(
            id: "general.appWebCaches",
            group: .general,
            title: "Web caches in apps",
            explanation: "Page, script and graphics caches that apps built on web technology, such as Claude, VS Code and Slack, keep in their Application Support folder. Re-created when the app next opens.",
            detail: [ScanFormatting.count(eligible.count, "app"), largest].compactMap { $0 }.joined(separator: " · "),
            sizeBytes: total,
            actions: [CleanupAction(
                id: "delete",
                title: "Delete",
                operation: .deleteContents(eligible.flatMap(\.caches)),
                regeneration: .automatic,
                explanation: "Deleted. Apps re-create their caches."
            )],
            isRecommended: true,
            inUseCheck: .appCacheOwners,
            entries: eligible.map { app in
                CleanupEntry(id: app.app, title: app.app,
                             detail: app.caches.map(\.path).joined(separator: "\n"), sizeBytes: app.bytes,
                             operations: ["delete": .deleteContents(app.caches)],
                             location: app.caches.first?.deletingLastPathComponent())
            }.sorted { ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0) },
            isWebCache: true
        )
    }

    /// Update packages Google's updater keeps for Chrome and its other apps.
    static func googleUpdateDownloads(_ context: ScanContext) -> CleanupItem? {
        let folder = context.env.path("Library/Application Support/Google/GoogleUpdater/crx_cache")
        let size = DirectorySizer.size(of: folder)
        guard size.bytes > 0 else { return nil }
        let check = InUseCheck.runningApp(bundleIDPrefixes: ["com.google.googleupdater"], executableNames: ["GoogleUpdater"], name: "Google Updater")
        return CleanupItem(
            id: "general.googleUpdates",
            group: .general,
            title: "Google update downloads",
            explanation: "Update packages Google's updater downloaded for Chrome and its other apps. Downloaded again if an update needs them.",
            sizeBytes: size.bytes,
            actions: [CleanupAction(
                id: "delete",
                title: "Delete",
                operation: .deleteContents([folder]),
                regeneration: .redownloaded,
                explanation: "Deleted. Downloaded again when needed."
            )],
            isRecommended: true,
            blockedReason: inUseReason(for: check, processes: context.processes),
            inUseCheck: check,
            // Chrome's updater: listed with the browser's caches.
            isWebCache: true
        )
    }

    static func oldLogs(_ context: ScanContext) -> CleanupItem? {
        let age = context.settings.logAge
        let cutoff = context.env.now().addingTimeInterval(-age)
        let (files, total, stamps, sizes) = OldFiles.find(in: context.env.path("Library/Logs"), before: cutoff, stamps: true)

        guard total > 0 else { return nil }
        return CleanupItem(
            id: "general.logs",
            group: .general,
            title: "Old logs and crash reports",
            explanation: "Diagnostic logs and crash reports older than \(ageDescription(age)). Apps keep writing new ones as they run.",
            detail: ScanFormatting.count(files.count, "file"),
            sizeBytes: total,
            actions: [CleanupAction(
                id: "delete",
                title: "Delete",
                operation: .delete(files),
                regeneration: .automatic,
                explanation: "Deleted. Logs from the last \(ageDescription(age).replacingOccurrences(of: "a ", with: "")) stay."
            )],
            isRecommended: true,
            // Listed here, with the sizes just read, so the entry builder doesn't measure each again.
            entries: CleanupEntryBuilder.deleting(files, sizes: sizes, actionID: "delete", stamps: stamps),
            changeStamps: stamps
        )
    }

    /// 86 400 → "a day", 7 days → "a week", 30 days → "a month", 90 days → "3 months".
    static func ageDescription(_ age: TimeInterval) -> String {
        let days = Int((age / 86_400).rounded())
        switch days {
        case ...1:  return "a day"
        case 7:     return "a week"
        case 14:    return "2 weeks"
        case 30:    return "a month"
        case 90:    return "3 months"
        default:    return days % 30 == 0 ? "\(days / 30) months" : "\(days) days"
        }
    }

    static func trash(_ context: ScanContext) -> CleanupItem? {
        let trash = context.env.path(".Trash")
        guard context.exists(trash) else { return nil }

        let explanation = "Files you've already moved to the Trash. Emptying it deletes them for good."
        let action = CleanupAction(
            id: "empty",
            title: "Empty",
            operation: .deleteContents([trash]),
            regeneration: .permanent,
            explanation: "Deletes everything in the Trash. This can't be undone."
        )

        guard let contents = try? FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil, options: []) else {
            return CleanupItem(
                id: "general.trash",
                group: .general,
                title: "Trash",
                explanation: explanation,
                sizeBytes: 0,
                actions: [action],
                isRecommended: false,
                blockedReason: "CachePop needs Full Disk Access to see inside the Trash.",
                needsFullDiskAccess: true
            )
        }

        let size = DirectorySizer.size(ofAll: contents)
        guard size.bytes > 0 else { return nil }
        let visible = contents.filter { $0.lastPathComponent != ".DS_Store" }
        return CleanupItem(
            id: "general.trash",
            group: .general,
            title: "Trash",
            explanation: explanation,
            detail: ScanFormatting.count(visible.count, "item"),
            sizeBytes: size.bytes,
            actions: [action],
            isRecommended: false,
            warning: "Emptying the Trash can't be undone."
        )
    }
}

/// Decides whether a folder in `~/Library/Caches` belongs to an app that's open right now.
/// Each browser's cache folders as the scan finds them, wherever they are, for Browser caches.
nonisolated struct BrowserCacheSources: Sendable {
    struct Source: Sendable {
        let name: String
        var folders: [URL]
        var bytes: Int64
        /// What locks its entry: its own app open, or Safari's own check.
        var inUseCheck: InUseCheck?
    }

    private(set) var sources: [Source] = []

    /// Adds folders to the browser of this name, so one browser is one entry.
    mutating func add(_ name: String, folders: [URL], bytes: Int64, inUseCheck: InUseCheck? = nil) {
        var source = sources.first { $0.name == name } ?? Source(name: name, folders: [], bytes: 0)
        for folder in folders where !source.folders.contains(folder) { source.folders.append(folder) }
        source.bytes += bytes
        if let inUseCheck { source.inUseCheck = inUseCheck }
        if let index = sources.firstIndex(where: { $0.name == name }) {
            sources[index] = source
        } else {
            sources.append(source)
        }
    }
}

nonisolated extension BrowserCacheSources.Source {
    /// Safari's own check, or the browser's folders' apps.
    var check: InUseCheck {
        inUseCheck ?? .openAppCaches(ownerFolders: Set(folders.map(AppCacheOwnership.ownerFolderName(of:))).sorted())
    }
}

/// Entries locked on their own: an open browser's caches inside Browser caches.
nonisolated enum EntryLocks {
    /// Locks each entry whose own check finds it in use and unlocks the rest. The whole item is
    /// locked only when every entry is.
    static func apply(to item: inout CleanupItem, processes: ProcessSnapshot) {
        guard item.hasEntryLocks else { return }
        for index in item.entries.indices where item.entries[index].inUseCheck.followsOpenApps {
            item.entries[index].blockedReason = inUseReason(for: item.entries[index].inUseCheck, processes: processes)
        }
        guard !item.needsFullDiskAccess else { return }
        item.blockedReason = item.entries.allSatisfy(\.isBlocked) ? reason(for: item.lockedEntries) : nil
    }

    /// "Safari is open. Quit it to clean this.", or for several "Google Chrome and Safari are
    /// open. Quit them to clean this."
    static func reason(for locked: [CleanupEntry]) -> String? {
        guard let first = locked.first else { return nil }
        guard locked.count > 1 else { return first.blockedReason }
        return "\(ListFormatter.localizedString(byJoining: locked.map(\.title))) are open. Quit them to clean this."
    }
}

nonisolated enum AppCacheOwnership {
    /// The folder that names a cache's app: the cache folder itself in ~/Library/Caches, or
    /// the app's folder for a cache inside Application Support ("Claude/Cache" → "Claude").
    static func ownerFolderName(of cache: URL) -> String {
        let parts = cache.pathComponents
        if let index = parts.firstIndex(of: "Containers"), parts.count > index + 4,
           Array(parts[(index + 2)...(index + 4)]) == ["Data", "Library", "Caches"] {
            return parts[index + 1]
        }
        let parent = cache.deletingLastPathComponent()
        if parent.lastPathComponent.lowercased().hasPrefix("androidstudio"),
           parent.deletingLastPathComponent().lastPathComponent.lowercased() == "google" {
            return "com.google.android.studio"
        }
        if parent.deletingLastPathComponent().lastPathComponent.lowercased() == "jetbrains",
           let product = IDECachePolicy.product(for: parent.lastPathComponent) {
            return product.bundleID
        }
        if let index = parts.firstIndex(of: "Application Support"), parts.count > index + 1 {
            let app = parts[index + 1]
            if ["google", "bravesoftware"].contains(app.lowercased()), parts.count > index + 2 { return parts[index + 2] }
            return app
        }
        return parent.deletingLastPathComponent().lastPathComponent == "Application Support"
            ? parent.lastPathComponent
            : cache.lastPathComponent
    }

    /// Parts of a bundle identifier that say nothing about which app it is.
    private static let genericComponents: Set<String> = [
        "com", "org", "net", "io", "app", "apps", "co", "de", "uk", "dev", "mac", "macos",
        "apple", "desktop", "helper", "agent", "client", "inc", "www", "company", "us"
    ]

    /// First labels that mark a folder name as a reverse-domain identifier.
    static let reverseDomainPrefixes: Set<String> = [
        "com", "org", "net", "io", "co", "app", "company", "us", "de", "uk", "dev", "me", "ai", "eu"
    ]

    /// Cache folders whose names don't follow their app's bundle identifier. Browsers matter
    /// most: clearing a running browser's cache makes it reload and can glitch until restart.
    static let knownOwners: [String: [String]] = [
        "bravesoftware": ["com.brave.browser"],
        "microsoftedge": ["com.microsoft.edgemac"],
        "microsoft": ["com.microsoft.edgemac"],
        "google": ["com.google.chrome"],
        "chrome": ["com.google.chrome"],
        "chromium": ["org.chromium.chromium"],
        "mozilla": ["org.mozilla.firefox"],
        "firefox": ["org.mozilla.firefox"],
        "vivaldi": ["com.vivaldi.vivaldi"],
        "operasoftware": ["com.operasoftware.opera"],
        "arc": ["company.thebrowser.browser"]
    ]

    /// Returns the open app's name, or nil when no open app seems to own the folder.
    ///
    /// Errs towards "owned": a cache left alone costs a little space, a cache cleared under a
    /// running app can make it misbehave.
    /// Whether a cache folder or an app, by any name it goes by ("BraveSoftware", "Google
    /// Chrome", "org.mozilla.firefox"), is a web browser.
    static func isBrowser(_ name: String) -> Bool {
        let key = normalized(name)
        return browserNames.contains(key) || browserNameParts.contains { key.contains($0) }
    }

    /// A browser's name for a cache folder of it, the same for all its folders ("BraveSoftware",
    /// "Brave-Browser", "com.brave.Browser"), so a browser is one entry under Browser caches:
    /// the installed app's name where it's found, else the browser's usual name.
    static func browserName(ofFolder folder: String, apps: any AppCataloging) -> String {
        let key = normalized(folder)
        let alias = browserAliases[key]
        let named = AppCacheDiscovery.displayName(ofFolder: alias?.folder ?? folder, apps: apps)
        if named != (alias?.folder ?? folder) { return named }
        return alias?.name ?? folder
    }

    /// Each browser's folder names, normalized, with a folder `knownOwners` knows it by and its name.
    private static let browserAliases: [String: (folder: String, name: String)] = {
        let browsers: [(folder: String, name: String, keys: [String])] = [
            ("Chrome", "Google Chrome", ["google", "chrome", "comgooglechrome"]),
            ("BraveSoftware", "Brave Browser", ["bravesoftware", "bravebrowser", "combravebrowser"]),
            ("MicrosoftEdge", "Microsoft Edge", ["microsoftedge", "edgemac", "commicrosoftedgemac"]),
            ("Firefox", "Firefox", ["mozilla", "firefox", "orgmozillafirefox"]),
            ("Chromium", "Chromium", ["chromium", "orgchromiumchromium"]),
            ("Vivaldi", "Vivaldi", ["vivaldi", "comvivaldivivaldi"]),
            ("OperaSoftware", "Opera", ["operasoftware", "comoperasoftwareopera"]),
            ("Arc", "Arc", ["arc", "companythebrowserbrowser"])
        ]
        var aliases: [String: (folder: String, name: String)] = [:]
        for browser in browsers {
            for key in browser.keys { aliases[key] = (browser.folder, browser.name) }
        }
        return aliases
    }()

    private static let browserNames: Set<String> = ["arc", "dia", "edge", "opera", "orion", "safari", "zen"]
    private static let browserNameParts = [
        "chrome", "chromium", "brave", "firefox", "librewolf", "waterfox", "microsoftedge", "edgemac", "operasoftware",
        "operagx", "vivaldi", "thebrowser", "duckduckgo", "kagimacos", "zenbrowser", "torbrowser", "yandexbrowser",
        "safaritechnologypreview"
    ]

    /// "Brave Browser Helper (Renderer)" → "Brave Browser": a helper goes by its app's name.
    static func appName(ofProcessNamed name: String) -> String {
        name.range(of: " Helper").map { String(name[..<$0.lowerBound]) } ?? name
    }

    /// Where the running app that `runningOwner` named is, for showing its icon. A helper
    /// answers with the app it is inside. nil when the snapshot doesn't say.
    static func bundlePath(ofAppNamed name: String, processes: ProcessSnapshot) -> String? {
        func shortestFirst(_ first: String, _ second: String) -> Bool { (first.count, first) < (second.count, second) }
        func outermostApp(_ path: String) -> String? {
            if let inner = path.range(of: ".app/") { return String(path[..<inner.lowerBound]) + ".app" }
            return path.hasSuffix(".app") ? path : nil
        }
        // The app before its helpers, and the same answer every time.
        let owners = processes.runningAppNames.filter { appName(ofProcessNamed: $0.value) == name }.keys.sorted(by: shortestFirst)
        for bundleID in owners where !processes.isAppExtension(bundleID) {
            let bundles = (processes.runningAppPaths[bundleID] ?? []).compactMap(outermostApp)
            if let path = bundles.sorted(by: shortestFirst).first { return path }
        }
        return nil
    }

    static func runningOwner(ofFolder folder: String, processes: ProcessSnapshot) -> String? {
        let lower = folder.lowercased()
        if lower == "com.google.android.studio" {
            return inUseReason(for: IDECacheScanner.inUseCheck, processes: processes) == nil ? nil : "Android Studio"
        }
        // Shortest identifier first, so an app is named before its helpers ("Brave Browser",
        // not "Brave Browser Helper") and the answer is the same every time.
        let running = processes.runningAppBundleIDs.sorted { ($0.count, $0) < ($1.count, $1) }
        func name(_ bundleID: String) -> String {
            appName(ofProcessNamed: processes.runningAppNames[bundleID] ?? bundleID)
        }
        // An extension owns only its own caches, never its app's ("ServiceExtension" can run
        // while WhatsApp is closed, and nobody could quit it to clean WhatsApp's).
        let apps = running.filter { !processes.isAppExtension($0) }

        // "com.spotify.client", "com.tinyspeck.slackmacgap.ShipIt", "md.obsidian.helper":
        // compare identifiers.
        let labels = lower.split(separator: ".").map(String.init)
        if labels.count >= 2, let first = labels.first {
            let owner = running.first { lower == $0 || lower.hasPrefix($0 + ".") }
                ?? apps.first { $0.hasPrefix(lower + ".") }
            if let owner { return name(owner) }
            if reverseDomainPrefixes.contains(first) { return nil }
        }

        // "BraveSoftware", "Microsoft Edge", "Google": compare names.
        let folderKey = normalized(folder)
        guard !folderKey.isEmpty else { return nil }

        if let ids = knownOwners[folderKey],
           let owner = apps.first(where: { id in ids.contains { id == $0 || id.hasPrefix($0 + ".") } }) {
            return name(owner)
        }

        // An exact match names the app better than a partial one, so look for those first.
        var partial: String?
        for bundleID in apps {
            if normalized(name(bundleID)) == folderKey { return name(bundleID) }

            let components = bundleID.split(separator: ".").map(String.init).filter { !genericComponents.contains($0) }
            for component in components.map(normalized) where !component.isEmpty {
                if component == folderKey { return name(bundleID) }
                // "brave" ↔ "bravesoftware", "edgemac" ↔ "edge"; short words only match exactly.
                if partial == nil, component.count >= 4, folderKey.count >= 4,
                   folderKey.hasPrefix(component) || component.hasPrefix(folderKey) {
                    partial = name(bundleID)
                }
            }
        }
        return partial
    }

    /// Lowercase letters and digits only: "Microsoft Edge" → "microsoftedge".
    static func normalized(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}

// MARK: - Shared

/// Why an item can't be cleaned right now, from what's running. Simulator checks need simctl,
/// so the engine handles those separately.
nonisolated func inUseReason(for check: InUseCheck, processes: ProcessSnapshot) -> String? {
    let unknown = "Couldn't check whether this is in use. Scan again in a moment."
    switch check {
    case .buildTools:
        guard processes.executableListAvailable else { return unknown }
        return processes.runningBuildTool.map { "A build is running (\($0)). Clean again when it finishes." }
    case .appBuild(let bundleID, let path):
        if let reason = inUseReason(for: .buildTools, processes: processes) { return reason }
        guard processes.commandLinesAvailable else { return unknown }
        if processes.runningAppPaths.values.contains(where: { paths in
            paths.contains { $0 == path || $0.hasPrefix(path + "/") }
        }) {
            return "This app build is running. Quit it before cleaning this copy."
        }
        if processes.runningAppBundleIDs.contains(bundleID) {
            guard let paths = processes.runningAppPaths[bundleID], !paths.isEmpty, !paths.contains("") else {
                return "This app is open and its location couldn't be checked. Quit it first."
            }
            if paths.contains(where: { $0.contains("/AppTranslocation/") }) {
                return "This app build is running. Quit it before cleaning this copy."
            }
        }
        if processes.commandLines.contains(where: { $0.contains(path + "/") }) {
            return "This app build is running. Quit it before cleaning this copy."
        }
        return nil
    case .gradleDaemon:
        guard processes.commandLinesAvailable else { return unknown }
        return processes.isGradleDaemonRunning
            ? "A Gradle daemon is running. Stop it with ./gradlew --stop, then clean."
            : nil
    case .runningApp(let prefixes, let executables, let name):
        guard executables.isEmpty || processes.executableListAvailable else { return unknown }
        if !processes.executableNames.isDisjoint(with: executables)
            || !processes.runningAppBundleIDs.isDisjoint(with: prefixes) {
            return "\(name) is open. Quit it to clean this."
        }
        // A bundle identifier is a component hierarchy, not an arbitrary text prefix.
        // SafariPlatformSupport.Helper can run for other apps while Safari is closed.
        let background = processes.runningAppBundleIDs.contains { id in
            prefixes.contains { id.hasPrefix($0 + ".") }
        }
        return background ? "\(name) background processes are running. Quit \(name) completely to clean this." : nil
    case .androidEmulator(let name):
        guard processes.commandLinesAvailable else { return unknown }
        return AndroidScanner.isRunning(avd: name, processes: processes)
            ? "This emulator is running. Close it in Android Studio first."
            : nil
    case .openAppCaches(let folders):
        let owner = folders.lazy.compactMap { AppCacheOwnership.runningOwner(ofFolder: $0, processes: processes) }.first
        return owner.map { "\($0) is open. Quit it to clean this." }
    case .projectBuilds(let folder):
        if let reason = inUseReason(for: .buildTools, processes: processes) { return reason }
        guard processes.commandLinesAvailable else { return unknown }
        return processes.commandLines.contains { ProjectBuildScanner.mentions($0, folder: folder) }
            ? "Something is running from this project. Stop it, then clean."
            : nil
    case .none, .simulator, .simulatorSet, .anySimulator, .appCacheOwners:
        return nil
    }
}
