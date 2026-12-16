import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// An item in a category's dialog: what it is, what happens to it afterwards, and its size.
/// When its entries can be chosen one by one, an arrow lists them under it.
struct CleanupItemRow: View {
    let model: CleanUpViewModel
    let item: CleanupItem
    let isExpanded: Bool
    /// Keeps sizes lined up with rows that have an arrow.
    let reservesArrow: Bool
    /// Off where rows are listed bare, as in Smart Scan's details.
    var showsIcon = true
    let onToggleEntries: () -> Void

    /// Where the title starts: notes and entries line up under it.
    static func titleInset(showsIcon: Bool) -> CGFloat { showsIcon ? 90 : 46 }

    private var state: SelectionState { model.selectionState(for: item) }

    /// Which open browsers' caches are left out while the rest of Browser caches can be cleaned.
    private var lockedNote: String? {
        let locked = item.lockedEntries
        guard !item.isBlocked, !locked.isEmpty else { return nil }
        let names = ListFormatter.localizedString(byJoining: locked.map(\.title))
        return locked.count == 1
            ? "\(names) is open: its caches unlock when you quit it."
            : "\(names) are open: their caches unlock when you quit them."
    }
    private var visibleNote: String? {
        if item.group == .xcode, case .appBuild = item.inUseCheck { return nil }
        return item.note
    }
    private var actionID: Binding<String> {
        Binding(get: { model.action(for: item).id }, set: { id in
            model.choose(item.action(withID: id), for: item)
            model.setSelected(item, true)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            if visibleNote != nil || item.warning != nil || item.blockedReason != nil || lockedNote != nil {
                VStack(alignment: .leading, spacing: 5) {
                    if let note = visibleNote, !item.isBlocked {
                        InlineNote(text: note, symbolName: "arrow.down.circle")
                    }
                    if let lockedNote {
                        InlineNote(text: lockedNote, symbolName: "pause.circle")
                    }
                    if let warning = item.warning, !item.isBlocked {
                        InlineNote(text: warning, symbolName: "exclamationmark.triangle", tone: .warning)
                    }
                    if let blocked = item.blockedReason {
                        InlineNote(text: blocked, symbolName: item.needsFullDiskAccess ? "lock" : "pause.circle")
                    }
                }
                .padding(.leading, Self.titleInset(showsIcon: showsIcon))
                .padding(.trailing, 16)
                .padding(.bottom, 12)
            }
        }
        .opacity(item.isBlocked ? 0.6 : 1)
        .contextMenu {
            if case .appBuild(_, let path) = item.inUseCheck {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
                Divider()
            }
            Button("Always Skip “\(item.title)”") { model.alwaysSkip(item) }
            Text("You can undo this in Settings › Never Clean.")
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Always Skip") { model.alwaysSkip(item) }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            SelectionBox(state: state, isDisabled: item.isBlocked) { model.toggle(item) }
                .frame(width: 20, height: 24)
                .accessibilityLabel("Select \(item.title)")

            if showsIcon {
                Group {
                    if let appPath = item.appPath {
                        // One app's caches: the app's own icon.
                        FinderIcon(path: appPath, size: 36, fallback: .applicationBundle)
                            .frame(width: 32, height: 32)
                    } else {
                        Image(systemName: symbolName)
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(AppTheme.Colors.tile))
                    }
                }
                .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(AppTheme.Typography.headline)
                        .lineLimit(1)
                        .help(item.title)
                    // The dialog says it once for every download.
                    if item.group != .downloads {
                        RegenerationTag(regeneration: model.action(for: item).regeneration)
                            .layoutPriority(1)
                    }
                    if item.actions.count > 1 {
                        Picker("Action", selection: actionID) {
                            ForEach(item.actions) { action in Text(action.title).tag(action.id) }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(item.isBlocked)
                    }
                }

                if item.group != .xcode && item.group != .general, let detail = item.detail, !detail.isEmpty {
                    Text(detail)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(detail)
                }
                if state == .mixed {
                    Text("\(model.selectedEntryCount(for: item)) of \(item.entries.count - item.lockedEntries.count) selected")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppSection.cleanUp.style.tint)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { if item.listsEntries { onToggleEntries() } }

            HStack(spacing: 8) {
                if item.listsEntries {
                    Text("\(item.entries.count.formatted()) \(item.entries.count == 1 ? "entry" : "entries")")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .monospacedDigit()
                }
                if item.needsFullDiskAccess {
                    Text("No access")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                } else if item.sizeBytes > 0 || item.entries.allSatisfy({ $0.sizeBytes != nil }) {
                    // Without locked entries: what can be cleaned now, as the totals count it.
                    SizeText(bytes: item.isBlocked ? item.sizeBytes : item.availableBytes,
                             isUpperBound: item.sizeIsUpperBound, emphasized: state != .off)
                        .frame(minWidth: 78, alignment: .trailing)
                } else {
                    Text("—")
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .frame(minWidth: 78, alignment: .trailing)
                        .help("Size unavailable")
                        .accessibilityLabel("Size unavailable")
                }
                if item.listsEntries {
                    Button(action: onToggleEntries) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                            .frame(width: 22, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .accessibilityIdentifier("cleanupExpand.\(item.id)")
                    .accessibilityLabel("\(isExpanded ? "Hide" : "Show") \(item.title) entries")
                    .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                } else if reservesArrow {
                    Color.clear.frame(width: 22, height: 24)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var symbolName: String {
        if item.id == "xcode.derivedData" { return "hammer" }
        if item.id == "xcode.installFiles" { return "iphone" }
        if item.id.hasPrefix("general.openApp.") { return "clock.arrow.circlepath" }
        if item.id.contains("deviceSupport") { return "iphone" }
        if item.id.contains("archives") { return "archivebox" }
        if item.id.lowercased().contains("cache") { return "clock.arrow.circlepath" }
        if item.id.lowercased().contains("log") { return "doc.text" }
        if item.id == "general.trash" { return "trash" }
        if item.id.contains("Updates") { return "arrow.down.circle" }
        if item.id.contains("Snapshots") { return "clock.arrow.circlepath" }
        return item.group.symbolName
    }
}

/// One of an open item's entries: ticked or unticked on its own.
struct CleanupEntryRow: View {
    let model: CleanUpViewModel
    let entry: CleanupEntry
    let item: CleanupItem
    /// Lines the tick up under the item's title.
    var leadingInset = CleanupItemRow.titleInset(showsIcon: true)

    private var isSelected: Bool { model.isSelected(entry, in: item) }
    /// Its item is locked, or it is: an open browser's caches inside Browser caches.
    private var isLocked: Bool { item.isBlocked || entry.isBlocked }

    var body: some View {
        HStack(spacing: 12) {
            SelectionBox(state: isSelected ? .on : .off, isDisabled: isLocked, action: toggle)
                .frame(width: 20, height: 22)
                .accessibilityLabel("Select \(entry.title)")
                .accessibilityIdentifier("cleanupEntry.\(entry.id)")

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(AppTheme.Typography.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let reason = entry.blockedReason, !item.isBlocked {
                    InlineNote(text: reason, symbolName: "pause.circle")
                } else if item.id != "general.appCaches", item.id != "general.browserCaches", let location {
                    // App and browser caches are named after their app, which says more than their folder.
                    Text(location)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .help(entry.detail ?? entry.title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { if !isLocked { toggle() } }

            HStack(spacing: 8) {
                if let bytes = entry.sizeBytes {
                    SizeText(bytes: bytes, isUpperBound: item.sizeIsUpperBound, emphasized: isSelected)
                } else {
                    Text("—")
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .help("Size unavailable")
                        .accessibilityLabel("Size unavailable")
                }
                // Under the item's arrow, so sizes line up.
                if let location = entry.location {
                    RevealButton(path: location.path)
                        .frame(width: 22)
                } else {
                    Color.clear.frame(width: 22, height: 20)
                }
            }
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, 14)
        .padding(.vertical, 7)
        .hoverHighlight()
        .opacity(isLocked ? 0.6 : 1)
    }

    /// Where it is, with the home folder as "~". Several places are separated by dots.
    private var location: String? {
        guard let detail = entry.detail, !detail.isEmpty else { return nil }
        return detail.split(separator: "\n").map { (String($0) as NSString).abbreviatingWithTildeInPath }.joined(separator: " · ")
    }

    private func toggle() {
        model.setSelected(entry, in: item, !isSelected)
    }
}
