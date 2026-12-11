import Foundation
import Security

// MARK: - Android emulators

/// Android emulators (AVDs) and the SDK system images no emulator uses. Reported under
/// "Simulators & emulators" alongside Apple's simulators.
nonisolated enum AndroidScanner {
    /// Files an emulator recreates from its system image on the next boot.
    static let userDataFiles = ["userdata-qemu.img", "userdata-qemu.img.qcow2", "cache.img", "cache.img.qcow2", "snapshots"]

    static func scan(_ context: ScanContext) -> CleanupGroup {
        let env = context.env
        var emulators: [CleanupItem] = []
        var images: [CleanupItem] = []

        let avdFolder = env.path(".android/avd")
        var usedImages = Set<String>()
        /// Emulators whose system image couldn't be checked, such as on a disk that isn't connected.
        var unchecked: [String] = []

        for ini in FileManager.default.children(of: avdFolder) where ini.pathExtension == "ini" {
            let name = ini.deletingPathExtension().lastPathComponent
            let folder = avdFolder.appendingPathComponent("\(name).avd", isDirectory: true)
            if let used = systemImages(ini: ini, folder: folder, androidHome: env.path(".android")) {
                usedImages.formUnion(used)
            } else {
                unchecked.append(name.replacingOccurrences(of: "_", with: " "))
            }
            // Only the usual folder can be cleaned, wherever the emulator keeps its files.
            guard FileManager.default.isDirectory(folder) else { continue }

            let config = keyValues(in: folder.appendingPathComponent("config.ini"))

            let size = DirectorySizer.size(of: folder)
            let running = isRunning(avd: name, processes: context.processes)
            let wipeTargets = userDataFiles.map { folder.appendingPathComponent($0) }.filter { context.exists($0) }
            let lastUsed = ScanFormatting.relative(lastUsedDate(of: folder), now: env.now())
            let image = config["image.sysdir.1"].map(imageDescription)

            var actions: [CleanupAction] = []
            if !wipeTargets.isEmpty {
                actions.append(CleanupAction(
                    id: "wipe",
                    title: "Wipe Data",
                    operation: .delete(wipeTargets),
                    regeneration: .permanent,
                    explanation: "Removes its apps and data. The emulator stays and starts fresh."
                ))
            }
            actions.append(CleanupAction(
                id: "delete",
                title: "Delete",
                operation: .delete([folder, ini]),
                regeneration: .permanent,
                explanation: "Removes the emulator. Create a new one in Android Studio if you need it."
            ))

            emulators.append(CleanupItem(
                id: "simulators.android.\(name)",
                group: .simulators,
                title: config["avd.ini.displayname"] ?? name.replacingOccurrences(of: "_", with: " "),
                explanation: "An Android emulator, with the apps and data installed on it.",
                detail: [image, running ? "Running" : nil, lastUsed.map { "Used \($0)" }].compactMap { $0 }.joined(separator: " · "),
                sizeBytes: size.bytes,
                actions: actions,
                isRecommended: false,
                blockedReason: running ? "This emulator is running. Close it in Android Studio first." : nil,
                inUseCheck: .androidEmulator(name: name)
            ))
        }

        // System images, three levels down: android-34/google_apis_playstore/arm64-v8a
        let imagesFolder = env.path("Library/Android/sdk/system-images")
        let apis = unchecked.isEmpty ? FileManager.default.children(of: imagesFolder) : []
        for api in apis where FileManager.default.isDirectory(api) {
            for tag in FileManager.default.children(of: api) where FileManager.default.isDirectory(tag) {
                for abi in FileManager.default.children(of: tag) where FileManager.default.isDirectory(abi) {
                    let relative = "\(api.lastPathComponent)/\(tag.lastPathComponent)/\(abi.lastPathComponent)"
                    guard !usedImages.contains(relative.lowercased()) else { continue }
                    let size = DirectorySizer.size(of: abi)
                    guard size.bytes > 0 else { continue }
                    images.append(CleanupItem(
                        id: "simulators.androidImage.\(relative)",
                        group: .simulators,
                        title: "\(androidVersion(api.lastPathComponent)) system image",
                        explanation: "No emulator uses this system image. Download it again in Android Studio › SDK Manager if you need it.",
                        detail: "\(tagName(tag.lastPathComponent)) · \(abi.lastPathComponent)",
                        sizeBytes: size.bytes,
                        actions: [CleanupAction(
                            id: "delete",
                            title: "Delete",
                            operation: .delete([abi]),
                            regeneration: .redownloaded,
                            explanation: "Deleted. Android Studio downloads it again when an emulator needs it."
                        )],
                        isRecommended: true
                    ))
                }
            }
        }

        var group = CleanupGroup(
            kind: .simulators,
            items: images.sorted { $0.sizeBytes > $1.sizeBytes } + emulators.sorted { $0.sizeBytes > $1.sizeBytes }
        )
        if !unchecked.isEmpty, FileManager.default.isDirectory(imagesFolder) {
            let names = ListFormatter.localizedString(byJoining: unchecked.sorted())
            group.notes.append("Android system images aren't listed because CachePop couldn't check which one \(names) \(unchecked.count == 1 ? "uses" : "use").")
        }
        return group
    }

    /// The system images an emulator uses, or nil when that can't be checked. Its `.ini` says
    /// where its files are, which can be anywhere: `path`, or `path.rel` inside `~/.android`.
    /// Every place that exists counts. If none does, the emulator has been deleted. These places
    /// are only ever read.
    private static func systemImages(ini: URL, folder: URL, androidHome: URL) -> Set<String>? {
        let location = keyValues(in: ini)
        let path = location["path"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
        let relative = location["path.rel"].map { androidHome.appendingPathComponent($0, isDirectory: true) }
        // Missing but not gone means it's on a disk that isn't connected.
        if let path, !FileManager.default.isDirectory(path), !ProjectLeftoversScanner.isGone(path.path) { return nil }
        let found = [path, relative, folder].compactMap { $0 }.filter { FileManager.default.isDirectory($0) }
        guard !found.isEmpty else { return [] }
        let images = found.compactMap { keyValues(in: $0.appendingPathComponent("config.ini"))["image.sysdir.1"] }
        return images.isEmpty ? nil : Set(images.map(normalizedImagePath))
    }

    /// The emulator process is `qemu-system-…` started with `-avd Name` (or `@Name`).
    static func isRunning(avd name: String, processes: ProcessSnapshot) -> Bool {
        processes.commandLines.contains { line in
            (line.contains("qemu-system") || line.contains("emulator"))
                && (line.contains("-avd \(name)") || line.contains("@\(name)"))
        }
    }

    static func keyValues(in file: URL) -> [String: String] {
        guard let data = MetadataReader.data(from: file), let text = String(data: data, encoding: .utf8) else { return [:] }
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { values[parts[0]] = parts[1] }
        }
        return values
    }

    /// "system-images/android-34/google_apis/arm64-v8a/" → "android-34/google_apis/arm64-v8a"
    static func normalizedImagePath(_ sysdir: String) -> String {
        var path = sysdir.replacingOccurrences(of: "\\", with: "/")
        if path.hasPrefix("system-images/") { path.removeFirst("system-images/".count) }
        while path.hasSuffix("/") { path.removeLast() }
        return path.lowercased()
    }

    static func imageDescription(_ sysdir: String) -> String {
        let parts = normalizedImagePath(sysdir).split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return sysdir }
        return "\(androidVersion(parts[0])) · \(tagName(parts[1]))"
    }

    /// "android-34" → "Android 14 (API 34)"
    static func androidVersion(_ folder: String) -> String {
        let api = folder.replacingOccurrences(of: "android-", with: "")
        let names = ["36": "16", "35": "15", "34": "14", "33": "13", "32": "12L", "31": "12", "30": "11", "29": "10", "28": "9"]
        if let name = names[api] { return "Android \(name) (API \(api))" }
        return Int(api) != nil ? "Android API \(api)" : folder
    }

    static func tagName(_ tag: String) -> String {
        switch tag {
        case "google_apis_playstore": "Google Play"
        case "google_apis": "Google APIs"
        case "default": "AOSP"
        default: tag.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private static func lastUsedDate(of folder: URL) -> Date? {
        let candidates = [folder.appendingPathComponent("userdata-qemu.img.qcow2"),
                          folder.appendingPathComponent("userdata-qemu.img"), folder]
        return candidates.lazy.compactMap {
            try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }.first
    }
}

// MARK: - Docker

/// Docker's build cache and images no container uses, cleaned with Docker's own commands.
/// Containers and volumes are never touched: they can hold data.
nonisolated enum DockerScanner {
    static func scan(_ context: ScanContext) async -> CleanupGroup {
        guard let docker = context.tools.docker else {
            return CleanupGroup(kind: .developerCaches, items: [])
        }

        let df = ToolCommand(executable: docker, arguments: ["system", "df", "--format", "{{json .}}"])
        guard let output = try? await context.env.commands.run(df, timeout: 60), output.succeeded else {
            return CleanupGroup(kind: .developerCaches, items: [], notes: [
                "Docker isn't running, so its images and build cache couldn't be measured. Start Docker and scan again."
            ])
        }

        let usage = DockerOutput.reclaimable(fromSystemDF: output.stdout)
        var items: [CleanupItem] = []

        if let bytes = usage["Build Cache"], bytes > 0 {
            items.append(CleanupItem(
                id: "dev.docker.buildCache",
                group: .developerCaches,
                title: "Docker build cache",
                explanation: "Layers Docker keeps to speed up builds. The next docker build runs every step again, so it takes longer.",
                sizeBytes: bytes,
                actions: [CleanupAction(
                    id: "prune",
                    title: "Clear",
                    operation: .command(ToolCommand(executable: docker, arguments: ["builder", "prune", "--all", "--force"])),
                    regeneration: .automatic,
                    explanation: "Runs docker builder prune. Images and containers stay."
                )],
                isRecommended: false, affectedFolders: ["Library/Containers/com.docker.docker", ".orbstack", ".colima"].map(context.env.path)
            ))
        }

        if let bytes = usage["Images"], bytes > 0 {
            items.append(CleanupItem(
                id: "dev.docker.images",
                group: .developerCaches,
                title: "Unused Docker images",
                explanation: "Images no container uses. Docker pulls the ones from a registry again when you need them. Images you built yourself aren't downloaded again: you'd have to build them again.",
                sizeBytes: bytes,
                actions: [CleanupAction(
                    id: "prune",
                    title: "Remove",
                    operation: .command(ToolCommand(executable: docker, arguments: ["image", "prune", "--all", "--force"])),
                    regeneration: .redownloaded,
                    explanation: "Runs docker image prune. Images in use stay."
                )],
                isRecommended: false, affectedFolders: ["Library/Containers/com.docker.docker", ".orbstack", ".colima"].map(context.env.path)
            ))
        }

        let notes = items.isEmpty ? [] : ["Docker containers and volumes are never touched — they can hold your data."]
        return CleanupGroup(kind: .developerCaches, items: items, notes: notes)
    }
}

nonisolated enum DockerOutput {
    /// `docker system df --format '{{json .}}'` prints one JSON object per line, e.g.
    /// `{"Type":"Images","Reclaimable":"1.2GB (47%)",…}`. Returns reclaimable bytes by type.
    static func reclaimable(fromSystemDF output: String) -> [String: Int64] {
        var result: [String: Int64] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = object["Type"] as? String,
                  let reclaimable = object["Reclaimable"] as? String else { continue }
            result[type] = bytes(fromHumanSize: reclaimable)
        }
        return result
    }

    /// "1.234GB (47%)" → 1 234 000 000. Docker counts in powers of 1000.
    static func bytes(fromHumanSize text: String) -> Int64 {
        let token = text.split(separator: " ").first.map(String.init) ?? text
        let number = token.prefix { $0.isNumber || $0 == "." }
        let unit = token.dropFirst(number.count).uppercased()
        guard let value = Double(number) else { return 0 }
        let multiplier: Double = switch unit {
        case "KB": 1e3
        case "MB": 1e6
        case "GB": 1e9
        case "TB": 1e12
        default: 1
        }
        return Int64(value * multiplier)
    }
}

// MARK: - iPhone and iPad

/// Device backups Finder made and iOS restore files it downloaded.
nonisolated enum DeviceFilesScanner {
    static let updateFolders = ["iPhone Software Updates", "iPad Software Updates", "iPod Software Updates"]

    static func scan(_ context: ScanContext) -> CleanupGroup {
        let env = context.env
        var items: [CleanupItem] = []

        // Restore files
        let updates = updateFolders
            .map { env.path("Library/iTunes/\($0)") }
            .flatMap { FileManager.default.children(of: $0) }
            .filter { $0.pathExtension.lowercased() == "ipsw" }
        let updateSize = DirectorySizer.size(ofAll: updates)
        if updateSize.bytes > 0 {
            items.append(CleanupItem(
                id: "devices.updates",
                group: .devices,
                title: "iOS and iPadOS update files",
                explanation: "Software Finder downloaded to update or restore an iPhone or iPad. Downloaded again if you restore a device.",
                detail: [ScanFormatting.count(updates.count, "file"), updates.map(\.lastPathComponent).sorted().prefix(2).joined(separator: ", ")]
                    .joined(separator: " · "),
                sizeBytes: updateSize.bytes,
                actions: [CleanupAction(
                    id: "delete",
                    title: "Delete",
                    operation: .delete(updates),
                    regeneration: .redownloaded,
                    explanation: "Deleted. Finder downloads the software again when it needs it."
                )],
                isRecommended: true
            ))
        }

        // Backups, one item per device
        let backups = env.path(PathSafety.deviceBackupsRoot)
        if context.exists(backups) {
            if let folders = try? FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for folder in folders where FileManager.default.isDirectory(folder) {
                    if let item = backupItem(folder, now: env.now()) { items.append(item) }
                }
            } else {
                items.append(CleanupItem(
                    id: "devices.backups",
                    group: .devices,
                    title: "iPhone and iPad backups",
                    explanation: "Local backups Finder made of your devices.",
                    sizeBytes: 0,
                    actions: [CleanupAction(id: "trash", title: "Move to Trash", operation: .moveToTrash([]),
                                            regeneration: .movedToTrash, explanation: "Moved to the Trash.")],
                    isRecommended: false,
                    blockedReason: "CachePop needs Full Disk Access to see device backups.",
                    needsFullDiskAccess: true
                ))
            }
        }

        return CleanupGroup(kind: .devices, items: recommendedFirst(items))
    }

    static func backupItem(_ folder: URL, now: Date) -> CleanupItem? {
        let size = DirectorySizer.size(of: folder)
        guard size.bytes > 0 else { return nil }
        let info = NSDictionary(contentsOf: folder.appendingPathComponent("Info.plist")) as? [String: Any] ?? [:]
        let name = info["Device Name"] as? String ?? info["Display Name"] as? String ?? "Device backup"
        let version = (info["Product Version"] as? String).map { "iOS \($0)" }
        let date = info["Last Backup Date"] as? Date
            ?? (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let backedUp = ScanFormatting.relative(date, now: now).map { "Backed up \($0)" }

        return CleanupItem(
            id: "devices.backup.\(folder.lastPathComponent)",
            group: .devices,
            title: "Backup of \(name)",
            explanation: "A local backup Finder made of this device. Keep it if it's your only backup of a device you still use.",
            detail: [version, backedUp].compactMap { $0 }.joined(separator: " · "),
            sizeBytes: size.bytes,
            actions: [CleanupAction(
                id: "trash",
                title: "Move to Trash",
                operation: .moveToTrash([folder]),
                regeneration: .movedToTrash,
                explanation: "Moved to the Trash, so you can put it back until you empty the Trash."
            )],
            isRecommended: false,
            warning: "Once the Trash is emptied this backup is gone. Back up again in Finder or iCloud first if you need one."
        )
    }
}

// MARK: - Deleted apps

/// Settings and data apps leave behind after they've been deleted.
///
/// Only entries named like an app identifier are considered, never Apple's, and only when no
/// installed or running app (or another app from the same developer) could own them and
/// nothing has touched them for a month. An app group an installed app is signed to use
/// counts as owned, and a preference file or group container on its own is never enough.
/// Everything goes to the Trash.
nonisolated enum LeftoversScanner {
    /// Leftovers changed more recently than this are probably still used by something.
    static let minimumAge: TimeInterval = 30 * 86_400
    /// Smaller leftovers are listed together in one row.
    static let individualThreshold: Int64 = 1_000_000

    nonisolated enum Kind: Sendable {
        case folder, groupContainer, plist, savedState, cookies
    }

    static let locations: [(path: String, kind: Kind)] = [
        ("Library/Application Support", .folder),
        ("Library/Containers", .folder),
        ("Library/Group Containers", .groupContainer),
        ("Library/Preferences", .plist),
        ("Library/Saved Application State", .savedState),
        ("Library/HTTPStorages", .cookies),
        ("Library/WebKit", .folder)
    ]

    /// Places that only hold an app's own data, so an entry there shows the app was here.
    static let appDataPlaces: Set<String> = [
        "Library/Application Support", "Library/Containers", "Library/Saved Application State"
    ]
    /// Places macOS itself, command-line tools and apps sharing another developer's group write
    /// to as well. An entry there is only offered when the same identifier also left app data
    /// or a cache folder.
    static let sharedPlaces: Set<String> = ["Library/Group Containers", "Library/Preferences"]

    nonisolated struct Leftover: Sendable {
        let appID: String
        var urls: [URL] = []
        var bytes: Int64 = 0
        var newest: Date?
    }

    /// One entry found for an identifier, before deciding whether it's offered.
    private nonisolated struct Found: Sendable {
        let url: URL
        let place: String
        let bytes: Int64
        let modified: Date?
    }

    static func scan(_ context: ScanContext) async -> CleanupGroup {
        let env = context.env
        let installed = context.installedBundleIDs().union(context.processes.runningAppBundleIDs)
        let vendors = Set(installed.map(vendor(of:)))
        let ownID = (Bundle.main.bundleIdentifier ?? "").lowercased()
        let cutoff = env.now().addingTimeInterval(-minimumAge)

        var found: [String: [Found]] = [:]
        var knownCache: [String: Bool] = [:]
        // Read on first need: looking at every installed app's signature takes a moment, even
        // with the signatures kept from earlier scans.
        var ownedGroups: Set<String>?

        for location in locations {
            for url in FileManager.default.children(of: env.path(location.path)) {
                guard let appID = appIdentifier(url.lastPathComponent, kind: location.kind),
                      PathSafety.looksLikeThirdPartyIdentifier(url.lastPathComponent),
                      appID != ownID, !ownID.hasPrefix(appID + "."),
                      !isOwned(appID, installed: installed, vendors: vendors) else { continue }

                let known = knownCache[appID] ?? env.apps.isKnown(bundleID: appID)
                knownCache[appID] = known
                guard !known else { continue }

                // An installed app can use a group that isn't named after it: WhatsApp's
                // signature lists "group.com.facebook.family".
                let groups = ownedGroups ?? installedAppGroups(installed, apps: env.apps)
                ownedGroups = groups
                guard !groups.contains(appID) else { continue }

                found[appID, default: []].append(Found(url: url, place: location.path,
                                                      bytes: DirectorySizer.size(of: url).bytes,
                                                      modified: newestModification(url)))
            }
        }

        let cacheNames = Set(FileManager.default.children(of: env.path("Library/Caches")).map { $0.lastPathComponent.lowercased() })
        let candidates = found.map { appID, entries -> Leftover in
            // A preference file or group container on its own doesn't show an app was deleted.
            let hasAppData = cacheNames.contains(appID) || entries.contains { appDataPlaces.contains($0.place) }
            let offered = hasAppData ? entries : entries.filter { !sharedPlaces.contains($0.place) }
            return Leftover(appID: appID, urls: offered.map(\.url), bytes: offered.reduce(0) { $0 + $1.bytes },
                            newest: offered.compactMap(\.modified).max())
        }
        .filter { ($0.newest ?? .distantPast) < cutoff && $0.bytes > 0 }
        .sorted { $0.bytes > $1.bytes }

        var items: [CleanupItem] = []
        // Like downloads, a skipped app keeps its own row for the Never Clean list to hide, even
        // when it's small enough to share one.
        let skippedIDs = context.settings.neverClean.itemIDs
        let hasOwnRow = { (leftover: Leftover) in
            leftover.bytes >= individualThreshold || skippedIDs.contains("leftovers.\(leftover.appID)")
        }
        let large = candidates.filter(hasOwnRow)
        let small = candidates.filter { !hasOwnRow($0) }

        for leftover in large {
            let name = displayName(leftover.appID)
            let changed = ScanFormatting.relative(leftover.newest, now: env.now()).map { "last changed \($0)" }
            items.append(CleanupItem(
                id: "leftovers.\(leftover.appID)",
                group: .leftovers,
                title: name,
                explanation: "Settings and data left by \(name), which isn't on this Mac any more. If you reinstall it, it starts fresh.",
                detail: [leftover.appID, ScanFormatting.count(leftover.urls.count, "place"), changed].compactMap { $0 }.joined(separator: " · "),
                sizeBytes: leftover.bytes,
                actions: [trashAction(leftover.urls)],
                isRecommended: false
            ))
        }

        if !small.isEmpty {
            let names = small.map { displayName($0.appID) }
            let listed = names.prefix(4).joined(separator: ", ") + (names.count > 4 ? " and \(names.count - 4) more" : "")
            items.append(CleanupItem(
                id: "leftovers.small",
                group: .leftovers,
                title: "Small leftovers of \(ScanFormatting.count(small.count, "app"))",
                explanation: "Settings files left by apps that aren't on this Mac any more.",
                detail: listed,
                sizeBytes: small.reduce(0) { $0 + $1.bytes },
                actions: [trashAction(small.flatMap(\.urls))],
                isRecommended: false,
                entries: small.map { app in
                    CleanupEntry(id: app.appID, title: displayName(app.appID),
                                 detail: app.urls.map(\.path).joined(separator: "\n"), sizeBytes: app.bytes,
                                 operations: ["trash": .moveToTrash(app.urls)], location: app.urls.first)
                }
            ))
        }

        // Data coding tools keep for project folders that are gone.
        items += ProjectLeftoversScanner.scan(context)
        if let broken = BrokenLoginItemsScanner.scan(context) { items.insert(broken, at: 0) }
        return CleanupGroup(kind: .leftovers, items: items)
    }

    private static func trashAction(_ urls: [URL]) -> CleanupAction {
        CleanupAction(
            id: "trash",
            title: "Move to Trash",
            operation: .moveToTrash(urls),
            regeneration: .movedToTrash,
            explanation: "Moved to the Trash, so you can put it back if you reinstall the app."
        )
    }

    /// The app identifier an entry belongs to, lowercased, or nil when it isn't named after one.
    static func appIdentifier(_ name: String, kind: Kind) -> String? {
        var id = name
        switch kind {
        case .folder:
            break
        case .plist:
            guard id.hasSuffix(".plist") else { return nil }
            id = String(id.dropLast(".plist".count))
        case .savedState:
            guard id.hasSuffix(".savedState") else { return nil }
            id = String(id.dropLast(".savedState".count))
        case .cookies:
            if id.hasSuffix(".binarycookies") { id = String(id.dropLast(".binarycookies".count)) }
        case .groupContainer:
            // "ABCDE12345.com.foo.shared" or "group.com.foo.app"
            let labels = id.split(separator: ".", maxSplits: 1).map(String.init)
            if labels.count == 2, labels[0].count == 10, labels[0].allSatisfy({ $0.isUppercase || $0.isNumber }) {
                id = labels[1]
            }
            if id.lowercased().hasPrefix("group.") { id = String(id.dropFirst("group.".count)) }
        }

        let lower = id.lowercased()
        let labels = lower.split(separator: ".")
        guard labels.count >= 3, let first = labels.first,
              AppCacheOwnership.reverseDomainPrefixes.contains(String(first)),
              !lower.hasPrefix("com.apple.") else { return nil }
        return lower
    }

    /// Owned when an installed or running app has this identifier, extends it, or comes from
    /// the same developer ("com.google.keystone" ↔ "com.google.chrome").
    static func isOwned(_ appID: String, installed: Set<String>) -> Bool {
        isOwned(appID, installed: installed, vendors: Set(installed.map(vendor(of:))))
    }

    /// The same, with the installed apps' developers worked out once for a whole scan rather
    /// than for each of the thousands of preference files and folders it checks.
    static func isOwned(_ appID: String, installed: Set<String>, vendors: Set<String>) -> Bool {
        if vendors.contains(vendor(of: appID)) { return true }
        let extended = appID + "."
        return installed.contains { id in
            id == appID || id.hasPrefix(extended) || (appID.hasPrefix(id) && appID.hasPrefix(id + "."))
        }
    }

    /// An identifier's first two parts, which name its developer: "com.google.chrome" → "com.google".
    static func vendor(of id: String) -> String {
        id.split(separator: ".").prefix(2).joined(separator: ".")
    }

    /// App-group names from apps' signatures, as the identifiers `appIdentifier` gives their
    /// group containers: "group.com.facebook.family" → "com.facebook.family".
    static func ownedGroupIdentifiers(_ groupsPerApp: [[String]]) -> Set<String> {
        Set(groupsPerApp.joined().compactMap { appIdentifier($0, kind: .groupContainer) })
    }

    /// The groups every installed or running app may use, wherever macOS knows a copy of it.
    private static func installedAppGroups(_ bundleIDs: Set<String>, apps: any AppCataloging) -> Set<String> {
        var copies: [URL] = []
        for bundleID in bundleIDs {
            guard !Task.isCancelled else { break }
            copies += apps.applicationURLs(bundleID: bundleID)
        }
        return ownedGroupIdentifiers(AppGroupSignatures.shared.groups(ofAppsAt: copies))
    }

    /// The app groups an app's code signature lets it use, e.g. "group.net.whatsapp.family".
    /// Empty when the app isn't signed or declares none. Reads the signature only; nothing runs.
    static func declaredGroups(ofAppAt url: URL) -> [String] {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return [] }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSRequirementInformation), &information) == errSecSuccess,
              let entitlements = (information as? [String: Any])?[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }

    /// "com.figma.desktop" → "Figma"; "com.github.atom" → "Atom".
    static func displayName(_ appID: String) -> String {
        let labels = appID.split(separator: ".").map(String.init)
        let generic: Set<String> = ["github", "gitlab", "electron", "app", "apps", "mac", "macos", "desktop", "inc", "llc"]
        let vendor = labels.count > 1 ? labels[1] : appID
        let last = labels.last ?? appID
        let pick = generic.contains(vendor) || vendor.count < 3 ? last : vendor
        guard let first = pick.first else { return appID }
        return first.uppercased() + pick.dropFirst()
    }

    /// The latest change to an entry or anything directly inside it.
    private static func newestModification(_ url: URL) -> Date? {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        var dates = [(try? url.resourceValues(forKeys: keys))?.contentModificationDate]
        if FileManager.default.isDirectory(url) {
            dates += FileManager.default.children(of: url).prefix(200).map {
                (try? $0.resourceValues(forKeys: keys))?.contentModificationDate
            }
        }
        return dates.compactMap { $0 }.max()
    }
}

/// The app groups apps' signatures declare, kept from one scan to the next for each copy of an
/// app until one of the files its signature depends on changes. Reading every installed app's
/// signature took about 0.17 s of CPU time on each scan of a Mac with 245 copies of apps, and
/// 5 s of waiting while the disk loaded them; checking whether they changed takes under 10 ms.
nonisolated final class AppGroupSignatures: @unchecked Sendable {
    static let shared = AppGroupSignatures()

    private let lock = NSLock()
    private var known: [String: (stamp: [Int64], groups: [String])] = [:]
    private let read: @Sendable (URL) -> [String]

    init(read: @escaping @Sendable (URL) -> [String] = { LeftoversScanner.declaredGroups(ofAppAt: $0) }) {
        self.read = read
    }

    /// How many copies are kept.
    var count: Int { lock.withLock { known.count } }

    /// The groups each of `urls` declares, in the same order. Afterwards only these copies are
    /// kept, so there are never more than a scan found. A stopped scan answers for the copies
    /// it got to and keeps everything as it was.
    func groups(ofAppsAt urls: [URL]) -> [[String]] {
        let before = lock.withLock { known }
        var after: [String: (stamp: [Int64], groups: [String])] = [:]
        var answers: [[String]] = []
        for url in urls {
            guard !Task.isCancelled else { return answers }
            let stamp = Self.stamp(ofAppAt: url)
            let groups: [String]
            if let kept = before[url.path], kept.stamp == stamp {
                groups = kept.groups
            } else {
                groups = autoreleasepool { self.read(url) }
            }
            after[url.path] = (stamp, groups)
            answers.append(groups)
        }
        lock.withLock { known = after }
        return answers
    }

    /// What changes when an app's signature can: an update replaces or rewrites its bundle, its
    /// executables' folder, its Info.plist or its signature's seal (`CodeResources`). Each file's
    /// inode, size, modification and status-change times; the status-change time moves on any
    /// write, even one that keeps the old modification date. Not the bundle's own status-change
    /// time, which also moves when macOS notes that the app was opened.
    static func stamp(ofAppAt url: URL) -> [Int64] {
        let parts: [(relative: String, withStatusTime: Bool)] = [
            ("", false), ("Contents/MacOS", true), ("Contents/Info.plist", true), ("Contents/_CodeSignature/CodeResources", true)
        ]
        return parts.flatMap { part -> [Int64] in
            var info = stat()
            let path = part.relative.isEmpty ? url.path : url.appendingPathComponent(part.relative).path
            guard lstat(path, &info) == 0 else { return [-1] }
            var stamp = [Int64(bitPattern: UInt64(info.st_ino)), Int64(info.st_size),
                         Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec)]
            if part.withStatusTime { stamp += [Int64(info.st_ctimespec.tv_sec), Int64(info.st_ctimespec.tv_nsec)] }
            return stamp
        }
    }
}
