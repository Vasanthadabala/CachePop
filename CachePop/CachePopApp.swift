//
//  CachePopApp.swift
//  CachePop
//
//  Created by Vasanth on 13/05/26.
//

import AppKit
import SwiftUI
import UserNotifications

@main
enum CachePopMain {
    static func main() {
        // A copy started only to switch a launch daemon does that and exits, before anything
        // else, so the app never opens twice.
        DaemonSwitchProcess.runIfRequested()
        // Likewise for a copy started to run one maintenance job as an administrator.
        AdminMaintenanceProcess.runIfRequested()
        CachePopApp.main()
    }
}

struct CachePopApp: App {
    static let mainWindowID = "main"

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        let model = Self.makeModel()
        _model = State(initialValue: model)
        AppDelegate.model = model
    }

    var body: some Scene {
        Window("CachePop", id: Self.mainWindowID) {
            RootView(model: model)
                .tint(AppTheme.Colors.accent)
        }
        .defaultSize(width: AppTheme.Layout.defaultWindowSize.width, height: AppTheme.Layout.defaultWindowSize.height)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { AppCommands(model: model) }

    }

    @MainActor
    private static func makeModel() -> AppModel {
        #if DEBUG
        if let environment = DemoMode.environmentIfRequested() {
            let fans = DemoFans()
            let disk = DemoMode.disk
            return AppModel(
                environment: environment,
                settings: DemoMode.settings(),
                history: DemoMode.history(),
                notifications: SilentNotifications(),
                fanController: DemoFanController(fans: fans),
                fanSource: { fans.read() },
                startupControl: DemoMode.startupControl,
                maintenanceRunner: InertMaintenanceRunner(),
                diskReader: { _ in disk }
            )
        }
        #endif
        if AppDelegate.isRunningTests {
            // The test host never touches the real preferences or history.
            let defaults = UserDefaults(suiteName: "CachePop.tests") ?? .standard
            return AppModel(
                settings: AppSettings(defaults: defaults, canChangeLoginItem: false),
                history: CleanHistory(inMemory: true),
                notifications: SilentNotifications(),
                fanController: InertFanController(),
                startupControl: DemoStartupControl(),
                maintenanceRunner: InertMaintenanceRunner()
            )
        }
        return AppModel()
    }
}

/// Keeps CachePop running for its menu bar items, starts it hidden at login, and opens Clean Up
/// from a low-space alert.
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static var model: AppModel?
    private var fanMenuBar: FanMenuBarController?
    private var usageMenuBar: UsageMenuBarController?
    /// True while a login launch closes its window: CachePop stays running, menu bar item or not.
    private var isStartingHidden = false

    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !Self.isRunningTests {
            UNUserNotificationCenter.current().delegate = self
            Self.model?.settings.appearance.apply()
            if Self.wasLaunchedAtLogin {
                startHidden()
            }
        }
        Self.model?.startMonitoring()
        if let model = Self.model {
            #if DEBUG
            if !Self.isRunningTests || DemoMode.isRequested {
                fanMenuBar = FanMenuBarController(model: model)
                usageMenuBar = UsageMenuBarController(model: model)
                if DemoMode.isMemoryUITest { MemoryDiagnostics.start(model) }
                DemoTour.openWindowIfNeeded(model: model)
            }
            #else
            fanMenuBar = FanMenuBarController(model: model)
            usageMenuBar = UsageMenuBarController(model: model)
            #endif
        }
    }

    /// macOS opened CachePop as a login item, rather than someone opening it. Read while the
    /// launch's "open application" event is still the current one (during launch only).
    private static var wasLaunchedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == AEEventID(kAEOpenApplication) else { return false }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    /// Opened at login: start hidden, with no window, just the menu bar items and alerts. Open
    /// it from the menu bar or the Dock. The window can arrive a moment after launch, so keep
    /// closing it for the first second.
    private func startHidden() {
        Self.model?.endLaunch(reduceMotion: true)
        isStartingHidden = true
        Task { @MainActor in
            for _ in 0..<10 {
                for window in NSApp.windows where window.isVisible && window.canBecomeMain {
                    window.close()
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            isStartingHidden = false
        }
    }

    /// Explicit Quit (including the Dock's Quit), logout and shutdown all exit completely.
    /// Custom fan speeds return to macOS before terminating. A clean stops after the item in
    /// progress, so its report, history and Put Back are kept; an uninstall, a sort and a move to
    /// the Trash get to finish.
    /// ⌘Q enters menu-bar-only mode directly, without asking the application to terminate.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = Self.model else { return .terminateNow }
        let releasesFans = model.fanControl.needsMonitoring
        let isBusy = { @MainActor in
            model.cleanUp.phase == .cleaning || model.cleanUp.isPuttingBack
                || model.apps.isUninstalling || model.apps.isPuttingBack
                // Half a folder sorted, or some files in the Trash, and no Undo or Put Back left.
                || model.organize.phase == .moving || model.organize.isUndoing
                || model.largeFiles.isMoving || model.duplicates.isMoving || model.photos.isRemoving
        }
        let wasBusy = isBusy()
        guard releasesFans || wasBusy else { return .terminateNow }
        // Whichever comes first: everything has wound down, or a few seconds pass.
        let reply = ReplyOnce { sender.reply(toApplicationShouldTerminate: true) }
        Task { @MainActor in
            if model.cleanUp.phase == .cleaning { model.cleanUp.stopCleaning() }
            if releasesFans { await model.fanControl.setAutomatic() }
            while isBusy() {
                try? await Task.sleep(for: .milliseconds(100))
            }
            reply.send()
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(wasBusy ? 10 : 3))
            reply.send()
        }
        return .terminateLater
    }

    /// Reopening CachePop from Finder or a pinned Dock icon restores its main window and Dock presence.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if sender.activationPolicy() == .accessory || sender.isHidden || !hasVisibleWindows, let model = Self.model {
            model.show(model.section ?? .home)
        }
        return true
    }

    /// With a menu bar item showing, closing the window leaves CachePop running for alerts; so
    /// does closing it to start hidden at login, while recording, or while it holds the fans.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !isStartingHidden && !(Self.model?.settings.showsAnyMenuBarItem ?? false)
            && !(Self.model?.monitor.isRecording ?? false)
            && !(Self.model?.fanControl.needsMonitoring ?? false)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in AppDelegate.model?.show(.cleanUp) }
        completionHandler()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}

/// Runs its action once, however many times it's asked.
@MainActor
final class ReplyOnce {
    private var action: (() -> Void)?

    init(_ action: @escaping () -> Void) {
        self.action = action
    }

    func send() {
        action?()
        action = nil
    }
}
