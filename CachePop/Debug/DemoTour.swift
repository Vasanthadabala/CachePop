#if DEBUG
import AppKit
import SwiftUI

/// Debug-only: steps through the main screens and saves each as a PNG, then quits.
///
/// `-CachePopTour <folder>` runs it. With `-CachePopDemo` it cleans the fixture end to end;
/// add `-CachePopTourReadOnly` to scan and capture without cleaning (safe on the real Mac).
/// It renders the app's own windows, so it needs no Screen Recording permission.
///
/// Pass `-CachePopTourCompact` to check the smallest supported window size.
/// Add `-CachePopTourQuiet` to run it behind whatever else is in use: it then never comes to
/// the front. Started from a script while another app is in use, macOS opens CachePop in the
/// background with no window, so the tour opens the window itself (`openWindowIfNeeded`).
@MainActor
enum DemoTour {
    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("-CachePopTour") }
    static var isQuiet: Bool { ProcessInfo.processInfo.arguments.contains("-CachePopTourQuiet") }

    /// Opens the main window when a background launch left CachePop without one. The tour
    /// starts from that window, so without it nothing would run.
    static func openWindowIfNeeded(model: AppModel) {
        guard isRequested else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            if mainWindow == nil { model.openMainWindow() }
        }
    }

    static func runIfRequested(model: AppModel) async {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-CachePopTour"), index + 1 < arguments.count else { return }
        let folder = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        await run(model: model, folder: folder, readOnly: arguments.contains("-CachePopTourReadOnly") || !DemoMode.isRequested)
        NSApp.terminate(nil)
    }

    private static func run(model: AppModel, folder: URL, readOnly: Bool) async {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        if !isQuiet { NSApp.activate() }
        // A covered demo window still needs fresh readings for its screenshots.
        if DemoMode.isRequested && isQuiet {
            model.monitor.windowVisibility = { (true, true) }
        }
        let compact = ProcessInfo.processInfo.arguments.contains("-CachePopTourCompact")
        // A background launch can attach the view before the window becomes visible.
        // Apply the requested size after AppKit restores the previous frame.
        await waitUntil(timeout: 5) { mainWindow != nil }
        let size = compact ? AppTheme.Layout.minimumWindowSize : AppTheme.Layout.defaultWindowSize
        mainWindow?.setContentSize(size)
        await pause(0.2)
        snap("00-launch-dark", folder)
        NSApp.appearance = NSAppearance(named: .aqua)
        await pause(0.15)
        snap("00-launch", folder)
        await pause(0.55)
        snap("00-launch-spin", folder)
        await waitUntil(timeout: 10) { !model.isLaunching }
        mainWindow?.setContentSize(size)
        await pause(1.5)
        snap("00a-smart-scan", folder)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await pause(0.8)
        snap("00a-smart-scan-dark", folder)
        NSApp.appearance = NSAppearance(named: .aqua)
        await pause(0.5)
        model.smartScan.scan()
        await pause(0.7)
        snap("00b-smart-scan-scanning", folder)
        await waitUntil(timeout: 600) { model.smartScan.phase == .results }
        await pause(1.2)
        snap("00c-smart-scan-results", folder)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await pause(0.8)
        snap("00c-smart-scan-results-dark", folder)
        NSApp.appearance = NSAppearance(named: .aqua)
        await pause(0.5)
        // A tile's details, opened in place.
        model.smartScan.openedTileID = SmartScanViewModel.Category.apps.rawValue
        await pause(1.2)
        snapSheet("00d-smart-scan-details", folder)
        model.smartScan.openedTileID = nil
        await pause(0.8)
        model.smartScan.openedTileID = SmartScanViewModel.Category.web.rawValue
        await pause(1.2)
        snapSheet("00e-smart-scan-details-web", folder)
        model.smartScan.openedTileID = nil
        await pause(0.8)
        model.smartScan.startOver()

        model.section = .cleanUp
        await pause(1)
        snap("01-clean-up-start", folder)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await pause(0.8)
        snap("01-clean-up-start-dark", folder)
        NSApp.appearance = NSAppearance(named: .aqua)
        await pause(0.5)

        model.isShowingHistory = true
        await pause(1)
        snapSheet("01b-history", folder)
        model.isShowingHistory = false
        await pause(0.6)

        model.cleanUp.scan()
        await pause(0.6)
        snap("02-clean-up-scanning", folder)
        await waitUntil(timeout: 600) { model.cleanUp.phase == .review }
        await pause(1)
        snap("03-clean-up-review", folder)

        NSApp.appearance = NSAppearance(named: .darkAqua)
        await pause(1)
        snap("04-clean-up-review-dark", folder)
        NSApp.appearance = NSAppearance(named: .aqua)
        await pause(0.8)

        for kind in [CleanupGroupKind.xcode, .projects, .assistants, .general, .downloads] {
            model.cleanUp.openedGroup = kind
            await pause(1.2)
            snapSheet("04b-clean-up-dialog-\(kind.rawValue)", folder)
            model.cleanUp.openedGroup = nil
            await pause(0.8)
        }

        if !readOnly {
            let items = model.cleanUp.result.allItems
            if let iphone = items.first(where: { $0.id.hasPrefix("simulators.device.") && !$0.isBlocked }) {
                model.cleanUp.choose(iphone.action(withID: "erase"), for: iphone)
                model.cleanUp.setSelected(iphone, true)
            }
            if let installer = items.first(where: { $0.id == "downloads.file.Figma-2026.dmg" }) {
                model.cleanUp.setSelected(installer, true)
            }
            await pause(0.5)
            model.cleanUp.requestClean()
            await pause(1.2)
            snapSheet("05-clean-up-confirm", folder)

            model.cleanUp.confirmClean()
            await waitUntil(timeout: 300) { model.cleanUp.phase == .done }
            await pause(2)
            snap("06-clean-up-done", folder)
            model.cleanUp.putBack()
            await pause(0.8)
            snap("06b-put-back", folder)
        }

        model.section = .largeFiles
        await pause(0.8)
        snap("07a-large-files-start", folder)
        if readOnly {
            // Scanning Desktop, Documents and Downloads on a real Mac raises privacy prompts.
            snap("07-large-files-start", folder)
        } else {
            model.largeFiles.scan()
            await waitUntil(timeout: 600) { model.largeFiles.phase == .results }
            await pause(1)
            snap("07-large-files", folder)
            model.largeFiles.kindFilter = .videos
            await pause(0.6)
            snap("07b-large-files-filter", folder)
            model.largeFiles.kindFilter = nil
        }

        // Duplicates: its own section, under Large Files.
        model.section = .duplicates
        await pause(0.8)
        snap("08a-duplicates-start", folder)
        if !readOnly {
            model.duplicates.scan()
            await waitUntil(timeout: 600) { model.duplicates.phase == .results }
            await pause(1)
            model.duplicates.selectExtraCopies()
            await pause(0.8)
            snap("08-duplicates", folder)
            NSApp.appearance = NSAppearance(named: .darkAqua)
            await pause(0.8)
            snap("08-duplicates-dark", folder)
            NSApp.appearance = NSAppearance(named: .aqua)
            await pause(0.5)

            // Likely copies on their own: Pictures holds one picture saved as JPEG and as PNG.
            model.duplicates.startOver()
            model.duplicates.use(model.duplicates.home.appendingPathComponent("Pictures", isDirectory: true))
            model.duplicates.scan()
            await waitUntil(timeout: 600) { model.duplicates.phase == .results }
            await pause(1)
            snap("08b-duplicates-likely", folder)
            model.duplicates.useHomeFolders()
        }

        // Organize: sorting a messy folder, then putting it back.
        model.section = .organize
        await pause(0.8)
        snap("08c-organize-start", folder)
        if !readOnly {
            model.organize.use(model.organize.home.appendingPathComponent("Desktop/Inbox", isDirectory: true))
            model.organize.lookAtFiles()
            await waitUntil(timeout: 60) { model.organize.phase == .preview }
            await pause(1)
            snap("08d-organize-preview", folder)
            model.organize.sort()
            await waitUntil(timeout: 60) { model.organize.phase == .done }
            await pause(0.8)
            snap("08e-organize-done", folder)
            NSApp.appearance = NSAppearance(named: .darkAqua)
            await pause(0.8)
            snap("08e-organize-done-dark", folder)
            NSApp.appearance = NSAppearance(named: .aqua)
            model.organize.undo()
            await waitUntil(timeout: 60) { model.organize.lastSort == nil && !model.organize.isUndoing }
            await pause(0.5)
        }

        model.section = .photos
        await pause(0.7)
        snap("08b-photos-start", folder)
        if DemoMode.isRequested {
            model.photos.scan()
            await waitUntil(timeout: 120) { model.photos.phase == .results }
            await pause(1)
            snap("08c-photos-similar", folder)
            model.photos.tab = .blurry
            await pause(0.6)
            snap("08d-photos-blurry", folder)
        }

        model.section = .apps
        await pause(1)
        snap("09-applications-start", folder)
        model.apps.scan()
        await waitUntil(timeout: 300) { model.apps.hasScanned }
        await waitUntil(timeout: 120) { !model.apps.isMeasuringLibraries }
        await pause(1.5)
        snap("09-applications", folder)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await pause(0.8)
        snap("09-applications-dark", folder)
        NSApp.appearance = NSAppearance(named: .aqua)
        await pause(0.5)

        model.section = .loginItems
        await pause(1)
        snap("10-login-items-start", folder)
        model.loginItems.scan()
        await waitUntil(timeout: 120) { model.loginItems.hasScanned }
        await pause(1)
        snap("10-login-items", folder)
        model.loginItems.scrollToApps = true
        await pause(1)
        snap("10b-login-items-apps", folder)

        model.section = .maintenance
        await pause(1)
        snap("11a-maintenance", folder)
        if DemoMode.isRequested {
            // Demo mode's runner only pretends: nothing on the Mac is changed.
            model.maintenance.run(model.maintenance.tasks[2])
            await pause(0.4)
            snap("11b-maintenance-running", folder)
            await waitUntil(timeout: 10) { !model.maintenance.isBusy }
            await pause(0.6)
            snap("11c-maintenance-done", folder)
            NSApp.appearance = NSAppearance(named: .darkAqua)
            await pause(0.8)
            snap("11d-maintenance-dark", folder)
            NSApp.appearance = NSAppearance(named: .aqua)
        }

        model.section = .diskUsage
        await pause(0.8)
        snap("12a-disk-usage-start", folder)
        model.diskUsage.start()
        await waitUntil(timeout: 300) { model.diskUsage.phase == .ready }
        await pause(1.2)
        snap("12-disk-usage", folder)
        if let library = model.diskUsage.overviewEntries.first(where: { $0.name == "Library" }) {
            model.diskUsage.open(library)
            await waitUntil(timeout: 120) { !model.diskUsage.isMeasuringCurrent }
            await pause(1.2)
            snap("13-disk-usage-folder", folder)
        }

        model.section = .systemMonitor
        await waitUntil(timeout: 30) { !model.monitor.processes.isEmpty }
        await pause(8)
        snap("19-system-monitor", folder)
        model.monitor.scrollToProcesses = true
        await pause(1.2)
        snap("19b-system-monitor-processes", folder)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await pause(2.5)
        snap("20-system-monitor-dark", folder)
        NSApp.appearance = NSAppearance(named: .aqua)

        if DemoMode.isRequested {
            for page in MonitorPage.allCases {
                model.monitor.activePage = page
                await pause(1)
                snap("20b-monitor-\(page.rawValue)", folder)
            }
            model.monitor.activePage = .cpu
        }

        // Fan control, with demo mode's two pretend fans. Never on a real Mac: it would
        // install the root helper.
        if DemoMode.isRequested, let fans = model.monitor.snapshot?.fans, !fans.isEmpty {
            model.monitor.scrollToProcesses = false
            model.section = .cleanUp
            await pause(0.3)
            model.section = .systemMonitor
            await pause(1.5)
            snap("21-fans-off", folder)
            model.fanControl.install()
            model.fanControl.targets = [0: 3_600, 1: 4_200]
            await model.fanControl.apply(fans)
            await pause(4.5)
            snap("22-fans-custom", folder)
            NSApp.appearance = NSAppearance(named: .darkAqua)
            await pause(0.8)
            snap("22-fans-custom-dark", folder)
            NSApp.appearance = NSAppearance(named: .aqua)
            await pause(0.5)
            await model.fanControl.setAutomatic()
        }

        // Section switch and reset in the same instant: the case that used to render blank.
        model.section = .cleanUp
        model.cleanUp.startOver()
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await pause(1)
        snap("11-clean-up-start-dark", folder)
        NSApp.appearance = NSAppearance(named: .aqua)
        await pause(0.5)

        await snapMenuBarPanel("18-menu-bar", folder, MenuBarContent(model: model))
        await snapMenuBarPanel("18b-menu-bar-temperatures", folder, TemperatureMenuContent(model: model))
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await pause(0.3)
        await snapMenuBarPanel("18c-menu-bar-temperatures-dark", folder, TemperatureMenuContent(model: model))
        NSApp.appearance = NSAppearance(named: .aqua)

        model.section = .settings
        for (index, tab) in SettingsTab.allCases.enumerated() {
            model.settings.selectedTab = tab
            await pause(1)
            snap("\(14 + index)-settings-\(tab.rawValue)", folder)
        }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        model.settings.selectedTab = .general
        await pause(1)
        snap("14b-settings-general-dark", folder)
        NSApp.appearance = NSAppearance(named: .aqua)
        NSApp.appearance = nil
    }

    /// A menu bar panel, hosted in a plain window so it can be captured.
    private static func snapMenuBarPanel(_ name: String, _ folder: URL, _ panel: some View) async {
        let host = NSHostingView(rootView: panel)
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 1300, y: 300), size: host.fittingSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        await pause(0.8)
        save(window, to: folder.appendingPathComponent("\(name).png"))
        window.orderOut(nil)
    }

    // MARK: Helpers

    private static var mainWindow: NSWindow? {
        NSApp.windows.first {
            $0.isVisible && $0.sheetParent == nil && $0.canBecomeMain
                && $0.identifier?.rawValue.contains("Settings") != true
        }
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private static func waitUntil(timeout: Double, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        // Once cancelled (the window closed), `pause` returns at once: stop rather than spin.
        while !condition(), Date() < deadline, !Task.isCancelled {
            await pause(0.2)
        }
    }

    private static func snap(_ name: String, _ folder: URL) {
        guard let window = mainWindow else { return }
        save(window, to: folder.appendingPathComponent("\(name).png"))
    }

    private static func snapSheet(_ name: String, _ folder: URL) {
        guard let sheet = mainWindow?.attachedSheet else {
            snap(name, folder)
            return
        }
        save(sheet, to: folder.appendingPathComponent("\(name).png"))
    }

    private typealias WindowImageFunction = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// An app may capture its own windows without Screen Recording permission. The symbol is
    /// looked up at runtime because the SDK no longer exposes it to Swift.
    private static func windowImage(_ window: NSWindow) -> CGImage? {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let symbol = dlsym(handle, "CGWindowListCreateImage") else { return nil }
        let create = unsafeBitCast(symbol, to: WindowImageFunction.self)
        let includingWindow: UInt32 = 1 << 3
        let ignoreFramingAndBestResolution: UInt32 = (1 << 0) | (1 << 3)
        return create(.null, includingWindow, UInt32(window.windowNumber), ignoreFramingAndBestResolution)?.takeRetainedValue()
    }

    private static func save(_ window: NSWindow, to url: URL) {
        let content = window.contentView?.bounds.size ?? .zero
        let geometry: [String: Double] = [
            "windowWidth": window.frame.width, "windowHeight": window.frame.height,
            "contentWidth": content.width, "contentHeight": content.height
        ]
        if let data = try? JSONSerialization.data(withJSONObject: geometry, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url.deletingPathExtension().appendingPathExtension("geometry.json"))
        }
        if let image = windowImage(window), image.width > 10 {
            let representation = NSBitmapImageRep(cgImage: image)
            try? representation.representation(using: .png, properties: [:])?.write(to: url)
            return
        }
        guard let view = window.contentView?.superview ?? window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        let bounds = view.bounds
        guard let representation = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        view.cacheDisplay(in: bounds, to: representation)
        try? representation.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif
