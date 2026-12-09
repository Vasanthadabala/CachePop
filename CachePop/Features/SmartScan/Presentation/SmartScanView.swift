import SwiftUI

/// The page CachePop opens on: free space, one Smart Scan button, and where each section
/// stands. Everything it shows comes from the other sections' own state.
struct SmartScanView: View {
    let scan: SmartScanViewModel
    @Bindable var cleanUp: CleanUpViewModel
    let monitor: SystemMonitorViewModel
    let disk: DiskInfo
    let history: CleanHistory
    let onOpen: (AppSection) -> Void
    let onShowHistory: () -> Void

    /// The sections with a tile, in reading order: what a scan fills in first.
    private static let tiles: [AppSection] = [.cleanUp, .largeFiles, .apps, .photos, .loginItems, .maintenance]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.l) {
                SmartScanHero(scan: scan, cleanUp: cleanUp, disk: disk, history: history,
                              onOpen: onOpen, onShowHistory: onShowHistory)
                    .revealOnAppear(0)

                VitalsStrip(monitor: monitor, onOpen: { onOpen(.systemMonitor) })
                    .revealOnAppear(1)

                Grid(horizontalSpacing: AppTheme.Spacing.m, verticalSpacing: AppTheme.Spacing.m) {
                    ForEach(0..<2, id: \.self) { row in
                        GridRow {
                            ForEach(Self.tiles[(row * 3)..<(row * 3 + 3)]) { section in
                                SectionTile(section: section, summary: scan.summary(for: section)) { onOpen(section) }
                            }
                        }
                    }
                }
                .revealOnAppear(2)

                // Said plainly, so "scan complete" isn't taken to cover what it didn't look at.
                if scan.phase == .results, !scan.includesLargeFiles {
                    InlineNote(text: "Large files and duplicates weren't checked: without Full Disk Access, macOS asks before an app reads Desktop, Documents and Downloads. Open Large Files to check them.")
                        .padding(.horizontal, AppTheme.Spacing.xxs)
                }
            }
            .padding(AppTheme.Spacing.xl)
            .frame(maxWidth: .infinity)
        }
        .animation(AppTheme.Motion.standard, value: scan.phase)
        .sheet(isPresented: $cleanUp.isConfirming) {
            ConfirmCleanSheet(model: cleanUp)
        }
    }
}

// MARK: - Hero

/// The top card: the storage ring, and whatever the scan has to say right now.
private struct SmartScanHero: View {
    let scan: SmartScanViewModel
    let cleanUp: CleanUpViewModel
    let disk: DiskInfo
    let history: CleanHistory
    let onOpen: (AppSection) -> Void
    let onShowHistory: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 28) {
            ring
                .padding(.leading, 4)

            Group {
                switch scan.phase {
                case .idle:     idle
                case .scanning: scanning
                case .results:  results
                case .cleaning: cleaning
                case .done:     done
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .transition(.opacity)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, minHeight: 216, alignment: .leading)
        .card(radius: 22)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("smartScanHero")
    }

    // MARK: Ring

    @ViewBuilder
    private var ring: some View {
        switch scan.phase {
        case .scanning:
            ProgressRing(progress: scan.progress, size: 164, lineWidth: 15)
        case .cleaning:
            ProgressRing(progress: cleanUp.cleaningProgress, size: 164, lineWidth: 15)
        case .done:
            HeroRing(fraction: 1, tint: AppTheme.Status.success) {
                Image(systemName: "checkmark")
                    .font(.system(size: 54, weight: .bold, design: .rounded))
                    .foregroundStyle(AppTheme.Status.success)
                    .symbolEffect(.bounce, options: .nonRepeating, value: scan.phase)
            }
            .accessibilityLabel("Finished")
        case .idle, .results:
            // The stretch of the ring that would come back is drawn in green.
            let reclaim = disk.totalBytes > 0 ? Double(scan.safeToCleanBytes) / Double(disk.totalBytes) : 0
            HeroRing(fraction: disk.usedFraction, highlight: scan.phase == .results ? reclaim : 0) {
                VStack(spacing: 0) {
                    Text(disk.totalBytes > 0 ? "\(Int((disk.usedFraction * 100).rounded()))%" : "—")
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("used")
                        .font(AppTheme.Typography.callout)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(Int((disk.usedFraction * 100).rounded())) percent of \(disk.volumeName) used")
        }
    }

    // MARK: States

    private var idle: some View {
        let free = ByteSize.parts(disk.availableBytes)
        return VStack(alignment: .leading, spacing: 0) {
            HeroCaption(text: disk.volumeName)
            HeroFigure(number: disk.totalBytes > 0 ? free.number : "—", unit: disk.totalBytes > 0 ? "\(free.unit) free" : "")
            Text(disk.totalBytes > 0
                 ? "\(ByteSize.string(disk.usedBytes)) of \(ByteSize.string(disk.totalBytes)) used. One scan looks for junk, unused apps and large files. Nothing is removed until you say so."
                 : "One scan looks for junk, unused apps and large files. Nothing is removed until you say so.")
                .heroDetail()

            HStack(spacing: AppTheme.Spacing.m) {
                Button(action: scan.scan) {
                    Label("Smart Scan", systemImage: "sparkles")
                }
                .buttonStyle(CapsuleButtonStyle(isLarge: true))
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("smartScanStart")

                if history.lastClean != nil {
                    Button(action: onShowHistory) {
                        Label("Freed \(ByteSize.string(history.lifetimeFreedBytes)) so far", systemImage: "clock.arrow.circlepath")
                            .font(AppTheme.Typography.callout)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .help("Show the history of cleans")
                }
            }
            .padding(.top, 16)
        }
    }

    private var scanning: some View {
        VStack(alignment: .leading, spacing: 0) {
            HeroCaption(text: "Smart Scan")
            Text("Scanning your Mac")
                .font(.system(size: 26, weight: .bold, design: .rounded))
            Text("\(scan.activity)… Nothing is changed.")
                .heroDetail()
                .contentTransition(.opacity)

            VStack(alignment: .leading, spacing: 7) {
                ForEach(scan.steps) { step in
                    ScanStepRow(title: step.activity, isRunning: scan.isRunning(step))
                }
            }
            .padding(.top, 12)

            Button("Stop", action: scan.stop)
                .secondaryAction()
                .keyboardShortcut(.cancelAction)
                .padding(.top, 14)
        }
    }

    @ViewBuilder
    private var results: some View {
        let safe = scan.safeToCleanBytes
        VStack(alignment: .leading, spacing: 0) {
            HeroCaption(text: "Scan complete")
            if safe > 0 {
                let parts = ByteSize.parts(safe)
                HeroFigure(number: parts.number, unit: "\(parts.unit) safe to clean", tint: AppTheme.Status.success)
                Text(safeDetail)
                    .heroDetail()
            } else {
                Text(scan.junkFoundBytes > 0 ? "Nothing is ticked for you" : "Nothing to clean")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Text(scan.toReviewBytes > 0
                     ? "\(ByteSize.string(scan.toReviewBytes)) is worth a look. It's yours to decide, so none of it is ticked."
                     : "No caches, logs or leftovers worth removing were found.")
                    .heroDetail()
            }

            HStack(spacing: AppTheme.Spacing.s) {
                if safe > 0 {
                    Button(action: cleanUp.requestClean) {
                        Label("Clean \(ByteSize.string(safe))…", systemImage: "sparkles")
                    }
                    .buttonStyle(CapsuleButtonStyle(isLarge: true))
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("smartScanClean")
                }
                if scan.junkFoundBytes > 0 {
                    Button("Review") { onOpen(.cleanUp) }
                        .secondaryAction()
                        .help("See everything that was found, and choose what to clean")
                }
                Button(action: scan.scan) {
                    Label("Scan Again", systemImage: "arrow.clockwise")
                }
                .secondaryAction()
            }
            .padding(.top, 16)
        }
    }

    private var safeDetail: String {
        let count = scan.safeToCleanCount
        var text = "\(count) \(count == 1 ? "item" : "items") your Mac makes or downloads again by itself."
        if scan.toReviewBytes > 0 {
            text += " \(ByteSize.string(scan.toReviewBytes)) more is yours to review, so it isn't ticked."
        }
        return text
    }

    private var cleaning: some View {
        VStack(alignment: .leading, spacing: 0) {
            HeroCaption(text: "Cleaning")
            Text(cleanUp.cleaningTitle)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .lineLimit(1)
                .truncationMode(.middle)
            Text("\(min(cleanUp.cleaningIndex + 1, cleanUp.cleaningTotal)) of \(cleanUp.cleaningTotal). Each path is checked again before it's removed.")
                .heroDetail()
                .monospacedDigit()
            Button("Stop After This Item", action: cleanUp.stopCleaning)
                .secondaryAction()
                .padding(.top, 16)
        }
    }

    private var done: some View {
        let freed = ByteSize.parts(scan.freedBytes)
        return VStack(alignment: .leading, spacing: 0) {
            HeroCaption(text: "Done")
            HeroFigure(number: freed.number, unit: "\(freed.unit) freed", tint: AppTheme.Status.success)
            Text(doneDetail)
                .heroDetail()
            HStack(spacing: AppTheme.Spacing.s) {
                Button(action: scan.startOver) {
                    Text("Done").frame(minWidth: 70)
                }
                .buttonStyle(CapsuleButtonStyle(isLarge: true))
                .keyboardShortcut(.defaultAction)
                Button("See What Was Cleaned") { onOpen(.cleanUp) }
                    .secondaryAction()
            }
            .padding(.top, 16)
        }
    }

    private var doneDetail: String {
        var text = disk.totalBytes > 0 ? "\(ByteSize.string(disk.availableBytes)) is free now." : ""
        if scan.movedToTrashBytes > 0 {
            text += " \(ByteSize.string(scan.movedToTrashBytes)) went to the Trash, and can be put back from the details."
        }
        return text.trimmingCharacters(in: .whitespaces)
    }
}

private struct HeroCaption: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(AppTheme.Colors.textSecondary)
            .lineLimit(1)
            .padding(.bottom, 2)
    }
}

/// The one big number on the page, with its unit beside it.
private struct HeroFigure: View {
    let number: String
    let unit: String
    var tint: Color?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(number)
                .font(AppTheme.Typography.hero)
                .tracking(-1.5)
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(tint ?? AppTheme.Colors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(unit)
                .font(AppTheme.Typography.heroUnit)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private extension Text {
    func heroDetail() -> some View {
        self.font(AppTheme.Typography.body)
            .foregroundStyle(AppTheme.Colors.textSecondary)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 440, alignment: .leading)
            .padding(.top, 4)
    }
}

private struct ScanStepRow: View {
    let title: String
    let isRunning: Bool

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                if isRunning {
                    Spinner(size: 13)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(AppTheme.Status.success)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 16, height: 16)
            Text(title)
                .font(AppTheme.Typography.callout)
                .foregroundStyle(isRunning ? AppTheme.Colors.textPrimary : AppTheme.Colors.textSecondary)
        }
        .animation(AppTheme.Motion.quick, value: isRunning)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isRunning ? "In progress" : "Done")
    }
}

// MARK: - Vitals

/// Four live readings in one row. Each chip reads the monitor itself, so a new sample redraws
/// only this strip and never the rest of the page.
private struct VitalsStrip: View {
    let monitor: SystemMonitorViewModel
    let onOpen: () -> Void

    var body: some View {
        let snapshot = monitor.snapshot
        HStack(spacing: AppTheme.Spacing.m) {
            VitalChip(symbolName: "cpu", title: "Processor",
                      value: snapshot.map { "\(Int(($0.cpu.total * 100).rounded()))%" },
                      detail: monitor.chipName, hue: Metric.cpu, action: onOpen)
            VitalChip(symbolName: "memorychip", title: "Memory",
                      value: snapshot.map { "\(Int(($0.memory.usedFraction * 100).rounded()))%" },
                      detail: snapshot.map { $0.memory.pressure == .normal ? "No pressure" : $0.memory.pressure.title },
                      hue: Metric.memory, isWarning: snapshot.map { $0.memory.pressure != .normal } ?? false, action: onOpen)
            VitalChip(symbolName: "thermometer.medium", title: "Temperature",
                      value: snapshot?.temperatures.chip.map(SystemMonitorViewModel.temperature),
                      detail: monitor.thermalTitle, hue: Metric.temperature, isWarning: monitor.isHot, action: onOpen)
            if let battery = snapshot?.battery {
                VitalChip(symbolName: battery.isPluggedIn ? "battery.100percent.bolt" : "battery.75percent", title: "Battery",
                          value: "\(battery.percent)%",
                          detail: battery.health.map { "Health \(Int(($0 * 100).rounded()))%" } ?? (battery.isCharging ? "Charging" : "On battery"),
                          hue: Metric.battery, isWarning: battery.health.map { $0 < 0.8 } ?? false, action: onOpen)
            } else {
                VitalChip(symbolName: "arrow.up.arrow.down", title: "Network",
                          value: snapshot.map { ByteSize.rate($0.network.inPerSecond) },
                          detail: snapshot.map { "Up \(ByteSize.rate($0.network.outPerSecond))" },
                          hue: Metric.incoming, action: onOpen)
            }
        }
    }
}

private struct VitalChip: View {
    let symbolName: String
    let title: String
    let value: String?
    let detail: String?
    let hue: Hue
    var isWarning = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IconTile(symbolName: symbolName, size: 32, hue: hue)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                    Text(value ?? "—")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                    if let detail {
                        Text(detail)
                            .font(.system(size: 10.5))
                            .foregroundStyle(isWarning ? AppTheme.Status.warning : AppTheme.Colors.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(radius: AppTheme.Radius.large)
            .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.large, style: .continuous))
        }
        .buttonStyle(PressableRowStyle())
        .help("Open System Monitor")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(value ?? "no reading")\(detail.map { ", \($0)" } ?? "")")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Sections

/// One section on the dashboard: its icon, what the scan found there, and a way in.
private struct SectionTile: View {
    let section: AppSection
    let summary: SmartScanViewModel.Summary
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top) {
                    IconTile(symbolName: section.tileSymbolName, size: 34, style: section.style)
                    Spacer(minLength: 0)
                    ZStack {
                        if summary.isBusy {
                            Spinner(size: 13, color: section.style.tint)
                        } else {
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(isHovered ? section.style.tint : AppTheme.Colors.textTertiary)
                        }
                    }
                    .frame(width: 18, height: 18)
                    .transaction { $0.animation = nil }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(section.title)
                            .font(AppTheme.Typography.headline)
                            .foregroundStyle(AppTheme.Colors.textPrimary)
                        if let headline = summary.headline {
                            Spacer(minLength: 4)
                            Text(headline)
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(summary.hasFindings ? section.style.tint : AppTheme.Colors.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    Text(summary.caption)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .card(raised: isHovered)
            .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.large, style: .continuous))
        }
        .buttonStyle(PressableRowStyle())
        .onHover { hovering in
            withAnimation(AppTheme.Motion.quick) { isHovered = hovering }
        }
        .animation(AppTheme.Motion.standard, value: summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(section.title), \([summary.headline, summary.caption].compactMap { $0 }.joined(separator: ", "))")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("smartScanTile.\(section.rawValue)")
    }
}
