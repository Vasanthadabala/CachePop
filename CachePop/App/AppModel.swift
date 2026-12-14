import AppKit
import SwiftUI

enum AppSection: String, Identifiable {
    /// The page the app opens on: one scan across the sections, and where each one stands.
    case smartScan
    case cleanUp
    case largeFiles
    /// Identical copies of files in the user's folders.
    case duplicates
    /// Sorts a folder's loose files into folders by kind.
    case organize
    case photos
    case systemMonitor
    case diskUsage
    case apps
    case loginItems
    case maintenance
    /// Shown from the sidebar footer and ⌘, — not one of the numbered sections.
    case settings

    var id: String { rawValue }

    /// Where the app opens, and what an unset selection means.
    static let home: AppSection = .smartScan

    /// The sections with a number: ⌘1 … ⌘8. These keep their numbers when the sidebar is
    /// rearranged, so a shortcut someone has learned goes on working.
    /// Duplicates came later, so it takes ⌘9 rather than moving the others.
    static let numbered: [AppSection] = [.cleanUp, .largeFiles, .photos, .systemMonitor, .diskUsage, .apps, .loginItems, .maintenance, .duplicates]

    /// The sections listed in the View menu, in the sidebar's order: Smart Scan (⌘0), then the
    /// numbered ones, with Duplicates under Large Files.
    static let navigation: [AppSection] = [.smartScan, .cleanUp, .largeFiles, .duplicates, .organize, .photos, .diskUsage, .apps, .loginItems,
                                           .maintenance, .systemMonitor]

    var title: String {
        switch self {
        case .smartScan:  "Smart Scan"
        case .cleanUp:    "Clean Up"
        case .largeFiles: "Large Files"
        case .duplicates: "Duplicates"
        case .organize:   "Organize"
        case .photos:     "Photos"
        case .systemMonitor: "System Monitor"
        case .diskUsage:  "Disk Usage"
        case .apps:       "Applications"
        case .loginItems: "Login Items"
        case .maintenance: "Maintenance"
        case .settings:   "Settings"
        }
    }

    var symbolName: String {
        switch self {
        case .smartScan:  "sparkles"
        case .cleanUp:    "trash"
        case .largeFiles: "arrow.up.doc"
        case .duplicates: "doc.on.doc"
        case .organize:   "folder.badge.gearshape"
        case .photos:     "photo.on.rectangle.angled"
        case .systemMonitor: "gauge.with.dots.needle.50percent"
        case .diskUsage:  "chart.pie"
        case .apps:       "square.grid.2x2"
        case .loginItems: "power"
        case .maintenance: "wrench.and.screwdriver"
        case .settings:   "gearshape"
        }
    }

    /// The same symbol, filled where it has a filled form: for white glyphs on a colour tile.
    var tileSymbolName: String {
        switch self {
        case .smartScan:  "sparkles"
        case .cleanUp:    "trash.fill"
        case .largeFiles: "arrow.up.doc.fill"
        case .duplicates: "doc.on.doc.fill"
        case .organize:   "folder.fill.badge.gearshape"
        case .photos:     "photo.fill.on.rectangle.fill"
        case .systemMonitor: "gauge.with.dots.needle.50percent"
        case .diskUsage:  "chart.pie.fill"
        case .apps:       "square.grid.2x2.fill"
        case .loginItems: "power"
        case .maintenance: "wrench.and.screwdriver.fill"
        case .settings:   "gearshape.fill"
        }
    }

    /// ⌘0 for Smart Scan, ⌘1 … ⌘9 for the numbered sections, ⌘, for Settings. Organize came
    /// after the digits ran out, so it has none.
    var shortcut: KeyEquivalent? {
        switch self {
        case .settings: return ","
        case .smartScan: return "0"
        default:
            guard let index = Self.numbered.firstIndex(of: self) else { return nil }
            return KeyEquivalent(Character(String(index + 1)))
        }
    }
}

/// Shares services with the menu bar and clears each section's temporary state on navigation.
@Observable
@MainActor
final class AppModel {
    var section: AppSection? = .home {
        didSet {
            let previous = oldValue ?? .home
            guard previous != (section ?? .home) else { return }
            resetSection(previous)
            // Back on a page while its clean, Put Back, uninstall or switch still runs: keep
            // what it shows when it finishes on screen.
            switch section ?? .home {
            case .cleanUp: cleanUp.cancelPendingReset()
            case .smartScan: if cleanUp.scope == .quick { cleanUp.cancelPendingReset() }
            case .apps: apps.cancelPendingReset()
            case .loginItems: loginItems.cancelPendingReset()
            case .organize: organize.cancelPendingReset()
            default: break
            }
        }
    }
    let settings: AppSettings
    let history: CleanHistory
    let cleanUp: CleanUpViewModel
    let largeFiles: LargeFilesViewModel
    let duplicates: LargeFilesViewModel
    let organize: OrganizeViewModel
    let photos: PhotosViewModel
    let diskUsage: DiskUsageViewModel
    let monitor: SystemMonitorViewModel
    let fanControl: FanControlViewModel
    let apps: AppsViewModel
    let loginItems: LoginItemsViewModel
    let maintenance: MaintenanceViewModel
    let smartScan: SmartScanViewModel
    private(set) var disk: DiskInfo = .empty
    /// True while the launch screen is showing.
    private(set) var isLaunching = true
    var isShowingHistory = false
    /// Keep the model state, but release the window view graph in background mode.
    private(set) var isMainWindowContentActive = true

    /// Set by views that have SwiftUI's window actions, so the menu bar item, notifications
    /// and menu commands can bring the main window or Settings back.
    @ObservationIgnored var openMainWindow: () -> Void = {}
    @ObservationIgnored var openMenuBarPanel: (StatusMenuKind) -> Void = { _ in }

    private let diskURL: URL
    private let diskReader: @Sendable (URL) async -> DiskInfo
    /// Free space without purgeable space: a quick figure, for telling whether the disk changed.
    private let freeSpaceProbe: @Sendable (URL) async -> Int64?
    private let notifications: any NotificationPosting
    private var lowSpaceRule: LowSpaceRule
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var diskReadTask: Task<Void, Never>?
    @ObservationIgnored private var diskRefreshPending = false
    /// When free space was last read in full, and the quick figure just before.
    @ObservationIgnored private var lastDiskReading: DiskReadingMark?
    @ObservationIgnored private var memoryTrimTask: Task<Void, Never>?
    @ObservationIgnored private var memoryPressureSource: (any DispatchSourceMemoryPressure)?

    init(
        environment: CleanupEnvironment = .live,
        settings: AppSettings? = nil,
        history: CleanHistory? = nil,
        notifications: (any NotificationPosting)? = nil,
        fanController: (any FanControlling)? = nil,
        fanSource: (@Sendable () -> [FanSample])? = nil,
        startupControl: (any StartupControlling)? = nil,
        maintenanceRunner: (any MaintenanceRunning)? = nil,
        diskReader: @escaping @Sendable (URL) async -> DiskInfo = { await SystemInfoService.readDisk(for: $0) },
        freeSpaceProbe: @escaping @Sendable (URL) async -> Int64? = { await SystemInfoService.readQuickFreeSpace(for: $0) }
    ) {
        let settings = settings ?? AppSettings()
        let usesLiveHome = environment.home.standardizedFileURL == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        diskURL = environment.home
        self.diskReader = diskReader
        self.freeSpaceProbe = freeSpaceProbe
        self.settings = settings
        lowSpaceRule = settings.savedLowSpaceRule
        self.history = history ?? CleanHistory()
        self.notifications = notifications ?? SystemNotifications()
        cleanUp = CleanUpViewModel(engine: CleanupEngine(env: environment))
        largeFiles = LargeFilesViewModel(home: environment.home, settings: settings)
        duplicates = LargeFilesViewModel(home: environment.home, settings: settings, kind: .duplicates)
        organize = OrganizeViewModel(home: environment.home)
        // Demo mode runs against a fixture home, and must never read the real Photos library.
        photos = PhotosViewModel(home: environment.home,
                                 allowsLibrary: environment.home.standardizedFileURL == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL)
        diskUsage = DiskUsageViewModel(home: environment.home,
                                      applications: usesLiveHome ? URL(fileURLWithPath: "/Applications") : environment.path("Applications"))
        apps = AppsViewModel(engine: AppUninstallerEngine(home: environment.home,
                             appDirectories: usesLiveHome ? nil : [environment.path("Applications").path]), catalog: environment.apps)
        monitor = SystemMonitorViewModel(fanSource: fanSource)
        fanControl = FanControlViewModel(controller: fanController ?? LiveFanController(), boostRules: settings.fanBoostRules)
        fanControl.onBoostRulesChanged = { [settings] in settings.fanBoostRules = $0 }
        loginItems = LoginItemsViewModel(control: startupControl ?? LiveStartupControl(), home: environment.home)
        loginItems.rememberedOffApps = { [settings] in settings.loginAppsTurnedOff }
        loginItems.setRememberedOffApps = { [settings] in settings.loginAppsTurnedOff = $0 }
        maintenance = MaintenanceViewModel(runner: maintenanceRunner ?? LiveMaintenanceRunner())
        maintenance.saveLastRun = { [settings] in settings.maintenanceLastRun = $0 }
        maintenance.savedLastRun = { [settings] in settings.maintenanceLastRun }
        smartScan = SmartScanViewModel(cleanUp: cleanUp)

        // One password prompt at a time across the app.
        maintenance.isPasswordPromptOpenElsewhere = { [weak loginItems] in loginItems?.isAskingForPassword ?? false }
        loginItems.isPasswordPromptOpenElsewhere = { [weak maintenance] in maintenance?.isAskingForPassword ?? false }

        // While fans are on a fixed speed, keep reading temperatures so heat releases them.
        // Weak both ways: each view model's callback would otherwise keep the other alive.
        fanControl.onModeChanged = { [weak monitor] mode in
            // A mode change must keep one client, including switching between the two overrides.
            monitor?.end("fans")
            if mode != .automatic { monitor?.begin("fans") }
        }
        monitor.onSnapshot = { [weak fanControl] snapshot, thermalState in
            fanControl?.receive(snapshot, thermalState: thermalState)
        }

        cleanUp.settingsProvider = { [settings] in settings.cleanupSettings }
        cleanUp.onCleaned = { [weak self] report in
            self?.history.add(report)
            self?.refreshDiskWhileSettling()
        }
        cleanUp.onAlwaysSkip = { [settings] item in settings.neverClean(item: item) }
        largeFiles.onSpaceChanged = { [weak self] in self?.refreshDiskWhileSettling() }
        duplicates.onSpaceChanged = { [weak self] in self?.refreshDiskWhileSettling() }
        photos.onSpaceChanged = { [weak self] in self?.refreshDiskWhileSettling() }
        // A scan's freed buffers stay resident until the allocator is asked to let them go.
        largeFiles.releaseUnusedMemory = { await MemoryResources.releaseUnusedPages() }
        duplicates.releaseUnusedMemory = { await MemoryResources.releaseUnusedPages() }
        photos.releaseUnusedMemory = { await MemoryResources.releaseUnusedPages() }
        // Photos skips the user's Never Clean folders, like Clean Up and Large Files.
        photos.neverCleanFolders = { [settings] in settings.neverCleanFolders }
        apps.neverCleanFolders = { [settings] in settings.neverCleanFolders }
        apps.onSpaceChanged = { [weak self] in self?.refreshDiskWhileSettling() }
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.trimTransientMemory()
                self?.scheduleMemoryTrim(underPressure: true)
            }
        }
        pressure.activate()
        memoryPressureSource = pressure
    }

    isolated deinit {
        refreshTask?.cancel()
        monitorTask?.cancel()
        diskReadTask?.cancel()
        memoryTrimTask?.cancel()
        memoryPressureSource?.cancel()
    }

    // MARK: Launch

    /// Fades from the launch screen into the app. Called when the launch animation finishes.
    func endLaunch(reduceMotion: Bool = false) {
        guard isLaunching else { return }
        withAnimation(.easeInOut(duration: reduceMotion ? 0.2 : 0.45)) {
            isLaunching = false
        }
    }

    /// Safety net: never leave the launch screen up if its animation doesn't report back.
    func finishLaunchIfStuck(reduceMotion: Bool) async {
        guard isLaunching else { return }
        try? await Task.sleep(for: .seconds(8))
        guard !Task.isCancelled else { return }
        endLaunch(reduceMotion: reduceMotion)
    }

    // MARK: Disk

    /// Reads free space off the main thread: the important-usage figure asks macOS how much is
    /// purgeable, which can stall (most of all right after a big clean). Concurrent requests
    /// share one read, with at most one follow-up, rather than spawning uncancellable IO jobs.
    ///
    /// `onlyIfChanged` is for coming back to CachePop, which happens far more often than the disk
    /// changes: it reads again only once the quick free figure has moved by an amount the figure
    /// would show, or the last reading is a minute old. Each full reading takes about 18 ms of
    /// CPU (30 ms in all), and the figure is never quite the same twice (it drifts by a megabyte
    /// or so every few seconds), so each one also redrew the sidebar's disk card and the page
    /// showing the disk.
    func refreshDisk(onlyIfChanged: Bool = false) {
        guard diskReadTask == nil else {
            // The reading under way answers a check for changes. A full request gets one more.
            if !onlyIfChanged { diskRefreshPending = true }
            return
        }
        let url = diskURL
        let previous = onlyIfChanged ? lastDiskReading : nil
        diskReadTask = Task { [weak self, diskReader, freeSpaceProbe] in
            let probe = await freeSpaceProbe(url)
            let unchanged = previous.map { Self.diskUnchanged(since: $0, probe: probe, now: Date()) } ?? false
            var reading: DiskInfo?
            if !unchanged { reading = await diskReader(url) }
            guard let self else { return }
            self.diskReadTask = nil
            guard !Task.isCancelled else { return }
            if let reading {
                if reading.totalBytes > 0 { self.lastDiskReading = DiskReadingMark(date: Date(), probe: probe) }
                // Publish only a change, so a reading with nothing new redraws nothing.
                if reading != self.disk { self.disk = reading }
                self.checkLowSpace()
            }
            if self.diskRefreshPending {
                self.diskRefreshPending = false
                self.refreshDisk()
            }
        }
    }

    /// A full reading of free space, and the quick figure read just before it.
    nonisolated struct DiskReadingMark: Equatable, Sendable {
        let date: Date
        let probe: Int64?
    }

    /// Free space may be read again after this long, even with the quick figure unchanged: the
    /// purgeable part can change on its own.
    nonisolated static let diskRecheckInterval: TimeInterval = 60
    /// The smallest change the free-space figure shows: two decimals of a gigabyte.
    nonisolated static let diskChangeThreshold: Int64 = 10_000_000

    /// Whether the reading `mark` still stands: recent, and the quick free figure has moved by
    /// less than the figure shows. Without a quick figure, it never does.
    nonisolated static func diskUnchanged(since mark: DiskReadingMark, probe: Int64?, now: Date) -> Bool {
        guard let probe, let before = mark.probe else { return false }
        let age = now.timeIntervalSince(mark.date)
        return age >= 0 && age < diskRecheckInterval && abs(probe - before) < diskChangeThreshold
    }

    /// Whether a reading of free space is under way. For tests.
    var isReadingDisk: Bool { diskReadTask != nil }

    /// APFS keeps handing space back for a little while after big deletions.
    func refreshDiskWhileSettling() {
        refreshDisk()
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            for delay in [2.0, 5.0, 15.0] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.refreshDisk()
            }
        }
    }

    /// Re-reads free space every few minutes while CachePop runs, for the menu bar and alerts.
    func startMonitoring() {
        guard monitorTask == nil else { return }
        // At launch the window asks too: one reading answers both.
        refreshDisk(onlyIfChanged: true)
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                guard !Task.isCancelled, self != nil else { return }
                self?.refreshDisk()
            }
        }
    }

    var lowSpaceThresholdBytes: Int64 {
        settings.lowSpaceThreshold.bytes(totalBytes: disk.totalBytes)
    }

    /// Below the alert threshold right now.
    var isLowOnSpace: Bool {
        disk.totalBytes > 0 && disk.availableBytes < lowSpaceThresholdBytes
    }

    private func checkLowSpace() {
        guard settings.lowSpaceAlerts, disk.totalBytes > 0 else { return }
        let previous = lowSpaceRule
        let shouldNotify = lowSpaceRule.evaluate(availableBytes: disk.availableBytes, thresholdBytes: lowSpaceThresholdBytes, now: Date())
        if previous != lowSpaceRule { settings.savedLowSpaceRule = lowSpaceRule }
        if shouldNotify {
            notifications.postLowSpace(availableBytes: disk.availableBytes)
        }
    }

    func requestNotificationPermission() {
        Task { _ = await notifications.requestPermission() }
    }

    // MARK: Navigation

    private func resetSection(_ section: AppSection) {
        switch section {
        case .cleanUp:
            isShowingHistory = false
            cleanUp.resetForNavigation()
        case .largeFiles: largeFiles.resetForNavigation()
        case .duplicates: duplicates.resetForNavigation()
        case .organize: organize.resetForNavigation()
        case .photos: photos.resetForNavigation()
        case .diskUsage: diskUsage.resetForNavigation()
        case .apps: apps.resetForNavigation()
        case .loginItems: loginItems.resetForNavigation()
        case .maintenance: maintenance.resetForNavigation()
        // Like Clean Up: leaving Smart Scan clears what its quick scan found, so Clean Up opens
        // on its own start page. A clean or Put Back still running finishes first, and what it
        // shows when it finishes waits to be seen.
        case .smartScan:
            smartScan.openedTileID = nil
            if cleanUp.scope == .quick { cleanUp.resetForNavigation() } else { cleanUp.isConfirming = false }
        case .systemMonitor:
            monitor.activePage = .cpu
            monitor.processToQuit = nil
            monitor.processSort = .cpu
            monitor.scrollToProcesses = false
        case .settings:
            settings.selectedTab = .general
            // Smart Scan's results were found under the old log age or download size.
            cleanUp.discardResultsIfSettingsChanged(settings.cleanupSettings)
        }
    }

    /// Brings the main window forward on `section`.
    func show(_ section: AppSection) {
        resumeMainWindowContent()
        NSApp.setActivationPolicy(.regular)
        openMainWindow()
        NSApp.unhide(nil)
        NSApp.activate()
        withAnimation(AppTheme.Motion.standard) { self.section = section }
    }

    /// Dismisses the main app from the Dock and app switcher while its menu bar items keep
    /// running. Reopening a section restores the regular app presentation.
    func keepRunningInMenuBar() {
        guard settings.showsAnyMenuBarItem else {
            quitCompletely()
            return
        }
        suspendMainWindowContent()
        NSApp.hide(nil)
        NSApp.setActivationPolicy(.accessory)
    }

    func resumeMainWindowContent() {
        memoryTrimTask?.cancel()
        memoryTrimTask = nil
        isMainWindowContentActive = true
    }

    func suspendMainWindowContent() {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { isMainWindowContentActive = false }
        scheduleMemoryTrim()
    }

    /// Discard rebuildable caches, while keeping scans, selections, Put Back and recordings.
    func trimTransientMemory() {
        FileKind.clearCache()
        PhotoThumbnails.clear()
        IconCache.clear()
        apps.releaseRelatedFileCache()
        diskUsage.releaseInactiveListings()
        monitor.releaseUnusedProcessDetails(discardMenuCache: true)
    }

    private func scheduleMemoryTrim(underPressure: Bool = false) {
        memoryTrimTask?.cancel()
        memoryTrimTask = Task { [weak self] in
            // Let SwiftUI finish detaching the window's views before releasing free pages.
            do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
            guard self != nil, underPressure || self?.isMainWindowContentActive == false else { return }
            self?.trimTransientMemory()
            await MemoryResources.releaseUnusedPages()
        }
    }

    /// Stops the app and its menu bar readings; the delegate first releases custom fan speeds.
    func quitCompletely() {
        NSApp.terminate(nil)
    }

    /// The line under the section's title in the top bar.
    func pageSubtitle(for section: AppSection) -> String {
        section == .settings
            ? ""
            : sidebarStatus(for: section).subtitle
    }

    func showHistory() {
        show(.cleanUp)
        isShowingHistory = true
    }

    /// Opens Clean Up and starts a scan unless one is running or waiting for review.
    func scanForJunk() {
        show(.cleanUp)
        switch cleanUp.phase {
        case .start, .done: cleanUp.scan()
        case .scanning, .review, .cleaning: break
        }
    }

    /// ⌘R: scan again in whichever section is showing.
    func rescanCurrentSection() {
        switch section ?? .home {
        case .smartScan:
            smartScan.scan()
        case .cleanUp:
            if cleanUp.phase != .cleaning && cleanUp.phase != .scanning { cleanUp.scan() }
        case .largeFiles:
            if largeFiles.phase != .scanning { largeFiles.scan() }
        case .duplicates:
            if duplicates.phase != .scanning { duplicates.scan() }
        case .organize:
            if organize.phase == .preview { organize.lookAtFiles() }
        case .photos:
            if photos.phase != .scanning { photos.scan() }
        case .diskUsage:
            // Held down, ⌘R repeats: each one started the measuring over. While the folder shown
            // is being measured, that's already what ⌘R asks for.
            guard !diskUsage.isMeasuringCurrent else { break }
            // Inside a folder, measure that folder again rather than starting from the top.
            if diskUsage.path.isEmpty { diskUsage.rescan() } else { diskUsage.remeasureCurrent() }
        case .systemMonitor:
            break
        case .apps:
            apps.scan()
        case .loginItems:
            // Held down, ⌘R repeats: each new scan replaced the last, whose launchctl calls
            // ran on regardless. A scan that's under way is already reading what ⌘R asks for.
            if !loginItems.isScanning { loginItems.scan() }
        case .maintenance, .settings:
            break
        }
    }
}
