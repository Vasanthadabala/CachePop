import Foundation

nonisolated struct ApplicationDetails: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let path: String
    let bundleIdentifier: String
    let version: String
    /// The app bundle itself.
    let sizeBytes: Int64
    /// When the app was last opened, as Spotlight records it; nil when it has no record.
    let lastUsedDate: Date?
    /// Settings, caches and support files the app keeps in ~/Library; nil until measured.
    var librarySizeBytes: Int64?
    /// When the app arrived on this Mac, for apps with no record of being opened.
    var addedDate: Date? = nil

    /// What the app really takes: the bundle plus its files in your Library.
    var totalSizeBytes: Int64 { sizeBytes + (librarySizeBytes ?? 0) }

    var formattedSize: String { ByteSize.string(sizeBytes) }
    var formattedTotalSize: String { ByteSize.string(totalSizeBytes) }

    /// Apps that ship with macOS live in /System or are protected by SIP (Safari), so moving
    /// them to the Trash fails and the UI must not offer it. Apple apps installed separately —
    /// Xcode, Pages, Keynote — are ordinary apps and can be uninstalled.
    var isProtected: Bool {
        path.hasPrefix("/System/")
            || Self.systemApps.contains(bundleIdentifier.lowercased())
            || bundleIdentifier == Bundle.main.bundleIdentifier
    }

    private static let systemApps: Set<String> = ["com.apple.safari"]

    /// An app's display name without invisible formatting characters: WhatsApp's starts with a
    /// left-to-right mark, which breaks sorting and file-name matching. nil if nothing is left.
    nonisolated static func cleanName(_ name: String) -> String? {
        let visible = String(String.UnicodeScalarView(name.unicodeScalars.filter { $0.properties.generalCategory != .format }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return visible.isEmpty ? nil : visible
    }

    /// Whole calendar days from `date` to today: yesterday evening is one day ago this morning,
    /// however few hours have passed.
    nonisolated static func calendarDays(since date: Date, now: Date = Date()) -> Int {
        let calendar = Calendar.current
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
    }

    var lastUsedText: String {
        guard let lastUsedDate else { return "Unknown" }
        let days = Self.calendarDays(since: lastUsedDate)
        switch days {
        case ..<1:   return "Today"
        case 1:      return "Yesterday"
        case 2..<30: return "\(days) days ago"
        case 30..<365:
            let months = days / 30
            return months == 1 ? "1 month ago" : "\(months) months ago"
        default:
            let years = days / 365
            return years == 1 ? "1 year ago" : "\(years) years ago"
        }
    }

    /// "Opened 3 days ago", or that there is no record of the app being opened.
    var openedText: String {
        lastUsedDate == nil ? "Not opened yet" : "Opened \(lastUsedText.lowercased())"
    }

    /// The line under an unused app's name: "Not opened for 3 months".
    var unusedText: String {
        lastUsedDate == nil ? "Not opened yet" : "Not opened for \(lastUsedText.replacingOccurrences(of: " ago", with: ""))"
    }

    /// Apps untouched for 60+ days are surfaced as uninstall candidates. One with no record of
    /// being opened counts once it has been on this Mac that long.
    var isUnused: Bool {
        guard !isProtected, let since = lastUsedDate ?? addedDate else { return false }
        return Self.calendarDays(since: since) >= 60
    }

    /// Includes the sizes so rows refresh when the Library measurement arrives.
    static func == (lhs: ApplicationDetails, rhs: ApplicationDetails) -> Bool {
        lhs.id == rhs.id && lhs.sizeBytes == rhs.sizeBytes && lhs.librarySizeBytes == rhs.librarySizeBytes
    }
}


nonisolated struct ApplicationRelatedFile: Identifiable, Equatable, Sendable {
    let id: String
    let path: String
    let sizeBytes: Int64
    /// e.g. "Preferences", "Caches", "Application Support"
    let category: String
    /// False when macOS kept CachePop from measuring it (no Full Disk Access).
    var isReadable = true
    /// Another installed app keeps its data here too, so it starts unticked.
    var isSharedWithAnotherApp = false

    static func == (lhs: ApplicationRelatedFile, rhs: ApplicationRelatedFile) -> Bool {
        lhs.id == rhs.id
    }
}


nonisolated enum UninstallError: LocalizedError {
    case appIsProtected(String)
    case appIsRunning(String)
    /// The bundle belongs to the administrator, so this account can't move it.
    case needsAdministrator(String)
    /// A helper or service from inside the bundle is still running.
    case stillRunningInBackground(String)
    /// The list of running programs couldn't be read, so nothing is known to be safe to move.
    case runningCheckFailed(String)
    /// The app itself couldn't be moved to the Trash, so nothing was removed.
    case appNotMoved(String, detail: String)
    /// What's listed is only a link to the app: moving it would leave the app installed.
    case isLink(String, target: String)

    var errorDescription: String? {
        switch self {
        case .appIsProtected(let name):
            "\(name) is a protected system application and can't be uninstalled."
        case .appIsRunning(let name):
            "\(name) is still running. Quit it first, then try again."
        case .needsAdministrator(let name):
            "\(name) was installed for all users, so removing it needs an administrator. Move it to the Trash in Finder."
        case .stillRunningInBackground(let name):
            "Something from \(name) is still running in the background, so nothing was moved. Turn it off in Login Items or restart your Mac, then try again."
        case .runningCheckFailed(let name):
            "CachePop couldn't check whether \(name) is still running, so nothing was moved. Try again."
        case .appNotMoved(let name, let detail):
            "\(name) couldn't be moved to the Trash, so its files in your Library were kept too. \(detail)"
        case .isLink(let name, let target):
            "\(name) is only a link to \(target), so CachePop leaves it alone. Remove the app it points to instead."
        }
    }
}


nonisolated struct UninstallResult: Sendable {
    let app: ApplicationDetails
    let bytesFreed: Int64
    let filesRemoved: Int
    let failedPaths: [String]
    /// Where the app and each moved file landed in the Trash, for Put Back.
    var trashed: [TrashedItem] = []

    var formattedBytesFreed: String {
        ByteCountFormatter.string(fromByteCount: bytesFreed, countStyle: .file)
    }
}
