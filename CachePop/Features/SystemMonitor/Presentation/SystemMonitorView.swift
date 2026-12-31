import AppKit
import SwiftUI

/// Six focused pages, using one sampler and the same compact visual language as the menus.
struct SystemMonitorView: View {
    @Bindable var model: SystemMonitorViewModel
    let fanControl: FanControlViewModel
    let disk: DiskInfo
    let onOpenMenuBarSettings: () -> Void
    let onOpenSection: (AppSection) -> Void
    @State private var showsDetails = false
    /// Whether this copy of the view asked for the process list. It can't go by the page when it
    /// disappears: leaving the section resets the page first, and by then a newer copy may be up.
    @State private var readsProcesses = false
    private var page: MonitorPage {
        get { model.activePage }
        nonmutating set { model.activePage = newValue }
    }
    @State private var exportError: String?

    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Label("\(model.chipName) · \(ByteSize.memory(Int64(ProcessInfo.processInfo.physicalMemory)))",
                          systemImage: "desktopcomputer")
                        .font(AppTheme.Typography.headline)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Sensors & Status", systemImage: "list.bullet.rectangle") { showsDetails = true }
                        .accessibilityIdentifier("monitorDetails")
                    Button(model.isRecording ? "Stop Recording" : "Record", systemImage: model.isRecording ? "stop.circle" : "record.circle") {
                        if model.isRecording { model.stopRecording() } else { model.startRecording() }
                    }.accessibilityIdentifier("monitorRecording")
                    MonitorOptionsMenu(model: model, onExport: exportLog, onOpenMenuBarSettings: onOpenMenuBarSettings)
                    // macOS menus don't take the filled style, so the fill is drawn behind it.
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .frame(width: 34, height: 20)
                    .modifier(FilledLikeProminentButton())
                    .help("Monitor options")
                    .accessibilityLabel("Monitor options")
                    .accessibilityIdentifier("monitorOptions")
                }
                .controlSize(.small)
                // Filled in the page's colour, with white text, whether or not the window is in front.
                .buttonStyle(ProminentButtonStyle())
                if let exportError { InlineNote(text: exportError, tone: .warning) }
                SectionTabBar(selection: $model.activePage,
                              options: MonitorPage.allCases.map { ($0, $0.rawValue, $0.symbolName) })
                    .accessibilityRepresentation {
                        Picker("Monitor page", selection: $model.activePage) {
                            ForEach(MonitorPage.allCases, id: \.self) { page in
                                Text(page.rawValue).tag(page)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .accessibilityIdentifier("monitorPages")
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        MonitorPageContent(model: model, fanControl: fanControl, disk: disk, onOpenSection: onOpenSection)
                    }.frame(maxWidth: .infinity).padding(.bottom, 12).id("monitorPageTop")
                }
                // Cards fade as they pass under the page tabs, instead of being cut off.
                .scrollEdgeEffectStyle(.soft, for: .top)
                .accessibilityIdentifier("monitorPageContent")
            }
            .padding(.horizontal, AppTheme.Layout.pageGutter).padding(.top, AppTheme.Layout.pageTop)
            .onChange(of: page) { _, new in
                setReadsProcesses(new.showsProcesses)
                if new == .cpu { model.processSort = .cpu }
                if new == .memory { model.processSort = .memory }
                proxy.scrollTo("monitorPageTop", anchor: .top)
            }
            .task(id: model.scrollToProcesses) {
                guard model.scrollToProcesses else { return }
                page = model.processSort == .memory ? .memory : .cpu
                await Task.yield()
                withAnimation { proxy.scrollTo("processes", anchor: .bottom) }
                model.scrollToProcesses = false
            }
        }
        .onAppear { model.begin("monitorDetails"); setReadsProcesses(page.showsProcesses) }
        .onDisappear { setReadsProcesses(false); model.end("monitorDetails") }
        .sheet(isPresented: $showsDetails) { MonitorDetailsView(model: model, disk: disk) }
        .confirmationDialog("Quit \(model.processToQuit?.name ?? "")?",
                            isPresented: Binding(get: { model.processToQuit != nil }, set: { if !$0 { model.processToQuit = nil } }),
                            presenting: model.processToQuit) { process in
            Button("Quit") { model.quit(process) }
            Button("Cancel", role: .cancel) { model.processToQuit = nil }
        } message: { _ in Text("It quits the same way as choosing Quit in the app. If something isn't saved, the app asks first.") }
    }

    private func setReadsProcesses(_ reads: Bool) {
        guard reads != readsProcesses else { return }
        readsProcesses = reads
        if reads { model.begin("section") } else { model.end("section") }
    }

    private func exportLog() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "CachePop-monitor.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try MonitorLogRecord.csv(model.logRecords).write(to: url, atomically: true, encoding: .utf8); exportError = nil }
        catch { exportError = "The recording couldn't be saved: \(error.localizedDescription)" }
    }
}

/// Its own view, as it counts the recording's readings: in the page's toolbar, each new one
/// redrew the whole toolbar every second while recording.
private struct MonitorOptionsMenu: View {
    let model: SystemMonitorViewModel
    let onExport: () -> Void
    let onOpenMenuBarSettings: () -> Void

    var body: some View {
        Menu {
            Button("Export CSV", systemImage: "square.and.arrow.up", action: onExport).disabled(model.recordingLog.isEmpty)
            Button("Menu Bar Settings", systemImage: "menubar.rectangle", action: onOpenMenuBarSettings)
            if !model.recordingLog.isEmpty {
                Text("\(model.recordingLog.count) readings · keeps the last \(SystemMonitorViewModel.logLimit / 60) minutes")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 13, weight: .medium))
        }
    }
}

/// The open page. It reads the live snapshot itself, so a new reading every second redraws only
/// the page, not the toolbar and its menu above it.
private struct MonitorPageContent: View {
    let model: SystemMonitorViewModel
    let fanControl: FanControlViewModel
    let disk: DiskInfo
    let onOpenSection: (AppSection) -> Void

    var body: some View {
        if let snapshot = model.snapshot {
            switch model.activePage {
            case .cpu: CPUOverview(model: model, snapshot: snapshot)
            case .gpu: GPUOverview(model: model, snapshot: snapshot)
            case .drive: DriveOverview(model: model, snapshot: snapshot, disk: disk, onOpenSection: onOpenSection)
            case .memory: MemoryOverview(model: model, snapshot: snapshot)
            case .sensors: SensorsOverview(model: model, snapshot: snapshot, fanControl: fanControl)
            case .battery: BatteryOverview(model: model, snapshot: snapshot)
            }
        } else {
            ProgressView("Reading sensors…").frame(maxWidth: .infinity, minHeight: 180)
        }
    }
}

struct StatRow: View {
    let label: String
    let value: String
    var color: Color?
    var body: some View {
        HStack(spacing: 6) {
            if let color {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
            Text(label).foregroundStyle(AppTheme.Colors.textSecondary)
            Spacer(minLength: 8)
            Text(value).monospacedDigit().lineLimit(1)
        }.font(AppTheme.Typography.callout)
    }
}

/// Automatic or custom fan speeds, and the one-time helper setup.
struct FanControlPanel: View {
    let control: FanControlViewModel
    let fans: [FanSample]
    @State private var showsBoostRules = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            switch control.status {
            case .notInstalled:
                Text("Set fan speeds yourself, for example to keep the Mac cooler during a long build.")
                    .font(AppTheme.Typography.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Turn On Fan Control…", action: control.install)
                    .accessibilityIdentifier("enableFanControl")
                Text("Installs a small helper with administrator rights. macOS asks you to allow it.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .needsApproval:
                InlineNote(text: "Allow “CachePop” in System Settings › General › Login Items & Extensions.", symbolName: "hand.raised")
                HStack {
                    Button("Open System Settings", action: control.openApprovalSettings)
                    Button("Check Again", action: control.refreshStatus)
                }
            case .unavailable(let reason):
                InlineNote(text: reason, symbolName: "exclamationmark.triangle", tone: .warning)
            case .ready:
                PillPicker(title: "Fan speed", selection: modeBinding,
                           options: FanControlViewModel.Mode.allCases.map { ($0, $0.title) }, fillsWidth: true)
                .disabled(control.isWorking)
                .accessibilityIdentifier("fanControlMode")

                if control.isCustom {
                    ForEach(fans) { fan in
                        HStack(spacing: AppTheme.Spacing.xs) {
                            Text("Fan \(fan.index + 1)")
                                .font(AppTheme.Typography.callout)
                                .frame(width: 44, alignment: .leading)
                            Slider(value: targetBinding(fan), in: fan.minimum...max(fan.maximum, fan.minimum + 1), step: 100) { editing in
                                if !editing { Task { await control.apply(fans) } }
                            }
                            .accessibilityLabel("Fan \(fan.index + 1) target speed")
                            .accessibilityIdentifier("fanTarget\(fan.index)")
                            .disabled(control.isWorking)
                            Text("\(Int(control.target(for: fan)).formatted()) rpm")
                                .font(AppTheme.Typography.callout)
                                .monospacedDigit()
                                .frame(width: 76, alignment: .trailing)
                        }
                    }
                    HStack {
                        Button("Full Speed") { Task { await control.applyMaximum(fans) } }
                            .controlSize(.small)
                            .disabled(control.isWorking)
                        Spacer()
                    }
                }
                // While cooling down after heat, the note below says what's happening.
                if control.mode == .autoBoost, !control.isBoostCoolingDown {
                    Text(control.activeBoostPercent.map { "Boosting to \(Int($0))% of maximum." }
                         ?? "Watching temperatures. macOS controls the fans until a rule matches.")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Auto Boost Rules…") { showsBoostRules = true }
                    .controlSize(.small)
                    .accessibilityIdentifier("fanBoostRules")
                Text("Fans never go below what macOS allows, and go back to automatic when CachePop quits or the Mac gets hot.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let message = control.message {
                InlineNote(text: message, symbolName: "info.circle")
            }
        }
        .sheet(isPresented: $showsBoostRules) { FanBoostRulesView(control: control) }
    }

    private var modeBinding: Binding<FanControlViewModel.Mode> {
        Binding(
            get: { control.mode },
            set: { mode in
                Task {
                    switch mode {
                    case .custom: await control.apply(fans)
                    case .automatic: await control.setAutomatic()
                    case .autoBoost: await control.enableAutoBoost(fans)
                    }
                }
            }
        )
    }

    private func targetBinding(_ fan: FanSample) -> Binding<Double> {
        Binding(get: { control.target(for: fan) }, set: { control.targets[fan.index] = $0 })
    }
}

/// The look of a small `ProminentButtonStyle` button, for a control that can't take that style
/// itself: white on System Monitor's colour, like the buttons beside it, whether or not the
/// window is in front.
private struct FilledLikeProminentButton: ViewModifier {
    func body(content: Content) -> some View {
        content
            .tint(Color.white)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(AppSection.systemMonitor.style.control)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
