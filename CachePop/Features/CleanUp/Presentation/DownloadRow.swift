import AppKit
import SwiftUI

/// One download on a single line: its name, when it was last modified, and its size.
struct DownloadRow: View {
    let model: CleanUpViewModel
    let item: CleanupItem
    let url: URL

    private var state: SelectionState { model.selectionState(for: item) }

    var body: some View {
        HStack(spacing: DownloadColumns.spacing) {
            SelectionBox(state: state, isDisabled: item.isBlocked) { model.toggle(item) }
                .frame(width: DownloadColumns.checkbox)
                .accessibilityLabel("Select \(item.title)")

            FinderIcon(path: url.path, size: AppTheme.Layout.rowIcon)
                .frame(width: DownloadColumns.icon)
                .accessibilityHidden(true)

            HStack(spacing: 6) {
                Text(item.title)
                    .font(AppTheme.Typography.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.title)
                // A download its browser gave up on: it can't be opened, which the name alone
                // doesn't say.
                if DownloadsScanner.isUnfinished(url) {
                    Pill(text: "Unfinished", symbolName: "arrow.down.circle.dotted")
                        .help(item.explanation)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { if !item.isBlocked { model.toggle(item) } }

            if let modified = item.detail {
                Text(modified)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(width: DownloadColumns.date, alignment: .trailing)
                    .accessibilityLabel("Modified \(modified)")
            }

            SizeText(bytes: item.sizeBytes, isUpperBound: item.sizeIsUpperBound, emphasized: state != .off)
                .frame(width: DownloadColumns.size, alignment: .trailing)

            RevealButton(path: url.path)
                .frame(width: DownloadColumns.reveal)
                .padding(.leading, DownloadColumns.revealInset)
        }
        .padding(.horizontal, DownloadColumns.margin)
        .padding(.vertical, 7)
        .hoverHighlight()
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.revealInFinder(url.path) }
            Divider()
            Button("Always Skip “\(item.title)”") { model.alwaysSkip(item) }
            Text("You can undo this in Settings › Never Clean.")
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Always Skip") { model.alwaysSkip(item) }
    }
}

/// The headings above the downloads, and the widths that line them up with the rows.
struct DownloadColumns: View {
    static let margin: CGFloat = 14
    static let spacing: CGFloat = 12
    static let checkbox: CGFloat = 20
    static let icon: CGFloat = 32
    static let date: CGFloat = 92
    /// Room for "up to" in front of the size.
    static let size: CGFloat = 104
    static let reveal: CGFloat = 22
    /// Brings the button as close to the size as the other sections' chevrons, so that sizes line up.
    static let revealInset: CGFloat = -4

    var body: some View {
        HStack(spacing: Self.spacing) {
            Text("Name")
                .padding(.leading, Self.checkbox + Self.icon + Self.spacing * 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Date modified")
                .frame(width: Self.date, alignment: .trailing)
            Text("Size")
                .frame(width: Self.size, alignment: .trailing)
            Color.clear
                .frame(width: Self.reveal, height: 1)
                .padding(.leading, Self.revealInset)
        }
        .font(AppTheme.Typography.caption)
        .foregroundStyle(AppTheme.Colors.textSecondary)
        .lineLimit(1)
        .padding(.horizontal, Self.margin)
        .padding(.vertical, 6)
        .accessibilityHidden(true)
    }
}

extension CleanupItem {
    /// The file or folder, when this is a row for one download. The row for the smallest ones
    /// isn't, even with only one in it.
    var download: URL? {
        guard id.hasPrefix(DownloadsScanner.fileIDPrefix), case .moveToTrash(let urls) = defaultAction.operation, urls.count == 1 else { return nil }
        return urls.first
    }
}
