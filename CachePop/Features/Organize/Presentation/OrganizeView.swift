import AppKit
import SwiftUI

/// Organize: pick a folder, see where each loose file would go, sort, and undo.
struct OrganizeView: View {
    @Bindable var model: OrganizeViewModel

    var body: some View {
        ZStack {
            switch model.phase {
            case .start:
                FeatureIntroScreen(points: points, pointsTitle: "How it sorts") {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.m) {
                        FeatureIntroHeader(
                            section: .organize,
                            title: "Organize a folder",
                            detail: "Sort a folder's loose files by kind. You see where each one goes first."
                        ) {
                            FlowLayout(spacing: AppTheme.Spacing.m, lineSpacing: AppTheme.Spacing.s) {
                                Button(action: model.lookAtFiles) {
                                    Label("Look at Files", systemImage: "magnifyingglass")
                                }
                                .buttonStyle(CapsuleButtonStyle())
                                .keyboardShortcut(.defaultAction)
                                .disabled(model.isUndoing)

                                FolderPicker(model: model)
                            }
                        }
                        OrganizeBanners(model: model)
                        CategoryFolderStrip()
                    }
                }
            case .scanning:
                ProgressPanel(title: "Looking at the files in \(model.folder.lastPathComponent)…", onCancel: model.startOver)
            case .preview:
                OrganizePreview(model: model)
            case .moving:
                let total = max(model.plan?.moves.count ?? 1, 1)
                ProgressPanel(title: "Sorting files…", detail: "\(model.movedCount) of \(total)",
                              progress: Double(model.movedCount) / Double(total))
            case .done:
                OrganizeDone(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(AppTheme.Motion.quick, value: model.phase)
    }

    private var points: [FeatureIntroPoint] {
        [
            FeatureIntroPoint(symbolName: "doc.fill", title: "Loose files only",
                              subtitle: "Subfolders, apps and other kinds of file stay put."),
            FeatureIntroPoint(symbolName: "arrow.right.doc.on.clipboard", title: "Nothing is deleted",
                              subtitle: "Files are only moved, never replaced."),
            FeatureIntroPoint(symbolName: "arrow.uturn.backward.circle.fill", title: "Undo",
                              subtitle: "Put every file back where it was.")
        ]
    }
}

extension FileCategory {
    var artwork: PromoArtwork {
        switch self {
        case .images: .folderImages
        case .videos: .folderVideos
        case .audio: .folderAudio
        case .documents: .folderDocuments
        case .installers: .folderInstallers
        case .archives: .folderArchives
        }
    }

    /// The folder palette from the promo, also used in the preview's breakdown.
    var hue: Hue {
        let hex: UInt = switch self {
        case .images: 0x0AABA1
        case .videos: 0x173EF3
        case .audio: 0xFF571C
        case .documents: 0x2676DC
        case .installers: 0x6F55BB
        case .archives: 0x188557
        }
        return Hue(NSColor(hex: hex, alpha: 1))
    }
}

/// The six destinations shown in the promo, also used in the preview and completion lists.
private struct CategoryFolderStrip: View {
    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.s) {
            Text("Six folders")
                .font(AppTheme.Typography.title2)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: AppTheme.Spacing.s) {
                ForEach(FileCategory.allCases) { category in
                    VStack(spacing: 2) {
                        PromoIcon(category.artwork, size: 96)
                        Text(category.folderName)
                            .font(AppTheme.Typography.headline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(AppTheme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

private func files(_ count: Int) -> String { "\(count) \(count == 1 ? "file" : "files")" }

private struct FolderPicker: View {
    let model: OrganizeViewModel

    var body: some View {
        Menu {
            ForEach(model.quickFolders, id: \.self) { folder in
                Button(folder.lastPathComponent) { model.use(folder) }
            }
            Divider()
            Button("Choose Folder…", action: model.chooseFolder)
        } label: {
            Label(model.folder.lastPathComponent, systemImage: "folder")
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .neutralMenu(isLarge: true)
        .frame(maxWidth: 200, alignment: .leading)
        .accessibilityLabel("Folder to sort, \(model.folder.lastPathComponent)")
        .help(abbreviate(model.folder.path, home: model.home))
    }
}

/// The last message, and the last sort's Undo.
private struct OrganizeBanners: View {
    let model: OrganizeViewModel

    var body: some View {
        if let message = model.message {
            NoticeBanner(text: message, tone: model.messageIsWarning ? .warning : .success,
                         onDismiss: { model.message = nil })
        }
        if let last = model.lastSort {
            NoticeBanner(text: "Sorted \(files(last.moved.count)) in \(last.folder.lastPathComponent).", tone: .info,
                         actionTitle: model.isUndoing ? nil : "Undo", action: model.undo)
        }
    }
}

// MARK: - Preview

private struct OrganizePreview: View {
    @Bindable var model: OrganizeViewModel

    var body: some View {
        let plan = model.plan ?? OrganizePlan(folder: model.folder)
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.m) {
                    summary(plan)

                    if let message = model.message {
                        NoticeBanner(text: message, tone: model.messageIsWarning ? .warning : .success,
                                     onDismiss: { model.message = nil })
                    }
                    if let stays = staysNote(plan) {
                        InlineNote(text: stays)
                    }

                    if plan.isEmpty {
                        EmptyStateView(symbolName: "checkmark.circle", title: "Nothing to sort",
                                       message: "No loose images, videos, audio, documents, installers or archives here.")
                            .frame(height: 170)
                            .card()
                    } else {
                        LazyVStack(spacing: AppTheme.Spacing.m) {
                            ForEach(plan.categories) { category in
                                CategoryCard(model: model, category: category, moves: plan.moves(in: category))
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, AppTheme.Spacing.xl)
                .padding(.top, AppTheme.Layout.pageTop)
                .clearsActionBar()
            }

            FloatingActionBar(
                summary: plan.isEmpty ? "Nothing to sort" : "\(files(plan.moves.count)) · \(ByteSize.string(plan.totalBytes))",
                detail: "Moved into folders inside \(plan.folder.lastPathComponent). Nothing is deleted."
            ) {
                Button("Sort Files", action: model.sort)
                    .primaryAction()
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan.isEmpty)
            }
        }
    }

    private func summary(_ plan: OrganizePlan) -> some View {
        TapeHeader(
            caption: "To sort",
            value: "\(plan.moves.count)",
            unit: plan.moves.count == 1 ? "file" : "files",
            detail: "into \(plan.categories.count) \(plan.categories.count == 1 ? "folder" : "folders") · \(abbreviate(plan.folder.path, home: model.home))"
        ) {
            Button {
                model.startOver()
            } label: {
                Label("Start Over", systemImage: "arrow.counterclockwise")
            }
            .primaryAction()
        } visual: {
            if plan.totalBytes > 0 {
                let segments = plan.categories.map { category in
                    let bytes = plan.moves(in: category).reduce(Int64(0)) { $0 + $1.size }
                    return BreakdownSegment(id: category.rawValue, title: category.folderName, color: category.hue.solid,
                                            total: bytes, selected: bytes)
                }
                VStack(alignment: .leading, spacing: AppTheme.Spacing.s) {
                    BreakdownBar(segments: segments, unselectedColor: AppSection.organize.style.tint.opacity(0.18))
                    FlowLayout(spacing: AppTheme.Spacing.m, lineSpacing: AppTheme.Spacing.xs) {
                        ForEach(segments) { LegendItem(segment: $0) }
                    }
                }
            }
        }
    }

    private func staysNote(_ plan: OrganizePlan) -> String? {
        var parts: [String] = []
        if plan.leftInPlace > 0 { parts.append("\(files(plan.leftInPlace)) of other kinds") }
        if plan.subfolderCount > 0 { parts.append("\(plan.subfolderCount) \(plan.subfolderCount == 1 ? "folder" : "folders")") }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " and ") + " stay where they are."
    }
}

/// One category folder and the files going into it: the first few, or all of them.
private struct CategoryCard: View {
    let model: OrganizeViewModel
    let category: FileCategory
    let moves: [PlannedMove]

    var body: some View {
        let isExpanded = model.expanded.contains(category)
        let shown = isExpanded ? moves : Array(moves.prefix(OrganizeViewModel.collapsedRowCount))
        VStack(spacing: 0) {
            CardHeader(category.folderName, artwork: category.artwork) {
                HStack(spacing: AppTheme.Spacing.s) {
                    Pill(text: files(moves.count))
                    SizeText(bytes: moves.reduce(0) { $0 + $1.size }, emphasized: true)
                }
            }
            RowDivider(leadingInset: 0)
            // Lazy: Show All can list thousands, and building every row at once froze the window
            // for seconds.
            LazyVStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, move in
                    if index > 0 { RowDivider(leadingInset: 56) }
                    HStack(spacing: AppTheme.Spacing.s) {
                        FinderIcon(path: move.source.path, size: 28)
                        Text(move.name)
                            .font(AppTheme.Typography.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(abbreviate(move.source.path, home: model.home))
                        Spacer(minLength: AppTheme.Spacing.s)
                        SizeText(bytes: move.size)
                        RevealButton(path: move.source.path)
                    }
                    .padding(.horizontal, AppTheme.Spacing.m)
                    .padding(.vertical, 8)
                    .hoverHighlight()
                }
            }
            if moves.count > OrganizeViewModel.collapsedRowCount {
                RowDivider(leadingInset: 0)
                Button(isExpanded ? "Show Fewer" : "Show All \(moves.count)") { model.toggleExpanded(category) }
                    .buttonStyle(.plain)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
        }
        .card()
    }
}

// MARK: - Done

private struct OrganizeDone: View {
    let model: OrganizeViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.m) {
                if let last = model.lastSort {
                    TapeHeader(
                        caption: "Sorted",
                        value: "\(last.moved.count)",
                        unit: last.moved.count == 1 ? "file" : "files",
                        detail: "into \(last.categories.count) \(last.categories.count == 1 ? "folder" : "folders") · \(abbreviate(last.folder.path, home: model.home))"
                    ) {
                        Button {
                            model.startOver()
                        } label: {
                            Label("Sort Another", systemImage: "arrow.counterclockwise")
                        }
                    } visual: {
                        EmptyView()
                    } actions: {
                        HStack(spacing: AppTheme.Spacing.s) {
                            Button("Show in Finder", action: model.showFolder)
                                .primaryAction()
                            // The same height as the button beside it.
                            Button("Undo", action: model.undo)
                                .secondaryAction()
                                .disabled(model.isUndoing)
                        }
                    }
                } else {
                    EmptyStateView(symbolName: "folder", title: "Nothing was moved",
                                   message: "The files had moved or been renamed since they were looked at.") {
                        Button("Start Over", action: model.startOver)
                            .primaryAction()
                    }
                    .frame(height: 170)
                    .card()
                }

                if let message = model.message {
                    NoticeBanner(text: message, tone: model.messageIsWarning ? .warning : .success,
                                 onDismiss: { model.message = nil })
                }

                if let last = model.lastSort {
                    VStack(spacing: 0) {
                        ForEach(Array(last.categories.enumerated()), id: \.element) { index, category in
                            if index > 0 { RowDivider(leadingInset: 60) }
                            let folder = last.folder.appendingPathComponent(category.folderName, isDirectory: true)
                            HStack(spacing: AppTheme.Spacing.s) {
                                PromoIcon(category.artwork, size: 40)
                                Text(category.folderName)
                                    .font(AppTheme.Typography.headline)
                                Spacer(minLength: AppTheme.Spacing.s)
                                Pill(text: files(last.count(in: category)))
                                RevealButton(path: folder.path)
                            }
                            .padding(.horizontal, AppTheme.Spacing.m)
                            .padding(.vertical, 8)
                        }
                    }
                    .card()
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, AppTheme.Spacing.xl)
            .padding(.top, AppTheme.Layout.pageTop)
            .padding(.bottom, AppTheme.Spacing.xl)
        }
    }
}
