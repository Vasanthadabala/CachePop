import SwiftUI

/// What's taking up space: the whole disk at a glance, then any folder, one level at a time.
/// Read-only — it points to the section that can help instead of deleting anything itself.
struct DiskUsageView: View {
    let model: DiskUsageViewModel
    let disk: DiskInfo
    let onOpenSection: (AppSection) -> Void

    var body: some View {
        ZStack {
            switch model.phase {
            case .start:
                FeatureIntroScreen(
                    points: [
                        FeatureIntroPoint(symbolName: "chart.bar.xaxis", title: "Whole disk", subtitle: "Apps, your files, and macOS at a glance."),
                        FeatureIntroPoint(symbolName: "folder.fill", title: "Folder by folder", subtitle: "Open any folder to see its biggest items."),
                        FeatureIntroPoint(symbolName: "arrow.turn.down.right", title: "Where to go next", subtitle: "Links to the section that can free that space."),
                        FeatureIntroPoint(symbolName: "lock.fill", title: "Read-only", subtitle: "Measuring never moves or deletes anything.")
                    ],
                    pointsTitle: "How it works"
                ) {
                    let used = ByteSize.parts(disk.usedBytes)
                    FeatureIntroHeader(
                        section: .diskUsage,
                        caption: disk.volumeName,
                        title: disk.totalBytes > 0 ? used.number : "—",
                        unit: disk.totalBytes > 0 ? "\(used.unit) used" : nil,
                        detail: disk.totalBytes > 0
                            ? "Explore what’s using your \(ByteSize.string(disk.totalBytes)) of storage, folder by folder."
                            : "Explore disk usage, folder by folder.",
                        disk: disk
                    ) {
                        Button(action: model.start) {
                            Label("Measure My Disk", systemImage: "magnifyingglass")
                        }
                        .buttonStyle(CapsuleButtonStyle())
                        .keyboardShortcut(.defaultAction)
                    }
                }
            case .measuring, .ready:
                DiskUsageBrowser(model: model, disk: disk, onOpenSection: onOpenSection)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(AppTheme.Motion.quick, value: model.phase)
    }
}

private struct DiskUsageBrowser: View {
    let model: DiskUsageViewModel
    let disk: DiskInfo
    let onOpenSection: (AppSection) -> Void

    var body: some View {
        // Sorted by the model when the listing changes; read once here.
        let entries = model.currentEntries
        let rows = entries.filter { ($0.bytes ?? .max) >= DiskUsagePolicy.minimumRowBytes }
        let smallEntries = entries.filter { ($0.bytes ?? .max) < DiskUsagePolicy.minimumRowBytes }
        let largestBytes = entries.compactMap(\.bytes).max() ?? 0

        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.m) {
                if model.path.isEmpty {
                    DiskOverviewCard(model: model, disk: disk)
                } else {
                    FolderHeaderCard(model: model, totalBytes: entries.compactMap(\.bytes).reduce(0, +))
                }

                if model.hasUnreadableParts && !PermissionsManager.shared.hasFullDiskAccess {
                    PermissionPromptView(reason: "Some folders are private to macOS, so their sizes may show lower than they are.", showsDetails: false)
                }

                // Lazy: a folder can hold thousands of items, and each row loads a Finder icon.
                LazyVStack(spacing: 0) {
                    CardHeader(model.path.isEmpty ? "Largest folders" : "Inside \(model.path.last?.lastPathComponent ?? "")",
                               symbolName: "folder.fill", style: AppSection.diskUsage.style) {
                        if !model.isMeasuringCurrent {
                            Text("\(entries.count) \(entries.count == 1 ? "item" : "items") · largest first")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(AppTheme.Colors.textSecondary)
                        }
                    }
                    RowDivider(leadingInset: 0)

                    // Not while it's still being listed.
                    if entries.isEmpty && !model.isMeasuringCurrent {
                        Text("This folder is empty, or CachePop can't look inside it.")
                            .font(AppTheme.Typography.callout)
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(AppTheme.Spacing.m)
                    }

                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { RowDivider(leadingInset: 44) }
                        UsageRow(
                            entry: entry,
                            share: largestBytes > 0 ? Double(entry.bytes ?? 0) / Double(largestBytes) : 0,
                            caption: model.path.isEmpty ? place(of: entry, among: rows) : nil,
                            hint: hint(for: entry.url),
                            onOpen: { model.open(entry) },
                            onOpenSection: onOpenSection
                        )
                    }

                    if !smallEntries.isEmpty && !model.isMeasuringCurrent {
                        RowDivider(leadingInset: 44)
                        HStack(spacing: AppTheme.Spacing.s) {
                            IconTile(symbolName: "ellipsis", size: AppTheme.Layout.rowIcon)
                            Text("\(smallEntries.count) smaller \(smallEntries.count == 1 ? "item" : "items")")
                                .font(AppTheme.Typography.body)
                                .foregroundStyle(AppTheme.Colors.textSecondary)
                            Spacer()
                            SizeText(bytes: smallEntries.compactMap(\.bytes).reduce(0, +))
                        }
                        .padding(.horizontal, AppTheme.Spacing.m)
                        .padding(.vertical, 7)
                    }
                }
                .card()
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, AppTheme.Spacing.xl)
            .padding(.top, AppTheme.Layout.pageTop)
            .padding(.bottom, AppTheme.Spacing.m)
        }
    }

    /// Where a folder is, when its name doesn't already say: not "~/Movies" beside "Movies",
    /// but both places when two folders share a name.
    private func place(of entry: UsageEntry, among rows: [UsageEntry]) -> String? {
        let path = abbreviate(entry.url.path, home: model.home)
        let isAlone = !rows.contains { $0.id != entry.id && $0.name == entry.name }
        return isAlone && path == "~/\(entry.name)" ? nil : path
    }

    /// Which section can do something about this folder.
    private func hint(for url: URL) -> (title: String, section: AppSection)? {
        if url == model.applications { return ("Applications", .apps) }
        let relative = abbreviate(url.path, home: model.home)
        guard relative.hasPrefix("~/") else { return nil }
        let path = String(relative.dropFirst(2))
        let cleanUp = ["Library/Caches", "Library/Developer", "Library/Logs", "Library/Android", ".npm", ".gradle",
                       ".cache", ".Trash", ".android", ".cocoapods", ".cargo", ".m2", ".pub-cache", ".bun",
                       "Library/Application Support/MobileSync", "Library/iTunes"]
        if cleanUp.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return ("Clean Up", .cleanUp) }
        let largeFiles = ["Downloads", "Movies", "Documents", "Desktop", "Music", "Pictures"]
        if largeFiles.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return ("Large Files", .largeFiles) }
        if path == "Library" { return ("Clean Up", .cleanUp) }
        return nil
    }
}

// MARK: - Overview

private struct DiskOverviewCard: View {
    let model: DiskUsageViewModel
    let disk: DiskInfo

    private var parts: [(title: String, bytes: Int64, color: Color)] {
        let breakdown = DiskBreakdown(disk: disk, applicationsBytes: model.applicationsBytes, homeBytes: model.homeBytes)
        return [
            ("Applications", breakdown.applications, AppTheme.Palette.blue.solid),
            ("Home folder", breakdown.home, AppTheme.Palette.red.solid),
            ("macOS & other", breakdown.other, AppTheme.Palette.orange.solid),
            ("Free", breakdown.free, AppTheme.Palette.green.solid)
        ]
    }

    var body: some View {
        let used = ByteSize.parts(disk.usedBytes)
        TapeHeader(
            caption: disk.volumeName,
            value: used.number,
            unit: "\(used.unit) used",
            detail: "of \(ByteSize.string(disk.totalBytes)) · \(ByteSize.string(disk.availableBytes)) free"
        ) {
            if model.isMeasuringCurrent {
                Spinner(size: 16, lineWidth: 2, color: AppSection.diskUsage.style.tint)
            } else {
                Button {
                    model.rescan()
                } label: {
                    Label("Measure Again", systemImage: "arrow.clockwise")
                }
            }
        } visual: {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.s) {
                // The bar and legend of every other page, all of it solid: nothing here is ticked.
                let segments = parts.map {
                    BreakdownSegment(id: $0.title, title: $0.title, color: $0.color, total: $0.bytes, selected: $0.bytes)
                }
                BreakdownBar(segments: segments)
                    .animation(AppTheme.Motion.standard, value: model.homeBytes)
                FlowLayout(spacing: AppTheme.Spacing.m, lineSpacing: AppTheme.Spacing.xs) {
                    ForEach(segments) { LegendItem(segment: $0) }
                }
            }
        }
    }
}

private struct FolderHeaderCard: View {
    let model: DiskUsageViewModel
    let totalBytes: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.s) {
            HStack(spacing: 4) {
                crumb("Disk") { model.goBack(to: nil) }
                ForEach(Array(model.path.enumerated()), id: \.offset) { index, url in
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                    if index == model.path.count - 1 {
                        Text(url.lastPathComponent)
                            .font(AppTheme.Typography.callout.weight(.semibold))
                            .lineLimit(1)
                    } else {
                        crumb(url.lastPathComponent) { model.goBack(to: index) }
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    let total = ByteSize.parts(totalBytes)
                    PageFigure(value: total.number, unit: total.unit)
                    Text(abbreviate(model.path.last?.path ?? "", home: model.home))
                        .font(AppTheme.Typography.callout)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if model.isMeasuringCurrent {
                    Spinner(size: 16, lineWidth: 2, color: AppSection.diskUsage.style.tint)
                } else {
                    Button {
                        model.remeasureCurrent()
                    } label: {
                        Label("Measure Again", systemImage: "arrow.clockwise")
                    }
                }
                Button {
                    model.goBack(to: model.path.count >= 2 ? model.path.count - 2 : nil)
                } label: {
                    Label("Back", systemImage: "chevron.left")
                }
                .keyboardShortcut("[", modifiers: .command)
                if let folder = model.path.last {
                    Button {
                        NSWorkspace.shared.revealInFinder(folder.path)
                    } label: {
                        Label("Show in Finder", systemImage: "arrow.up.forward.square")
                    }
                }
            }
            .secondaryAction()
        }
        .padding(AppTheme.Spacing.xl)
        .background(SummarySurface())
    }

    private func crumb(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(AppTheme.Typography.callout)
                .foregroundStyle(AppSection.diskUsage.style.tint)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Row

private struct UsageRow: View {
    let entry: UsageEntry
    let share: Double
    let caption: String?
    let hint: (title: String, section: AppSection)?
    let onOpen: () -> Void
    let onOpenSection: (AppSection) -> Void

    /// A click opens the folder. The second click of a double-click lands on the folder just
    /// opened, and would open whichever row is under the pointer there, so it's ignored.
    private func openOnFirstClick() {
        guard (NSApp.currentEvent?.clickCount ?? 1) <= 1 else { return }
        onOpen()
    }

    var body: some View {
        HStack(spacing: AppTheme.Spacing.s) {
            FinderIcon(path: entry.url.path, size: AppTheme.Layout.rowIcon)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    Text(entry.name)
                        .font(AppTheme.Typography.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let caption {
                        Text(caption)
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.Colors.textTertiary)
                            .lineLimit(1)
                    }
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(AppTheme.Colors.track)
                        Capsule()
                            .fill(AppTheme.Modules.diskUsage.control)
                            .frame(width: share > 0 ? max(proxy.size.width * share, 3) : 0)
                    }
                }
                .frame(height: 5)
                .frame(maxWidth: 320)
                .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: openOnFirstClick)

            Spacer(minLength: AppTheme.Spacing.s)

            if let hint {
                Button {
                    onOpenSection(hint.section)
                } label: {
                    Label(hint.title, systemImage: "arrow.turn.down.right")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .buttonStyle(HintPillStyle())
                .help("Open \(hint.title)")
            }

            if let bytes = entry.bytes {
                SizeText(bytes: bytes, emphasized: true)
            } else {
                Spinner(size: 13, color: AppSection.diskUsage.style.tint)
            }

            RevealButton(path: entry.url.path)

            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppTheme.Colors.textTertiary)
                .opacity(entry.isDirectory ? 1 : 0)
                .frame(width: 12)
        }
        .padding(.horizontal, AppTheme.Spacing.m)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(perform: openOnFirstClick)
        .hoverHighlight()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(entry.isDirectory ? .isButton : [])
        .accessibilityAction { onOpen() }
        .focusable(entry.isDirectory)
        .onKeyPress(.return) {
            guard entry.isDirectory else { return .ignored }
            onOpen()
            return .handled
        }
        .onKeyPress(.space) {
            guard entry.isDirectory else { return .ignored }
            onOpen()
            return .handled
        }
    }
}

/// "Go to the section that can free this" on a folder row: grey like the other row details,
/// accent while the pointer is over it, so a long list doesn't fill up with blue.
private struct HintPillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HintPill(label: configuration.label, isPressed: configuration.isPressed)
    }

    private struct HintPill<Label: View>: View {
        let label: Label
        let isPressed: Bool
        @State private var isHovered = false

        var body: some View {
            label
                .foregroundStyle(isHovered ? AppSection.diskUsage.style.tint : AppTheme.Colors.textSecondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(isHovered ? AppSection.diskUsage.style.wash : AppTheme.Colors.tile))
                .opacity(isPressed ? 0.7 : 1)
                .contentShape(Capsule())
                .onHover { hovering in
                    withAnimation(AppTheme.Motion.quick) { isHovered = hovering }
                }
        }
    }
}
