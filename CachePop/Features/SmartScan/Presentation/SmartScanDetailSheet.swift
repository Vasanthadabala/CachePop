import SwiftUI

/// What one tile of the quick scan found, opened on the Smart Scan page itself: what it is,
/// everything in it, and a tick for each part. It uses Clean Up's own rows, so a choice made
/// here is the same choice Clean Up would show. Choices apply straight away; cleaning still
/// goes through the confirmation.
struct SmartScanDetailSheet: View {
    let scan: SmartScanViewModel
    let model: CleanUpViewModel

    /// The items whose entries are listed. A tile with one item opens with them showing.
    @State private var expandedIDs: Set<String> = []
    @State private var contentHeight: CGFloat = 0

    private static let maximumListHeight: CGFloat = 460

    var body: some View {
        let items = scan.openedItems
        VStack(alignment: .leading, spacing: 0) {
            if let category = scan.openedCategory, !items.isEmpty {
                header(category)
                    .padding(AppTheme.Spacing.l)

                RowDivider(leadingInset: 0)

                ScrollView {
                    VStack(spacing: AppTheme.Spacing.m) {
                        // Safari's cache, hidden without Full Disk Access: a way to grant it.
                        if items.contains(where: \.needsFullDiskAccess) && !PermissionsManager.shared.hasFullDiskAccess {
                            PermissionPromptView(reason: "macOS keeps Safari's cache private, so CachePop can't see or clean it without access.",
                                                 showsDetails: false)
                        }
                        SmartScanDetailList(model: model, items: items, expandedIDs: expandedIDs) { item in
                            withAnimation(AppTheme.Motion.quick) {
                                if expandedIDs.contains(item.id) { expandedIDs.remove(item.id) } else { expandedIDs.insert(item.id) }
                            }
                        }
                        .equatable()
                        // During and after a clean the ticks can't change, so they don't pretend to.
                        .disabled(!scan.canChoose)
                    }
                    .padding(AppTheme.Spacing.l)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                // Fits a short list; a long one scrolls at one height.
                .frame(height: contentHeight == 0 ? 220 : min(contentHeight, Self.maximumListHeight))
            }
        }
        .frame(width: 660)
        .background(AppTheme.Colors.canvas)
        .onAppear {
            if items.count == 1, let only = items.first { expandedIDs = [only.id] }
        }
        // Skipped for good from its menu, or the results went: nothing is left to show.
        .onChange(of: items.isEmpty) { _, isGone in
            if isGone { scan.openedTileID = nil }
        }
    }

    private func header(_ category: SmartScanViewModel.Category) -> some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.m) {
            IconTile(symbolName: category.symbolName, size: 38, style: QuickScanColors.style(for: category))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(category.title)
                    .font(AppTheme.Typography.title)
                    .accessibilityAddTraits(.isHeader)
                Text(category.explanation)
                    .font(AppTheme.Typography.callout)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: AppTheme.Spacing.s)

            Button("Done") { scan.openedTileID = nil }
                .primaryAction()
                .keyboardShortcut(.cancelAction)
        }
    }
}

/// One card: an item to a row, each with its entries under it when opened. Redrawn only when
/// what it lists changes. Its rows follow the ticks themselves, and the sheet measures its
/// content as the list scrolls, which otherwise went through every listed entry again: an
/// opened item can hold tens of thousands, such as old logs.
struct SmartScanDetailList: View, Equatable {
    let model: CleanUpViewModel
    let items: [CleanupItem]
    let expandedIDs: Set<String>
    let onToggleEntries: (CleanupItem) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.items == rhs.items && lhs.expandedIDs == rhs.expandedIDs
    }

    var body: some View {
        let hasArrows = items.contains(where: \.listsEntries)
        // Rows without icons, like the entries under them.
        let inset = CleanupItemRow.titleInset(showsIcon: false)
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { RowDivider(leadingInset: 0) }
                let isExpanded = expandedIDs.contains(item.id)
                CleanupItemRow(model: model, item: item, isExpanded: isExpanded, reservesArrow: hasArrows && items.count > 1, showsIcon: false) {
                    onToggleEntries(item)
                }
                if isExpanded, item.listsEntries {
                    // Only the lines on screen are built: old logs can number thousands.
                    LazyVStack(spacing: 0) {
                        ForEach(item.entries) { entry in
                            RowDivider(leadingInset: inset + 32)
                            CleanupEntryRow(model: model, entry: entry, item: item, leadingInset: inset)
                        }
                    }
                    .background(AppTheme.Colors.hover)
                }
            }
        }
        .card()
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.large, style: .continuous))
    }
}
