import SwiftUI

/// What's inside one category. Choices update the review straight away; cleaning still goes
/// through the confirmation.
struct CleanupGroupSheet: View {
    let model: CleanUpViewModel
    let kind: CleanupGroupKind
    @State private var search = ""
    /// Items whose entries are listed under them.
    @State private var expandedIDs: Set<String> = []
    @State private var contentHeight: CGFloat = 0

    private static let maximumListHeight: CGFloat = 440

    /// Empty while the dialog closes after its results have gone.
    private var group: CleanupGroup {
        model.result.groups.first { $0.kind == kind } ?? CleanupGroup(kind: kind, items: [])
    }
    private var selectable: [CleanupItem] { model.selectableItems(in: group) }

    var body: some View {
        let group = group
        let isLong = CleanupGroupLine.showsSearch(for: group, search: search)
        VStack(alignment: .leading, spacing: 0) {
            header(group)
                .padding(AppTheme.Spacing.l)

            if isLong {
                TextField("Search", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("cleanupSearch")
                    .padding(.horizontal, AppTheme.Spacing.l)
                    .padding(.bottom, AppTheme.Spacing.m)
            }

            RowDivider(leadingInset: 0)

            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.m) {
                    CleanupGroupList(model: model, group: group, expandedIDs: expandedIDs, search: search) { item in
                        withAnimation(AppTheme.Motion.quick) { expandedIDs.toggle(item.id) }
                    }
                    .equatable()
                    if !group.notes.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(group.notes, id: \.self) { InlineNote(text: $0) }
                        }
                        .padding(.horizontal, AppTheme.Spacing.xxs)
                    }
                }
                .padding(AppTheme.Spacing.l)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            // Short lists fit their rows. Long ones keep one height, so searching and opening
            // items don't resize the dialog.
            .frame(height: isLong || contentHeight == 0 ? Self.maximumListHeight : min(contentHeight, Self.maximumListHeight))
        }
        .frame(width: 680)
        .background(AppTheme.Colors.canvas)
    }

    private func header(_ group: CleanupGroup) -> some View {
        HStack(spacing: AppTheme.Spacing.m) {
            SelectionBox(state: model.selectionState(in: group), isDisabled: selectable.isEmpty) {
                withAnimation(AppTheme.Motion.quick) { model.toggleAll(in: group) }
            }
            .frame(width: 20, height: 24)
            .help("Select or deselect everything in \(kind.title)")
            .accessibilityLabel("Select everything in \(kind.title)")

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: AppTheme.Spacing.s) {
                    Text(kind.title)
                        .font(AppTheme.Typography.title)
                        .accessibilityAddTraits(.isHeader)
                    if kind == .downloads {
                        // Said once here, for every download.
                        RegenerationTag(regeneration: .movedToTrash)
                    }
                }
                Text(summary(group))
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .contentTransition(.numericText())
                    .accessibilityIdentifier("cleanupGroupSummary")
            }

            Spacer(minLength: AppTheme.Spacing.s)

            Button("Done") { model.openedGroup = nil }
                .primaryAction()
                .keyboardShortcut(.cancelAction)
        }
        .padding(.leading, DownloadColumns.margin)
    }

    private func summary(_ group: CleanupGroup) -> String {
        let lockedItems = group.items.count - selectable.count
        if selectable.isEmpty { return "\(lockedItems) found · nothing can be cleaned right now" }
        // An open browser locked inside Browser caches counts too.
        let locked = lockedItems + selectable.reduce(0) { $0 + $1.lockedEntries.count }
        let selected = model.selectedCount(in: group)
        var parts = [selected == 0 ? "None of \(selectable.count) selected" : "\(selected) of \(selectable.count) selected"]
        let bytes = model.selectedBytes(in: group)
        if bytes > 0 { parts.append(ByteSize.string(bytes)) }
        if locked > 0 { parts.append("\(locked) locked") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - List

/// A category's lines, redrawn only when what they list changes. Its rows follow the ticks
/// themselves, so ticking something, or the dialog measuring its content while it scrolls, no
/// longer builds and searches every line again: a category can hold tens of thousands of entries.
struct CleanupGroupList: View, Equatable {
    let model: CleanUpViewModel
    let group: CleanupGroup
    let expandedIDs: Set<String>
    let search: String
    let onToggleEntries: (CleanupItem) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.group == rhs.group
            && lhs.expandedIDs == rhs.expandedIDs && lhs.search == rhs.search
    }

    var body: some View {
        let lines = CleanupGroupLine.lines(for: group, expanded: expandedIDs, search: search)
        if lines.isEmpty {
            Text("No matches")
                .font(AppTheme.Typography.callout)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(AppTheme.Spacing.l)
        } else {
            let hasArrows = group.items.contains(where: \.listsEntries)
            let firstID = lines.first?.id
            VStack(spacing: 0) {
                if group.kind == .downloads {
                    DownloadColumns()
                    RowDivider(leadingInset: 0)
                }
                // Only the lines on screen are built.
                LazyVStack(spacing: 0) {
                    ForEach(lines) { line in
                        VStack(spacing: 0) {
                            if line.id != firstID { RowDivider(leadingInset: line.dividerInset) }
                            row(line, hasArrows: hasArrows)
                        }
                        .background(line.isEntry ? AppTheme.Colors.hover : .clear)
                    }
                }
            }
            .card()
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.large, style: .continuous))
        }
    }

    @ViewBuilder
    private func row(_ line: CleanupGroupLine, hasArrows: Bool) -> some View {
        switch line {
        case .item(let item):
            if let download = item.download {
                DownloadRow(model: model, item: item, url: download)
            } else {
                CleanupItemRow(model: model, item: item, isExpanded: expandedIDs.contains(item.id), reservesArrow: hasArrows) {
                    onToggleEntries(item)
                }
            }
        case .entry(let entry, let item):
            CleanupEntryRow(model: model, entry: entry, item: item)
        }
    }
}

// MARK: - Lines

/// A line in a category's dialog: one of its items, or one of an open item's entries.
enum CleanupGroupLine: Identifiable {
    case item(CleanupItem)
    case entry(CleanupEntry, CleanupItem)

    var id: String {
        switch self {
        case .item(let item): item.id
        case .entry(let entry, let item): "\(item.id)/\(entry.id)"
        }
    }

    var isEntry: Bool {
        if case .entry = self { true } else { false }
    }

    /// Where this line's text starts.
    var dividerInset: CGFloat {
        switch self {
        case .item: 90
        case .entry: 122
        }
    }

    /// The group's items, each followed by its entries when it's open. A search keeps the items
    /// that match, and shows matching entries under their item even when it's closed.
    static func lines(for group: CleanupGroup, expanded: Set<String>, search: String) -> [CleanupGroupLine] {
        let search = search.trimmingCharacters(in: .whitespaces)
        func matches(_ title: String, _ detail: String?) -> Bool {
            title.localizedStandardContains(search) || (detail?.localizedStandardContains(search) ?? false)
        }
        return group.items.flatMap { item -> [CleanupGroupLine] in
            let entries = item.listsEntries ? item.entries : []
            let opened = expanded.contains(item.id) ? entries : []
            if search.isEmpty { return [.item(item)] + opened.map { .entry($0, item) } }

            let matching = entries.filter { matches($0.title, $0.detail) }
            guard matches(item.title, item.detail) || !matching.isEmpty else { return [] }
            return [.item(item)] + (opened.isEmpty ? matching : opened).map { .entry($0, item) }
        }
    }

    /// A search stays on screen while it has text, even once skipping items makes the list
    /// short. Otherwise it would go on hiding items with no way to clear it.
    static func showsSearch(for group: CleanupGroup, search: String) -> Bool {
        !search.isEmpty || isLong(group)
    }

    /// Enough in it, counting entries, for a search field to help.
    static func isLong(_ group: CleanupGroup) -> Bool {
        group.items.reduce(0) { $0 + 1 + ($1.listsEntries ? $1.entries.count : 0) } > 8
    }
}

extension CleanupItem {
    /// Whether its entries can be listed under it and chosen one by one. Xcode, simulator and
    /// developer cache items are chosen whole, and a single download is its own only entry.
    var listsEntries: Bool {
        !entries.isEmpty && download == nil && group != .xcode && group != .simulators && group != .developerCaches
    }
}

private extension Set {
    /// Adds the member, or removes it if it's already there.
    mutating func toggle(_ member: Element) {
        if remove(member) == nil { insert(member) }
    }
}
