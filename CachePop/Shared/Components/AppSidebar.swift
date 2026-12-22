import SwiftUI

/// Feature navigation, with live scan status and a persistent disk summary.
struct AppSidebar: View {
    @Bindable var model: AppModel
    /// The selection highlight is one shape that slides from row to row.
    @Namespace private var selection

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SidebarBrand()
                .padding(.horizontal, 10)
                .padding(.top, 2)
                .padding(.bottom, 14)

            // The window's smallest size fits every row. Should the rows still not fit, they
            // scroll, and Settings and the disk stay in view: a sidebar taller than the window
            // would push the bottom of every page out of it too.
            ScrollView {
                sections
                    .padding(.bottom, AppTheme.Spacing.m)
            }
            .scrollBounceBehavior(.basedOnSize)

            SidebarFooter(
                disk: model.disk,
                isLow: model.isLowOnSpace,
                isSettingsSelected: model.section == .settings,
                onOpenDiskUsage: { withAnimation(AppTheme.Motion.standard) { model.section = .diskUsage } },
                onOpenSettings: { withAnimation(AppTheme.Motion.standard) { model.section = .settings } }
            )
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(AppTheme.Colors.separator)
                .frame(width: 1)
                .ignoresSafeArea()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("appSidebar")
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(.smartScan)

            SidebarGroupLabel("Free up space")
                .padding(.top, 14)
            VStack(spacing: 2) {
                row(.cleanUp)
                row(.largeFiles)
                row(.duplicates)
                row(.organize)
                row(.photos)
                row(.diskUsage)
            }

            SidebarGroupLabel("Apps & startup")
                .padding(.top, 14)
            VStack(spacing: 2) {
                row(.apps)
                row(.loginItems)
            }

            SidebarGroupLabel("System")
                .padding(.top, 14)
            VStack(spacing: 2) {
                row(.maintenance)
                row(.systemMonitor)
            }
        }
    }

    // The shortcuts live in the View menu (AppCommands), so they work from anywhere.
    private func row(_ section: AppSection) -> some View {
        SidebarSectionRow(model: model, section: section, selection: selection)
    }
}

/// One section's row. It reads its own status, so a live change in one section (a monitor
/// reading, a folder measured, app sizes landing) redraws that row only,
/// not the whole sidebar.
private struct SidebarSectionRow: View {
    let model: AppModel
    let section: AppSection
    let selection: Namespace.ID

    var body: some View {
        SidebarRow(
            section: section,
            status: model.sidebarStatus(for: section),
            isSelected: (model.section ?? .home) == section,
            selection: selection
        ) {
            withAnimation(AppTheme.Motion.standard) { model.section = section }
        }
    }
}

// MARK: - Brand

private struct SidebarBrand: View {
    var body: some View {
        HStack(spacing: 9) {
            BrandMark(height: 22)
                .frame(width: 30, height: 30)
                .card(radius: 9)
            Text("CachePop")
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .tracking(-0.3)
        }
    }
}

private struct SidebarGroupLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.7)
            .foregroundStyle(AppTheme.Colors.textTertiary)
            .padding(.horizontal, 10)
            .padding(.bottom, 5)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Rows

/// What a sidebar row says about its section right now.
struct SidebarStatus: Equatable {
    var subtitle: String
    /// A short figure worth acting on, e.g. "8.07 GB".
    var badge: String?
    var isBusy = false
}

private struct SidebarRow: View {
    let section: AppSection
    let status: SidebarStatus
    let isSelected: Bool
    let selection: Namespace.ID
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                // Each section wears its own colour, the same one its page uses.
                IconTile(symbolName: section.tileSymbolName, size: 24, style: section.style)

                Text(section.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                    .lineLimit(1)
                    .layoutPriority(1)

                Spacer(minLength: 4)

                // One trailing slot, so an empty spinner or badge adds no gap of its own.
                HStack(spacing: 0) {
                    // The spinner comes and goes at once. Faded, a job that finished in the
                    // same instant it started left its spinner behind.
                    ZStack {
                        if status.isBusy {
                            Spinner(size: 11)
                                .padding(.trailing, 4)
                        }
                    }
                    .transaction { $0.animation = nil }

                    if !status.isBusy, let badge = status.badge {
                        Text(badge)
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(AppTheme.Colors.tile))
                            .transition(.scale(scale: 0.8).combined(with: .opacity))
                    }
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .background { background }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PressableRowStyle())
        .onHover { hovering in
            withAnimation(AppTheme.Motion.quick) { isHovered = hovering }
        }
        // Not the whole status: its subtitle isn't drawn, and System Monitor's changes every second.
        .animation(AppTheme.Motion.standard, value: status.badge)
        .animation(AppTheme.Motion.standard, value: status.isBusy)
        .accessibilityLabel("\(section.title), \(status.subtitle)")
        .help(status.subtitle)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private var background: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        if isSelected {
            shape.fill(AppTheme.Colors.sidebarSelection)
                .matchedGeometryEffect(id: "selection", in: selection)
        } else if isHovered {
            shape.fill(AppTheme.Colors.hover)
        }
    }
}

// MARK: - Footer

/// The sidebar's footer: Settings and the startup disk, each on its own card.
private struct SidebarFooter: View {
    let disk: DiskInfo
    let isLow: Bool
    let isSettingsSelected: Bool
    let onOpenDiskUsage: () -> Void
    let onOpenSettings: () -> Void

    private static let radius: CGFloat = 12

    var body: some View {
        VStack(spacing: 6) {
            settingsCard
            diskCard
        }
    }

    /// Opens Settings in the detail area.
    private var settingsCard: some View {
        FooterButton(help: "Open Settings", action: onOpenSettings) { _ in
            HStack(spacing: 9) {
                IconTile(symbolName: "gearshape.fill", size: 24, style: AppTheme.Modules.settings)
                Text("Settings")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(AppTheme.Colors.textPrimary)
                Spacer(minLength: 4)
                KeyCap(text: "⌘ ,")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        // Open: its card gives way to the same highlight as a selected row above.
        .background(RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
            .fill(isSettingsSelected ? AppTheme.Colors.sidebarSelection : AppTheme.Colors.card))
        .accessibilityAddTraits(isSettingsSelected ? .isSelected : [])
    }

    /// The startup disk's free space. Opens Disk Usage.
    private var diskCard: some View {
        FooterButton(help: "See what's using space") {
            onOpenDiskUsage()
        } label: { isHovered in
            DiskSummary(disk: disk, isLow: isLow, showsChevron: isHovered)
                .padding(10)
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .card(radius: Self.radius)
    }
}

/// A full-width button inside the footer card, with a hover wash.
private struct FooterButton<Label: View>: View {
    let help: String
    let action: () -> Void
    @ViewBuilder let label: (Bool) -> Label

    var body: some View {
        Button(action: action) {
            FooterRowLabel(content: label)
        }
        .buttonStyle(PressableRowStyle())
        .help(help)
    }
}

/// Tracks the pointer and draws the hover wash behind a footer row.
private struct FooterRowLabel<Content: View>: View {
    let content: (Bool) -> Content
    @State private var isHovered = false

    init(@ViewBuilder content: @escaping (Bool) -> Content) {
        self.content = content
    }

    var body: some View {
        content(isHovered)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isHovered ? AppTheme.Colors.hover : .clear)
            .contentShape(Rectangle())
            .onHover { hovering in
                withAnimation(AppTheme.Motion.quick) { isHovered = hovering }
            }
    }
}

/// A small keyboard shortcut, drawn like a key.
private struct KeyCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium, design: .rounded))
            .foregroundStyle(AppTheme.Colors.textTertiary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(AppTheme.Colors.separator, lineWidth: 1)
            )
    }
}

// MARK: - Disk

/// Free space on the startup disk: name, free space, how full it is, and used of total.
struct DiskSummary: View {
    let disk: DiskInfo
    var isLow = false
    var showsChevron = false

    private var hasReading: Bool { disk.totalBytes > 0 }
    private var warn: Bool { isLow || disk.isLow }
    private var percent: Int { Int((disk.usedFraction * 100).rounded()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                IconTile(symbolName: "internaldrive", size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(disk.volumeName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(hasReading ? "\(ByteSize.string(disk.availableBytes)) free" : "Reading…")
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .monospacedDigit()
                        .steadyFigure()
                        .lineLimit(1)
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                    .opacity(showsChevron ? 1 : 0)
            }

            UsageBar(fraction: hasReading ? disk.usedFraction : 0, color: warn ? AppTheme.Status.warning : AppTheme.Modules.smartScan.tint)

            HStack(spacing: 4) {
                Text(hasReading ? "\(ByteSize.string(disk.usedBytes)) of \(ByteSize.string(disk.totalBytes)) used" : " ")
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                if hasReading {
                    Text(warn ? "\(percent)% · low" : "\(percent)%")
                        .fontWeight(.semibold)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                }
            }
            .font(.system(size: 10.5))
            .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hasReading
            ? "\(disk.volumeName), \(ByteSize.string(disk.availableBytes)) free of \(ByteSize.string(disk.totalBytes)), \(percent) percent used"
            : "\(disk.volumeName), reading")
    }
}

/// A slim rounded bar: a soft track and a solid fill.
struct UsageBar: View {
    let fraction: Double
    let color: Color
    /// For a reading that's new every second, which steps to each value. Gliding there moved
    /// every bar on every frame, all the time: on the CPU page, 17% of a core.
    var isLive = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(AppTheme.Colors.track)
                Capsule()
                    .fill(color)
                    .frame(width: fraction > 0 ? max(proxy.size.width * fraction, 6) : 0)
            }
        }
        .frame(height: 6)
        .animation(isLive ? nil : .easeOut(duration: 0.6), value: fraction)
    }
}

/// The disk summary in the menu bar panel.
struct MenuBarDiskSummary: View {
    let disk: DiskInfo
    var isLow = false

    var body: some View {
        DiskSummary(disk: disk, isLow: isLow)
            .padding(10)
    }
}

// MARK: - Status

extension AppModel {
    func sidebarStatus(for section: AppSection) -> SidebarStatus {
        switch section {
        case .smartScan:
            switch smartScan.phase {
            case .idle:
                return SidebarStatus(subtitle: "A quick scan of app caches")
            case .scanning:
                return SidebarStatus(subtitle: "Scanning…", isBusy: true)
            case .results:
                let safe = smartScan.safeToCleanBytes
                return SidebarStatus(subtitle: safe > 0 ? "\(ByteSize.string(safe)) safe to clean" : "Scan complete")
            case .cleaning:
                return SidebarStatus(subtitle: "Cleaning…", isBusy: true)
            case .done:
                return SidebarStatus(subtitle: "Freed \(ByteSize.string(smartScan.freedBytes))")
            }

        case .maintenance:
            return SidebarStatus(subtitle: maintenance.isBusy ? "Running…" : "Fixes for when something misbehaves",
                                 isBusy: maintenance.isBusy)

        case .cleanUp:
            // Only Clean Up's own scan: Smart Scan's quick scan shows on Smart Scan's row.
            switch cleanUp.ownPhase {
            case .start:
                return SidebarStatus(subtitle: "Caches & developer junk")
            case .scanning:
                return SidebarStatus(subtitle: "Scanning…", isBusy: true)
            case .review:
                let found = cleanUp.result.reclaimableBytes
                return SidebarStatus(subtitle: found > 0 ? "To review" : "Nothing to clean",
                                     badge: found > 0 ? ByteSize.string(found) : nil)
            case .cleaning:
                return SidebarStatus(subtitle: "Cleaning…", isBusy: true)
            case .done:
                let freed = cleanUp.report.map { $0.measuredFreedBytes ?? $0.estimatedFreedBytes } ?? 0
                return SidebarStatus(subtitle: "Freed \(ByteSize.string(freed))")
            }

        case .largeFiles:
            switch largeFiles.phase {
            case .start:
                return SidebarStatus(subtitle: "Files over \(largeFiles.thresholdDescription)")
            case .scanning:
                return SidebarStatus(subtitle: "Scanning…", isBusy: true)
            case .results:
                let total = largeFiles.reviewBytes
                return SidebarStatus(subtitle: total > 0 ? "To review" : "Nothing large found",
                                     badge: total > 0 ? ByteSize.string(total) : nil)
            }

        case .duplicates:
            switch duplicates.phase {
            case .start:
                return SidebarStatus(subtitle: "Identical and likely copies")
            case .scanning:
                return SidebarStatus(subtitle: "Scanning…", isBusy: true)
            case .results:
                let total = duplicates.reviewBytes
                return SidebarStatus(subtitle: total > 0 ? "To review" : "No duplicates found",
                                     badge: total > 0 ? ByteSize.string(total) : nil)
            }

        case .organize:
            switch organize.phase {
            case .start:
                return SidebarStatus(subtitle: "Sort a folder by kind")
            case .scanning:
                return SidebarStatus(subtitle: "Looking…", isBusy: true)
            case .preview:
                let count = organize.plan?.moves.count ?? 0
                return SidebarStatus(subtitle: count > 0 ? "To sort" : "Nothing to sort", badge: count > 0 ? "\(count)" : nil)
            case .moving:
                return SidebarStatus(subtitle: "Sorting…", isBusy: true)
            case .done:
                return SidebarStatus(subtitle: "Sorted", badge: organize.lastSort.map { "\($0.moved.count)" })
            }

        case .photos:
            switch photos.phase {
            case .start:
                return SidebarStatus(subtitle: "Similar & blurry shots")
            case .scanning:
                return SidebarStatus(subtitle: "Checking photos…", isBusy: true)
            case .results:
                let count = photos.result.reviewCount
                return SidebarStatus(subtitle: count > 0 ? "\(count) to review" : "Nothing to review")
            }

        case .systemMonitor:
            return SidebarStatus(subtitle: monitor.sidebarSummary ?? "CPU, memory & heat",
                                 badge: monitor.isHot ? monitor.thermalTitle : nil)

        case .diskUsage:
            switch diskUsage.phase {
            case .start:
                return SidebarStatus(subtitle: "What's taking up space")
            case .measuring:
                return SidebarStatus(subtitle: "Measuring…", isBusy: true)
            case .ready:
                let largest = diskUsage.overviewEntries.max { ($0.bytes ?? 0) < ($1.bytes ?? 0) }
                return SidebarStatus(subtitle: largest.map { "Largest: \($0.name)" } ?? "Measured")
            }

        case .apps:
            if apps.isScanning && !apps.hasScanned {
                return SidebarStatus(subtitle: "Measuring apps…", isBusy: true)
            }
            guard apps.hasScanned else { return SidebarStatus(subtitle: "Uninstall completely") }
            return SidebarStatus(subtitle: "\(apps.applications.count) apps · \(ByteSize.string(apps.totalSizeBytes))")

        case .loginItems:
            if loginItems.isScanning && !loginItems.hasScanned {
                return SidebarStatus(subtitle: "Checking…", isBusy: true)
            }
            guard loginItems.hasScanned else { return SidebarStatus(subtitle: "What starts at login") }
            let count = loginItems.onCount
            return SidebarStatus(subtitle: count == 0 ? "Nothing extra" : "\(count) \(count == 1 ? "item" : "items") start on their own")

        case .settings:
            return SidebarStatus(subtitle: "")
        }
    }
}
