import AppKit
import SwiftUI

/// The page CachePop opens on: free space, one button for a quick scan of app caches and logs,
/// and a tile for each thing that scan looks at. Everything here stays on this page: a tile
/// opens what it found in place, and so do the results of a clean and the history.
struct SmartScanView: View {
    @Bindable var scan: SmartScanViewModel
    @Bindable var cleanUp: CleanUpViewModel
    let disk: DiskInfo

    @State private var isShowingCleaned = false

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    SmartScanHero(scan: scan, cleanUp: cleanUp, disk: disk, onShowCleaned: { isShowingCleaned = true })
                        .revealOnAppear(0)
                        .sheet(isPresented: $cleanUp.isConfirming) {
                            ConfirmCleanSheet(model: cleanUp)
                        }

                    VStack(alignment: .leading, spacing: 12) {
                        let showsScope = scan.phase == .idle || scan.phase == .scanning
                        HStack {
                            Text(showsScope ? "What Smart Scan checks" : "Scan results")
                                .font(AppTheme.Typography.title)
                                .accessibilityAddTraits(.isHeader)
                            Spacer()
                            if showsScope {
                                Label("Review before cleaning", systemImage: "checkmark.shield")
                                    .font(AppTheme.Typography.callout)
                                    .foregroundStyle(AppTheme.Colors.textSecondary)
                            } else {
                                let count = scan.lockedCount
                                if count > 0 {
                                    Label("\(count) locked", systemImage: "lock.fill")
                                        .font(AppTheme.Typography.callout)
                                        .foregroundStyle(AppTheme.Colors.textSecondary)
                                }
                            }
                        }
                        .padding(.horizontal, 2)
                        HStack(alignment: .top, spacing: AppTheme.Spacing.m) {
                            ForEach(scan.tiles) { tile in
                                QuickScanTile(tile: tile, canChoose: scan.canChoose) { scan.open(tile) }
                            }
                        }
                    }
                    .revealOnAppear(1)
                    .sheet(isPresented: Binding(get: { scan.openedTileID != nil }, set: { if !$0 { scan.openedTileID = nil } })) {
                        SmartScanDetailSheet(scan: scan, model: cleanUp)
                    }
                }
                .padding(.horizontal, AppTheme.Layout.pageGutter)
                .padding(.top, AppTheme.Layout.pageTop)
                .padding(.bottom, scan.canChoose ? 76 : AppTheme.Spacing.xl)
                .frame(maxWidth: .infinity)
            }

            if scan.canChoose {
                ActionBarScrim()
                CleanupSelectionBar(model: cleanUp, buttonTitle: "Clean Selected…", buttonIdentifier: "smartScanClean")
            }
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
    let onShowCleaned: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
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

            ring
                .padding(.horizontal, 42)
        }
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .padding(.horizontal, 34)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity, minHeight: 270, alignment: .leading)
        .background(ScanArtwork(style: AppTheme.Modules.smartScan))
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.hero, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: AppTheme.Radius.hero, style: .continuous)
            .strokeBorder(AppTheme.Colors.cardEdge))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("smartScanHero")
    }

    @ViewBuilder
    private var ring: some View {
        switch scan.phase {
        case .scanning:
            dial(fraction: scan.scanProgress, label: "Scanned")
        case .cleaning:
            dial(fraction: cleanUp.cleaningProgress, label: "Cleaned")
        case .done:
            let tint = scan.removedNothing ? AppTheme.Status.warning : AppTheme.Status.success
            HeroRing(fraction: 1, tint: tint) {
                Image(systemName: scan.removedNothing ? "exclamationmark" : "checkmark")
                    .font(.system(size: 54, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
            }
            .accessibilityLabel(scan.removedNothing ? "Nothing removed" : "Finished")
        case .idle, .results:
            dial(fraction: disk.totalBytes > 0 ? disk.usedFraction : nil, label: "Disk used")
        }
    }

    private func dial(fraction: Double?, label: String) -> some View {
        let value = fraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
        return HeroRing(fraction: fraction ?? 0) {
            VStack(spacing: 1) {
                Text(value)
                    .font(.system(size: 37, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .steadyFigure()
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AppTheme.Colors.textSecondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }

    // MARK: States

    private var idle: some View {
        let free = ByteSize.parts(disk.availableBytes)
        return VStack(alignment: .leading, spacing: 0) {
            Label(disk.volumeName, systemImage: "internaldrive.fill")
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.bottom, 5)
            HeroFigure(number: disk.totalBytes > 0 ? free.number : "—", unit: disk.totalBytes > 0 ? "\(free.unit) free" : "")
            Text(disk.totalBytes > 0
                 ? "\(ByteSize.string(disk.usedBytes)) of \(ByteSize.string(disk.totalBytes)) used"
                 : "Reading storage…")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(AppTheme.Colors.textSecondary)
            Button(action: scan.scan) {
                Label("Smart Scan", systemImage: "magnifyingglass")
            }
            .buttonStyle(ScanButtonStyle())
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("smartScanStart")
            .help("Find caches and logs your Mac can recreate. You choose what to remove.")
            .padding(.top, 26)
        }
    }

    private var scanning: some View {
        VStack(alignment: .leading, spacing: 0) {
            HeroCaption(text: "Smart Scan")
            Text("Scanning app caches")
                .font(.system(size: 26, weight: .bold, design: .rounded))
            Text("Measuring what apps and macOS keep to work faster. Nothing is changed.")
                .heroDetail()

            Button("Stop", systemImage: "stop.fill", action: scan.stop)
                .buttonStyle(ScanButtonStyle())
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
                HeroFigure(number: parts.number, unit: "\(parts.unit) safe to clean")
                Text(safeDetail)
                    .heroDetail()
            } else {
                Text(emptyTitle)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Text(emptyDetail)
                    .heroDetail()
            }

            Button(action: scan.scan) {
                Label("Scan Again", systemImage: "arrow.clockwise")
            }
            .buttonStyle(ScanButtonStyle())
            .padding(.top, 16)
        }
    }

    /// Nothing ticked: because the user chose so, because all of it is locked, or because
    /// there was nothing.
    private var emptyTitle: String {
        if scan.junkFoundBytes > 0 { return "Nothing selected" }
        return scan.lockedCount > 0 ? "Nothing to clean right now" : "Nothing to clean"
    }

    private var emptyDetail: String {
        if scan.notTickedBytes > 0 {
            return "\(ByteSize.string(scan.notTickedBytes)) was found. Review a category to choose what to clean."
        }
        return scan.lockedCount > 0 ? "All items are locked. Review a category to see why." : "App caches and logs are already small."
    }

    private var safeDetail: String {
        let count = scan.safeToCleanCount
        var text = "\(count) \(count == 1 ? "item" : "items") selected. Open a category to make changes."
        if scan.notTickedBytes > 0 {
            text += " \(ByteSize.string(scan.notTickedBytes)) unselected."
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
                .buttonStyle(ScanButtonStyle(secondary: true))
                .padding(.top, 16)
        }
    }

    private var done: some View {
        let freed = ByteSize.parts(scan.freedBytes)
        return VStack(alignment: .leading, spacing: 0) {
            HeroCaption(text: scan.removedNothing ? "Nothing removed" : "Done")
            HeroFigure(number: freed.number, unit: "\(freed.unit) freed",
                       tint: scan.removedNothing ? AppTheme.Status.warning : AppTheme.Colors.textPrimary)
            Text(doneDetail)
                .heroDetail()
            FlowLayout {
                Button(action: scan.startOver) {
                    Text("Done").frame(minWidth: 70)
                }
                .buttonStyle(ScanButtonStyle())
                .keyboardShortcut(.defaultAction)
                Button("View Summary", action: onShowCleaned)
                    .buttonStyle(ScanButtonStyle(secondary: true))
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
            text += " \(outcomes.joined(separator: " and ")). View the summary for details."
        }
        return text.trimmingCharacters(in: .whitespaces)
    }
}

private struct HeroCaption: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(AppTheme.Colors.textSecondary)
            .padding(.bottom, 5)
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
                .steadyFigure()
                .foregroundStyle(tint ?? AppTheme.Colors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(unit)
                .font(AppTheme.Typography.heroUnit)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private extension Text {
    func heroDetail() -> some View {
        self.font(.system(size: 14))
            .foregroundStyle(AppTheme.Colors.textSecondary)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 440, alignment: .leading)
            .padding(.top, 4)
    }
}

private struct ScanButtonStyle: ButtonStyle {
    var secondary = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .bold))
            .lineLimit(1)
            .foregroundStyle(secondary ? AppTheme.Colors.textPrimary : .white)
            .padding(.horizontal, secondary ? 15 : 22)
            .frame(minHeight: 42)
            .background(Capsule().fill(secondary ? AppTheme.Colors.buttonFill : AppTheme.Modules.smartScan.control))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.76 : 1)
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
    let canChoose: Bool
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.moduleStyle) private var moduleStyle

    var body: some View {
        Button(action: action) {
            let color = QuickScanColors.style(for: tile.category)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    IconTile(symbolName: tile.symbolName, size: 44,
                             style: tile.state == .nothing ? nil : color)
                    Spacer(minLength: 4)
                    mark
                        .frame(width: 20, height: 20)
                        .transaction { $0.animation = nil }
                }
                Text(tile.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.top, 15)
                if tile.hasDetails, tile.bytes > 0 {
                    Text(ByteSize.string(tile.bytes))
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .steadyFigure()
                        .foregroundStyle(tile.selection == .off ? AppTheme.Colors.textSecondary : moduleStyle.tint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.top, 4)
                }
                Text(tile.caption)
                    .font(AppTheme.Typography.callout)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .multilineTextAlignment(.leading)
                    .lineSpacing(2)
                    .lineLimit(isResult ? 2 : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 5)
                if tile.hasDetails {
                    Spacer(minLength: 10)
                    HStack(spacing: 4) {
                        Text(canChoose && tile.state != .locked ? "Review" : "View details")
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(moduleStyle.tint)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: isResult ? 215 : 166, maxHeight: .infinity, alignment: .topLeading)
            .background {
                if isHovered && tile.hasDetails {
                    RoundedRectangle(cornerRadius: AppTheme.Radius.large, style: .continuous)
                        .fill(AppTheme.Colors.hover)
                }
            }
            .card()
            .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.large, style: .continuous))
        }
        .buttonStyle(PressableRowStyle())
        .disabled(!tile.hasDetails)
        .onHover { hovering in
            withAnimation(AppTheme.Motion.quick) { isHovered = hovering }
        }
        .animation(AppTheme.Motion.quick, value: tile)
        .help(tile.hasDetails ? "\(tile.caption) · Click to review" : tile.caption)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(tile.hasDetails ? .isButton : [])
        .accessibilityIdentifier("smartScanTile.\(tile.id)")
    }

    private var isResult: Bool {
        tile.state != .waiting && tile.state != .scanning
    }

    /// Top right: working, ticked, partly ticked, locked, or a way in.
    @ViewBuilder
    private var mark: some View {
        switch tile.state {
        case .scanning:
            Spinner(size: 13, color: moduleStyle.tint)
        case .locked:
            Image(systemName: "lock.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(AppTheme.Colors.textSecondary)
        case .found:
            Image(systemName: tile.selection == .on ? "checkmark.circle.fill" : tile.selection == .mixed ? "minus.circle.fill" : "circle")
                .font(.system(size: 18, weight: .semibold))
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
            parts.append(tile.selection == .on ? "Selected" : tile.selection == .mixed ? "Partly selected" : "Not selected")
        } else if tile.state == .locked {
            parts.append("Locked")
        } else if tile.state == .scanning {
            parts.append("Scanning")
        }
        return parts.joined(separator: ", ")
    }
}
