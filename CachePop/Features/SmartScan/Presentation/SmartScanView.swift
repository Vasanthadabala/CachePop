import AppKit
import SwiftUI

/// The page CachePop opens on: free space, one button for a quick scan of app caches and logs,
/// and a tile for each thing that scan looks at. Everything here stays on this page: a tile
/// opens what it found in place, and so do the results of a clean and the history.
struct SmartScanView: View {
    @Bindable var scan: SmartScanViewModel
    @Bindable var cleanUp: CleanUpViewModel
    let disk: DiskInfo
    let history: CleanHistory

    @State private var isShowingHistory = false
    @State private var isShowingCleaned = false

    /// Four tiles, two to a row.
    private let columns = Array(repeating: GridItem(.flexible(), spacing: AppTheme.Spacing.m, alignment: .top), count: 2)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.l) {
                SmartScanHero(scan: scan, cleanUp: cleanUp, disk: disk, history: history,
                              onShowCleaned: { isShowingCleaned = true }, onShowHistory: { isShowingHistory = true })
                    .revealOnAppear(0)
                    .sheet(isPresented: $cleanUp.isConfirming) {
                        ConfirmCleanSheet(model: cleanUp)
                    }

                VStack(alignment: .leading, spacing: 10) {
                    Text(scan.phase == .idle || scan.phase == .scanning ? "What the quick scan looks at" : "What it found")
                        .font(AppTheme.Typography.title2)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .padding(.leading, 2)
                        .accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: columns, spacing: AppTheme.Spacing.m) {
                        ForEach(scan.tiles) { tile in
                            QuickScanTile(tile: tile) { scan.open(tile) }
                        }
                    }
                }
                .revealOnAppear(1)
                .sheet(isPresented: Binding(get: { scan.openedTileID != nil }, set: { if !$0 { scan.openedTileID = nil } })) {
                    SmartScanDetailSheet(scan: scan, model: cleanUp)
                }

                InlineNote(text: "A quick scan stays shallow. Xcode data, project builds, downloads, large files and unused apps have their own sections in the sidebar.")
                    .padding(.horizontal, AppTheme.Spacing.xxs)
            }
            .padding(AppTheme.Spacing.xl)
            .frame(maxWidth: .infinity)
        }
        .animation(AppTheme.Motion.standard, value: scan.phase)
        // Rows locked by an open app unlock when it quits, and lock when it opens, as in Clean Up.
        .task(id: scan.phase) { await cleanUp.refreshRunningApps() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            Task { await cleanUp.refreshRunningApps() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            Task { await cleanUp.refreshRunningApps() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await cleanUp.refreshRunningApps() }
        }
        // A new scan (⌘R) drops the report: its summary has nothing left to show.
        .onChange(of: cleanUp.report == nil) { _, isGone in
            if isGone { isShowingCleaned = false }
        }
        .sheet(isPresented: $isShowingHistory) {
            HistorySheet(history: history)
        }
        .sheet(isPresented: $isShowingCleaned) {
            // The same summary Clean Up shows, with Put Back, without leaving this page.
            if let report = cleanUp.report {
                CleanUpResultView(report: report, disk: disk, model: cleanUp) {
                    isShowingCleaned = false
                    scan.startOver()
                }
                .frame(width: 720, height: 600)
                .background(AppTheme.Colors.canvas)
            }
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
    let onShowCleaned: () -> Void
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
            ProgressRing(progress: scan.scanProgress, size: 164, lineWidth: 15)
        case .cleaning:
            ProgressRing(progress: cleanUp.cleaningProgress, size: 164, lineWidth: 15)
        case .done:
            // Not a green tick when nothing was removed: everything was skipped or failed.
            let tint = scan.removedNothing ? AppTheme.Status.warning : AppTheme.Status.success
            HeroRing(fraction: 1, tint: tint) {
                Image(systemName: scan.removedNothing ? "exclamationmark" : "checkmark")
                    .font(.system(size: 54, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
                    .symbolEffect(.bounce, options: .nonRepeating, value: scan.phase)
            }
            .accessibilityLabel(scan.removedNothing ? "Nothing removed" : "Finished")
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
            // Short enough for two lines beside the ring, with no word left alone on a third.
            Text(disk.totalBytes > 0
                 ? "\(ByteSize.string(disk.usedBytes)) of \(ByteSize.string(disk.totalBytes)) used. A quick scan finds app caches and logs, which your Mac makes again by itself. You choose what goes."
                 : "A quick scan finds app caches and logs, which your Mac makes again by itself. You choose what goes.")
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
            Text("Scanning app caches")
                .font(.system(size: 26, weight: .bold, design: .rounded))
            Text("Measuring what apps and macOS keep to work faster. Nothing is changed.")
                .heroDetail()

            Button("Stop", action: scan.stop)
                .stopAction()
                .keyboardShortcut(.cancelAction)
                .padding(.top, 14)
        }
    }

    @ViewBuilder
    private var results: some View {
        let safe = scan.safeToCleanBytes
        VStack(alignment: .leading, spacing: 0) {
            HeroCaption(text: "Quick scan complete")
            if safe > 0 {
                let parts = ByteSize.parts(safe)
                HeroFigure(number: parts.number, unit: "\(parts.unit) safe to clean", tint: AppTheme.Status.success)
                Text(safeDetail)
                    .heroDetail()
            } else {
                Text(emptyTitle)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Text(emptyDetail)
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
                Button(action: scan.scan) {
                    Label("Scan Again", systemImage: "arrow.clockwise")
                }
                .secondaryAction()
            }
            .padding(.top, 16)
        }
    }

    /// Nothing ticked: because the user chose so, because all of it is locked, or because
    /// there was nothing.
    private var emptyTitle: String {
        if scan.junkFoundBytes > 0 { return "Nothing is ticked for you" }
        return scan.lockedCount > 0 ? "Nothing to clean right now" : "Nothing to clean"
    }

    private var emptyDetail: String {
        if scan.notTickedBytes > 0 {
            return "\(ByteSize.string(scan.notTickedBytes)) was found. Open a tile below to choose what to clean."
        }
        return scan.lockedCount > 0 ? "What it found is locked. Open a tile below to see why." : "App caches and logs are already small."
    }

    private var safeDetail: String {
        let count = scan.safeToCleanCount
        var text = "\(count) \(count == 1 ? "item" : "items") your Mac makes or downloads again by itself. Open a tile below to see what's inside."
        if scan.notTickedBytes > 0 {
            text += " \(ByteSize.string(scan.notTickedBytes)) more isn't ticked."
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
            HeroCaption(text: scan.removedNothing ? "Nothing removed" : "Done")
            HeroFigure(number: freed.number, unit: "\(freed.unit) freed",
                       tint: scan.removedNothing ? nil : AppTheme.Status.success)
            Text(doneDetail)
                .heroDetail()
            HStack(spacing: AppTheme.Spacing.s) {
                Button(action: scan.startOver) {
                    Text("Done").frame(minWidth: 70)
                }
                .buttonStyle(CapsuleButtonStyle(isLarge: true))
                .keyboardShortcut(.defaultAction)
                Button("See What Was Cleaned", action: onShowCleaned)
                    .secondaryAction()
            }
            .padding(.top, 16)
        }
    }

    private var doneDetail: String {
        var text = disk.totalBytes > 0 ? "\(ByteSize.string(disk.availableBytes)) is free now." : ""
        if scan.movedToTrashBytes > 0 {
            text += " \(ByteSize.string(scan.movedToTrashBytes)) went to the Trash, and can be put back from the summary."
        }
        // What was left alone or went wrong; the summary says why.
        var outcomes: [String] = []
        if scan.skippedCount > 0 { outcomes.append("\(scan.skippedCount) skipped") }
        if scan.failedCount > 0 { outcomes.append("\(scan.failedCount) \(scan.failedCount == 1 ? "needs" : "need") attention") }
        if !outcomes.isEmpty {
            text += " \(outcomes.joined(separator: " and ")). See what was cleaned for why."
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

// MARK: - Tiles

/// The colour of each of the four things the quick scan looks at, shared by its tile and its
/// details. The icons are drawn like the sidebar's, white on a coloured tile, in the sidebar's
/// own colours. Only the icons carry these; figures and ticks stay in the page's colour.
enum QuickScanColors {
    static func style(for category: SmartScanViewModel.Category) -> ModuleStyle {
        switch category {
        case .apps:  AppTheme.Modules.apps
        case .web:   AppTheme.Modules.maintenance
        case .macOS: AppTheme.Modules.cleanUp
        case .logs:  AppTheme.Modules.largeFiles
        }
    }
}

/// One of the four things the quick scan looks at. After a scan it shows what was found there, and opens
/// the details in place.
private struct QuickScanTile: View {
    let tile: SmartScanViewModel.Tile
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.moduleStyle) private var moduleStyle

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top) {
                    // White on its own colour, like a sidebar icon. One with nothing in it goes grey.
                    IconTile(symbolName: tile.symbolName, size: 34,
                             style: tile.state == .nothing ? nil : QuickScanColors.style(for: tile.category))
                    Spacer(minLength: 0)
                    mark
                        .frame(width: 18, height: 18)
                        .transaction { $0.animation = nil }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(tile.title)
                            .font(AppTheme.Typography.headline)
                            .foregroundStyle(AppTheme.Colors.textPrimary)
                            .lineLimit(1)
                        if tile.hasDetails, tile.bytes > 0 {
                            Spacer(minLength: 4)
                            Text(ByteSize.string(tile.bytes))
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(tile.selection == .off ? AppTheme.Colors.textSecondary : moduleStyle.tint)
                                .lineLimit(1)
                                .layoutPriority(1)
                        }
                    }
                    Text(tile.caption)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .card(raised: isHovered && tile.hasDetails)
            .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.large, style: .continuous))
        }
        .buttonStyle(PressableRowStyle())
        .disabled(!tile.hasDetails)
        .opacity(tile.state == .nothing ? 0.6 : 1)
        .onHover { hovering in
            withAnimation(AppTheme.Motion.quick) { isHovered = hovering }
        }
        .animation(AppTheme.Motion.standard, value: tile)
        .help(tile.hasDetails ? "Show what's inside" : tile.caption)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(tile.hasDetails ? .isButton : [])
        .accessibilityIdentifier("smartScanTile.\(tile.id)")
    }

    /// Top right: working, ticked, partly ticked, locked, or a way in.
    @ViewBuilder
    private var mark: some View {
        switch tile.state {
        case .scanning:
            Spinner(size: 13, color: moduleStyle.tint)
        case .locked:
            Image(systemName: "lock.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppTheme.Colors.textTertiary)
        case .found:
            Image(systemName: tile.selection == .on ? "checkmark.circle.fill" : tile.selection == .mixed ? "minus.circle.fill" : "circle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tile.selection == .off ? AppTheme.Colors.textTertiary : moduleStyle.tint)
        case .waiting, .nothing:
            EmptyView()
        }
    }

    private var label: String {
        var parts = [tile.title]
        if tile.hasDetails, tile.bytes > 0 { parts.append(ByteSize.string(tile.bytes)) }
        parts.append(tile.caption)
        if tile.state == .found {
            parts.append(tile.selection == .on ? "ticked" : tile.selection == .mixed ? "partly ticked" : "not ticked")
        }
        return parts.joined(separator: ", ")
    }
}
