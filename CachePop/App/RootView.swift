import AppKit
import SwiftUI

struct RootView: View {
    @State private var model: AppModel

    init(model: AppModel) {
        _model = State(initialValue: model)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ZStack {
            if model.isMainWindowContentActive {
                HStack(spacing: 0) {
                    AppSidebar(model: model)
                        // Navigation is permanent. A restored split-view collapse would put
                        // the custom page bar underneath the window's traffic lights.
                        .padding(.top, 36)
                        .overlay(alignment: .top) { sidebarTitleStrip }
                        .frame(width: 236)
                    let section = model.section ?? .home
                    VStack(spacing: 0) {
                        SectionPageBar(model: model, section: section)
                        detail
                            .id(section)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // Everything in the section takes its colour from here.
                    .environment(\.moduleStyle, section.style)
                    .tint(section.style.control)
                    // Except ordinary buttons, which stay neutral.
                    .buttonStyle(NeutralButtonStyle())
                }
                .ignoresSafeArea(.container, edges: .top)
                .background(WindowBackground())
                .foregroundStyle(AppTheme.Colors.textPrimary)
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .toolbar(removing: .title)

                if model.isLaunching {
                    LaunchScreen(onFinished: { model.endLaunch(reduceMotion: reduceMotion) })
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
        }
        .frame(minWidth: AppTheme.Layout.minimumWindowSize.width, minHeight: AppTheme.Layout.minimumWindowSize.height)
        .onAppear {
            model.resumeMainWindowContent()
            model.openMainWindow = { [openWindow] in openWindow(id: CachePopApp.mainWindowID) }
            // At launch, the reading `startMonitoring` began answers this too.
            model.refreshDisk(onlyIfChanged: true)
            model.monitor.begin("window")
            #if DEBUG
            if DemoMode.isMonitorUITest || DemoMode.isAuditUITest {
                model.endLaunch(reduceMotion: true)
                DemoMode.prepareMonitorTestWindow()
            }
            #endif
        }
        .onDisappear {
            model.monitor.end("window")
            model.suspendMainWindowContent()
        }
        .onChange(of: model.settings.appearance) { _, mode in mode.apply() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Switching apps back and forth would read free space in full each time.
            model.refreshDisk(onlyIfChanged: true)
            PermissionsManager.shared.refresh()
            model.fanControl.refreshStatus()
            model.settings.refreshLoginItem()
        }
        .task { await model.finishLaunchIfStuck(reduceMotion: reduceMotion) }
        #if DEBUG
        .task { await DemoTour.runIfRequested(model: model) }
        #endif
    }

    /// The strip above the sidebar, beside the traffic lights, works like the page bar: there
    /// macOS's own double-click would shrink the window to its earlier size, not the default.
    private var sidebarTitleStrip: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .fillsWindowOnDoubleClick()
            .allowsWindowActivationEvents(true)
            .frame(height: 36)
            .padding(.leading, 80)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var detail: some View {
        switch model.section ?? .home {
        case .smartScan:
            SmartScanView(scan: model.smartScan, cleanUp: model.cleanUp, disk: model.disk)
        case .maintenance:
            MaintenanceView(model: model.maintenance)
        case .cleanUp:
            CleanUpView(model: model.cleanUp, disk: model.disk, history: model.history, isShowingHistory: $model.isShowingHistory)
        case .largeFiles:
            LargeFilesView(model: model.largeFiles)
        case .duplicates:
            LargeFilesView(model: model.duplicates)
        case .organize:
            OrganizeView(model: model.organize)
        case .photos:
            PhotosView(model: model.photos)
        case .systemMonitor:
            SystemMonitorView(model: model.monitor, fanControl: model.fanControl, disk: model.disk,
                              onOpenMenuBarSettings: {
                                  model.settings.selectedTab = .menuBar
                                  withAnimation(AppTheme.Motion.standard) { model.section = .settings }
                              }) { section in
                withAnimation(AppTheme.Motion.standard) { model.section = section }
            }
        case .diskUsage:
            DiskUsageView(model: model.diskUsage, disk: model.disk) { section in
                withAnimation(AppTheme.Motion.standard) { model.section = section }
            }
        case .apps:
            AppsView(model: model.apps)
        case .loginItems:
            LoginItemsView(model: model.loginItems)
        case .settings:
            SettingsView(settings: model.settings, model: model)
        }
    }
}

/// The page bar, reading the section's live status itself: a monitor sample or a measured
/// folder then redraws the bar alone, not the whole window and the open section.
private struct SectionPageBar: View {
    let model: AppModel
    let section: AppSection

    var body: some View {
        PageBar(section: section, subtitle: model.pageSubtitle(for: section)) {
            if section == .smartScan {
                SmartScanHistoryButton(history: model.history)
            }
        }
    }
}

private struct SmartScanHistoryButton: View {
    let history: CleanHistory
    @State private var isShowingHistory = false

    var body: some View {
        Button {
            isShowingHistory = true
        } label: {
            Label("Cleaning history", systemImage: "clock.arrow.circlepath")
        }
        .secondaryAction()
        .help("Show cleaning history")
        .accessibilityIdentifier("smartScanHistory")
        .sheet(isPresented: $isShowingHistory) {
            HistorySheet(history: history)
        }
    }
}
