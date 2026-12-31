import QuickLook
import SwiftUI

/// The Large Files and Duplicates pages: the same page, showing what its model's `kind` finds.
struct LargeFilesView: View {
    @Bindable var model: LargeFilesViewModel

    var body: some View {
        ZStack {
            switch model.phase {
            case .start:
                FeatureIntroScreen(points: introPoints, pointsTitle: "What it looks for") {
                    FeatureIntroHeader(section: model.section, title: introTitle, detail: introDetail) {
                        FlowLayout(spacing: AppTheme.Spacing.m, lineSpacing: AppTheme.Spacing.s) {
                            Button(action: model.scan) {
                                Label(model.kind == .duplicates ? "Find Duplicates" : "Find Large Files", systemImage: "magnifyingglass")
                            }
                            .buttonStyle(CapsuleButtonStyle())
                            .keyboardShortcut(.defaultAction)

                            ScopePicker(model: model)
                        }
                    }
                }
            case .scanning:
                ProgressPanel(
                    title: model.kind == .duplicates ? "Looking for duplicate files…" : "Looking for large files…",
                    detail: model.currentPath.isEmpty ? nil : abbreviate(model.currentPath, home: model.home),
                    progress: model.scanProgress,
                    onCancel: model.cancelScan
                )
            case .results:
                LargeFilesResultsView(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(AppTheme.Motion.quick, value: model.phase)
    }

    private var introTitle: String { model.kind == .duplicates ? "Clear out extra copies" : "Review your largest files" }

    private var introDetail: String {
        model.kind == .duplicates
            ? "Find copies of your videos, photos, installers, PDFs and Word documents, then choose which go to the Trash."
            : "Find files over \(model.thresholdDescription), then choose which go to the Trash."
    }

    private var introPoints: [FeatureIntroPoint] {
        let shared = [
            FeatureIntroPoint(symbolName: "chevron.left.forwardslash.chevron.right", title: "Projects are skipped", subtitle: "Source folders and build output are left alone."),
            FeatureIntroPoint(symbolName: "photo.fill.on.rectangle.fill", title: "Libraries stay closed", subtitle: "Photos and Music libraries aren't opened.",
                              artwork: .protectedFolder)
        ]
        switch model.kind {
        case .largeFiles:
            return [
                FeatureIntroPoint(symbolName: "arrow.up.doc.fill", title: "Large files", subtitle: "Anything over \(model.thresholdDescription). Change it in Settings."),
                FeatureIntroPoint(symbolName: "line.3.horizontal.decrease.circle.fill", title: "Kind and age", subtitle: "Narrow the list to one kind, or to older files.")
            ] + shared
        case .duplicates:
            return [
                FeatureIntroPoint(symbolName: "doc.on.doc.fill", title: "Identical copies", subtitle: "The same file more than once, checked byte for byte."),
                FeatureIntroPoint(symbolName: "sparkle.magnifyingglass", title: "Likely copies", subtitle: "The same photo, video or document, saved again."),
                FeatureIntroPoint(symbolName: "checkmark.circle.fill", title: "One copy stays", subtitle: "The newest is kept unless you tick it."),
                FeatureIntroPoint(symbolName: "chevron.left.forwardslash.chevron.right", title: "Projects and libraries skipped", subtitle: "Source folders, Photos and Music are left alone.",
                                  artwork: .protectedFolder)
            ]
        }
    }
}

extension LargeFilesViewModel {
    /// The sidebar section this page is.
    var section: AppSection { kind == .duplicates ? .duplicates : .largeFiles }
}

private struct ScopePicker: View {
    let model: LargeFilesViewModel

    var body: some View {
        Menu {
            Button(model.defaultScopeTitle, action: model.useHomeFolders)
            Button("Choose Folder…", action: model.chooseFolder)
        } label: {
            Label(model.chosenFolder?.lastPathComponent ?? model.defaultScopeTitle, systemImage: "folder")
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .neutralMenu(isLarge: true)
        .frame(maxWidth: 200, alignment: .leading)
        .accessibilityLabel("Scan location, \(model.scopeName)")
        .help(model.scopeName)
    }
}

// MARK: - Results

private struct LargeFilesResultsView: View {
    @Bindable var model: LargeFilesViewModel

    private var total: Int64 { model.reviewBytes }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.m) {
                    summary

                    if let message = model.message {
                        messageBanner(message)
                    }
                    if model.result.unreadableCount > 0 {
                        NoticeBanner(text: "Some folders or files couldn't be read. Check their locations and permissions, then scan again.", tone: .warning)
                    }
                    if model.result.wasLimited {
                        NoticeBanner(text: "This scan reached its file limit. Choose a smaller folder to check the remaining files.", tone: .warning)
                    }
                    if let skipped = model.skippedFoldersNotice {
                        NoticeBanner(text: skipped, tone: .info)
                    }
                    if let external = model.externalFoldersNotice {
                        NoticeBanner(text: external, tone: .info)
                    }

                    if model.kind == .largeFiles && !model.result.largeFiles.isEmpty {
                        HStack(spacing: AppTheme.Spacing.xs) {
                            Spacer(minLength: AppTheme.Spacing.s)
                            filterMenus
                        }
                        .padding(.top, AppTheme.Spacing.xxs)
                    }

                    switch model.kind {
                    case .largeFiles: largeList
                    case .duplicates: duplicateList
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, AppTheme.Spacing.xl)
                .padding(.top, AppTheme.Layout.pageTop)
                .clearsActionBar()
            }
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.space) {
                model.togglePreview()
                return .handled
            }
            .quickLookPreview($model.previewURL, in: model.previewableURLs)

            FloatingActionBar(
                summary: model.selection.count == 0
                    ? "Nothing selected"
                    : "\(model.selection.count) \(model.selection.count == 1 ? "file" : "files") · \(ByteSize.string(model.selection.bytes))",
                detail: "Moved to the Trash. Nothing is deleted."
            ) {
                Button("Move to Trash…") { model.isConfirming = true }
                    .primaryAction()
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.selection.count == 0 || model.isMoving)
            }
        }
        .confirmationDialog(
            "Move \(model.selection.count) \(model.selection.count == 1 ? "file" : "files") to the Trash?",
            isPresented: $model.isConfirming
        ) {
            Button("Move to Trash", action: model.moveSelectedToTrash)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
    }

    private var confirmMessage: String {
        let size = ByteSize.string(model.selectedBytes)
        var text = "\(model.selectedBytesIsUpperBound ? "Up to \(size)" : size) will be freed once you empty the Trash. Until then you can put them back."
        let emptied = model.setsWithEveryCopyTicked
        if emptied > 0 {
            text = "\(emptied) \(emptied == 1 ? "set" : "sets") of copies will have no copy left. " + text
        }
        return text
    }

    private func messageBanner(_ message: String) -> NoticeBanner {
        let putBack: (() -> Void)? = model.canPutBack ? { model.putBack() } : nil
        return NoticeBanner(
            text: message,
            tone: model.messageIsWarning ? .warning : .success,
            actionTitle: model.canPutBack ? "Put Back" : nil,
            action: putBack,
            onDismiss: { model.message = nil }
        )
    }

    private var summary: some View {
        let found = ByteSize.parts(total)
        return TapeHeader(
            caption: "Found",
            value: found.number,
            unit: found.unit,
            detail: "in \(foundDescription) · \(model.scopeSummary)"
        ) {
            Button {
                model.startOver()
            } label: {
                Label("Start Over", systemImage: "arrow.counterclockwise")
            }
            .primaryAction()
        } visual: {
            if total > 0 {
                let segments = segments
                VStack(alignment: .leading, spacing: AppTheme.Spacing.s) {
                    BreakdownBar(segments: segments, unselectedColor: model.section.style.tint.opacity(0.18))
                    FlowLayout(spacing: AppTheme.Spacing.m, lineSpacing: AppTheme.Spacing.xs) {
                        ForEach(segments.filter { $0.total > 0 }) { LegendItem(segment: $0) }
                    }
                }
            }
        }
    }

    private var foundDescription: String {
        switch model.kind {
        case .largeFiles:
            let count = model.result.largeFiles.count
            return "\(count) large \(count == 1 ? "file" : "files")"
        case .duplicates:
            let identical = model.identicalSets.count
            let likely = model.likelySets.count
            if identical == 0, likely > 0 { return "\(likely) \(likely == 1 ? "set" : "sets") of likely copies" }
            let sets = "\(identical) \(identical == 1 ? "set" : "sets") of copies"
            return likely > 0 ? sets + " and \(likely) likely" : sets
        }
    }

    /// The page's colour for ticked copies, a light shade for ticked likely copies, and a very
    /// light one for what isn't ticked.
    private var segments: [BreakdownSegment] {
        let style = model.section.style
        switch model.kind {
        case .largeFiles:
            return [BreakdownSegment(id: "large", title: "Large files", color: style.control,
                                     total: model.largeFilesBytes, selected: model.selection.largeFilesBytes)]
        case .duplicates:
            let identicalTotal = model.result.identicalExtraBytes
            let likelyTotal = max(model.reviewBytes - model.largeFilesBytes - identicalTotal, 0)
            return [
                BreakdownSegment(id: "copies", title: "Extra copies", color: style.control,
                                 total: identicalTotal, selected: min(model.selection.extraCopiesBytes, identicalTotal)),
                BreakdownSegment(id: "likely", title: "Likely copies", color: style.light,
                                 total: likelyTotal, selected: min(model.selection.likelyCopiesBytes, likelyTotal))
            ]
        }
    }

    @ViewBuilder
    private var largeList: some View {
        if model.result.largeFiles.isEmpty {
            EmptyStateView(symbolName: "doc", title: "No large files", message: "Nothing over \(model.thresholdDescription) was found here.")
                .frame(height: 170)
                .card()
        } else {
            if model.filteredLargeFiles.isEmpty {
                EmptyStateView(symbolName: "line.3.horizontal.decrease.circle", title: "No matches", message: "No large files match these filters.") {
                    Button("Show All") {
                        model.kindFilter = nil
                        model.ageFilter = .any
                    }
                }
                .frame(height: 170)
                .card()
            } else {
                // Lazy: every tick redraws this list, and each row loads a Finder icon.
                LazyVStack(spacing: 0) {
                    ForEach(Array(model.filteredLargeFiles.enumerated()), id: \.element.id) { index, file in
                        if index > 0 { RowDivider(leadingInset: 72) }
                        FileRow(file: file, home: model.home, isSelected: model.selectedIDs.contains(file.id),
                                isCurrent: model.currentFileID == file.id, onPreview: { model.preview(file) }) {
                            model.toggle(file)
                        }
                    }
                }
                .card()
            }
        }
    }

    /// Compact filter buttons: kind and age.
    private var filterMenus: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Menu {
                Picker("Kind", selection: $model.kindFilter) {
                    Text("All kinds").tag(FileKind?.none)
                    Divider()
                    ForEach(FileKind.allCases) { kind in
                        Text("\(kind.title)  \(model.count(of: kind))").tag(FileKind?.some(kind))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Label(model.kindFilter?.title ?? "All kinds", systemImage: "line.3.horizontal.decrease")
            }
            .neutralMenu()
            .fixedSize()
            .help("Show only one kind of file")

            Menu {
                Picker("Age", selection: $model.ageFilter) {
                    ForEach(FileAge.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Label(model.ageFilter == .any ? "Any date" : model.ageFilter.title, systemImage: "calendar")
            }
            .neutralMenu()
            .fixedSize()
            .help("Show only files you haven't changed in a while")
        }
    }

    @ViewBuilder
    private var duplicateList: some View {
        if model.result.duplicates.isEmpty {
            EmptyStateView(symbolName: "doc.on.doc", title: "No duplicates", message: "No copies of videos, photos, installers, PDFs or Word documents were found here.")
                .frame(height: 170)
                .card()
        } else {
            if !model.identicalSets.isEmpty {
                HStack {
                    InlineNote(text: "The newest copy of each file is kept unless you tick it.")
                    Spacer()
                    Button("Select Extra Copies", action: model.selectExtraCopies)
                }

                // Lazy: a home folder can hold thousands of sets, all redrawn on every tick.
                LazyVStack(spacing: AppTheme.Spacing.m) {
                    ForEach(model.identicalSets) { setCard($0) }
                }
            }

            if !model.likelySets.isEmpty {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Text("Likely copies")
                        .font(AppTheme.Typography.title2)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .accessibilityAddTraits(.isHeader)
                    InlineNote(text: "The same photo, video or document, but not the same bytes. Nothing here is ticked for you.")
                }
                .padding(.top, model.identicalSets.isEmpty ? 0 : AppTheme.Spacing.s)

                LazyVStack(spacing: AppTheme.Spacing.m) {
                    ForEach(model.likelySets) { setCard($0) }
                }
            }
        }
    }

    private func setCard(_ set: DuplicateSet) -> some View {
        VStack(spacing: 0) {
            CardHeader(set.files.first?.name ?? "File", symbolName: set.match.symbolName) {
                HStack(spacing: AppTheme.Spacing.s) {
                    if let label = set.match.label { Pill(text: label) }
                    Pill(text: "\(set.files.count) copies")
                    SizeText(bytes: set.extraBytes, isUpperBound: set.mayShareStorage, emphasized: true)
                }
            }
            RowDivider(leadingInset: 0)
            // Lazy, for a set with hundreds of copies.
            LazyVStack(spacing: 0) {
                ForEach(Array(set.files.enumerated()), id: \.element.id) { index, file in
                    if index > 0 { RowDivider(leadingInset: 72) }
                    FileRow(file: file, home: model.home, isSelected: model.selectedIDs.contains(file.id),
                            tag: index == 0 ? keptTag(set) : nil,
                            isCurrent: model.currentFileID == file.id, onPreview: { model.preview(file) }) {
                        model.toggle(file)
                    }
                }
            }
            if model.allCopiesSelected(set) {
                RowDivider(leadingInset: 0)
                InlineNote(text: "Every copy is ticked, so none would be left.", symbolName: "exclamationmark.triangle", tone: .warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppTheme.Spacing.m)
                    .padding(.vertical, 7)
            }
        }
        .card()
    }

    /// What the first copy is: the newest, or for photos and videos that aren't identical the
    /// largest, which is likely the best.
    private func keptTag(_ set: DuplicateSet) -> String {
        switch set.match {
        case .samePhoto, .sameVideo:
            let sizes = set.files.map(\.size)
            if sizes.count > 1, sizes[0] > sizes[1] { return "Largest" }
            return set.firstIsNewest ? "Newest" : "Kept"
        case .identical, .sameDocument:
            return set.firstIsNewest ? "Newest" : "Kept"
        }
    }
}

extension DuplicateMatch {
    /// How a set of likely copies matched. Identical copies need no label.
    var label: String? {
        switch self {
        case .identical:    nil
        case .samePhoto:    "Same photo"
        case .sameVideo:    "Same video"
        case .sameDocument: "Same text"
        }
    }

    var symbolName: String {
        switch self {
        case .identical:    "doc.on.doc"
        case .samePhoto:    "photo"
        case .sameVideo:    "film"
        case .sameDocument: "doc.text"
        }
    }
}

private struct FileRow: View {
    let file: FoundFile
    let home: URL
    let isSelected: Bool
    var tag: String?
    var isCurrent = false
    var onPreview: () -> Void = {}
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: AppTheme.Spacing.s) {
            SelectionBox(state: isSelected ? .on : .off, action: onToggle)

            FinderIcon(path: file.url.path, size: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    Text(file.name)
                        .font(AppTheme.Typography.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(abbreviate(file.url.path, home: home))
                    if let tag {
                        Pill(text: tag)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onToggle)

            Spacer(minLength: AppTheme.Spacing.s)

            SizeText(bytes: file.size, emphasized: isSelected)

            Button(action: onPreview) {
                Image(systemName: "eye")
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Quick Look (Space)")

            RevealButton(path: file.url.path)
        }
        .padding(.horizontal, AppTheme.Spacing.m)
        .padding(.vertical, 8)
        .background(isCurrent ? AppTheme.Colors.hover : .clear)
        .hoverHighlight()
    }
}

/// A quiet "Show in Finder" button for list rows.
struct RevealButton: View {
    let path: String

    var body: some View {
        Button {
            NSWorkspace.shared.revealInFinder(path)
        } label: {
            Image(systemName: "arrow.up.forward.square")
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show in Finder")
    }
}

/// "/Users/me/Movies" → "~/Movies". Lists call this for every row they draw, so a path written
/// under `home` is shortened without touching the disk. Others are compared canonicalised, so
/// `/var` and `/private/var` homes (fixtures, demo mode) abbreviate too.
func abbreviate(_ path: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
    let writtenHome = home.path
    if path == writtenHome { return "~" }
    if path.hasPrefix(writtenHome + "/") { return "~" + path.dropFirst(writtenHome.count) }
    let homePath = canonicalHome(home)
    let fullPath = PathSafety.canonicalPath(URL(fileURLWithPath: path)) ?? path
    if fullPath == homePath { return "~" }
    return fullPath.hasPrefix(homePath + "/") ? "~" + fullPath.dropFirst(homePath.count) : path
}

/// Canonical home folders, looked up once each rather than for every row.
private var canonicalHomes: [String: String] = [:]

private func canonicalHome(_ home: URL) -> String {
    if let known = canonicalHomes[home.path] { return known }
    // A home that can't be resolved (a fixture that's gone) isn't remembered.
    guard let resolved = PathSafety.canonicalPath(home) else { return home.path }
    canonicalHomes[home.path] = resolved
    return resolved
}
