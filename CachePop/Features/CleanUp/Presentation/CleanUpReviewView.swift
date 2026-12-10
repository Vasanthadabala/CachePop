import AppKit
import SwiftUI

/// One row for each category that can be cleaned. Each opens a dialog with what's inside it.
struct CleanUpReviewView: View {
    @Bindable var model: CleanUpViewModel

    var body: some View {
        Group {
            if model.result.allItems.isEmpty {
                EmptyStateView(
                    symbolName: "checkmark",
                    title: "Nothing to clean",
                    message: "No caches, developer leftovers, old logs or Trash were found."
                ) {
                    Button("Scan Again", action: model.scan)
                        .secondaryAction()
                }
            } else {
                ZStack(alignment: .bottom) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.l) {
                            ReviewSummary(model: model)

                            // Smart Scan's result, seen from here: say so, and offer the rest.
                            if model.scope == .quick {
                                NoticeBanner(
                                    text: "This is a quick scan: app caches and logs only. Scan everything to include Xcode data, project builds, downloads and the rest.",
                                    actionTitle: "Scan Everything",
                                    action: model.scan
                                )
                            }

                            if model.result.needsFullDiskAccess && !PermissionsManager.shared.hasFullDiskAccess {
                                PermissionPromptView(
                                    reason: "macOS keeps the Trash and device backups private, so CachePop can't see or clean them without access.",
                                    showsDetails: false
                                )
                            }

                            VStack(spacing: 0) {
                                ForEach(Array(model.listedGroups.enumerated()), id: \.element.id) { index, group in
                                    if index > 0 { RowDivider(leadingInset: CleanupGroupRow.titleInset) }
                                    CleanupGroupRow(model: model, group: group)
                                }
                            }
                            .card()
                            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.large, style: .continuous))

                            if !model.unlistedNotes.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(model.unlistedNotes, id: \.self) { InlineNote(text: $0) }
                                }
                                .padding(.horizontal, AppTheme.Spacing.xxs)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, AppTheme.Spacing.xl)
                        .padding(.top, AppTheme.Spacing.m)
                        .padding(.bottom, 76)
                    }

                    ActionBarScrim()
                    CleanupSelectionBar(model: model)
                }
            }
        }
        .sheet(isPresented: $model.isConfirming) {
            ConfirmCleanSheet(model: model)
        }
        .sheet(item: $model.openedGroup) { kind in
            CleanupGroupSheet(model: model, kind: kind)
        }
        .task { await model.refreshRunningApps() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            Task { await model.refreshRunningApps() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            Task { await model.refreshRunningApps() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refreshRunningApps() }
        }
    }
}

// MARK: - Summary

private struct ReviewSummary: View {
    let model: CleanUpViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.l) {
            HStack(spacing: AppTheme.Spacing.m) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Choose what to clean")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .accessibilityAddTraits(.isHeader)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(ByteSize.string(model.result.reclaimableBytes))
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(AppSection.cleanUp.style.tint)
                        Text("found across \(model.result.allItems.count) cleanup items")
                            .font(AppTheme.Typography.callout)
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                    }
                }
                Spacer(minLength: 8)
                Button(action: model.scan) {
                    Label("Scan Again", systemImage: "arrow.clockwise")
                }
                .secondaryAction()
            }

            // Each category's share of what was found, in its icon's colour: solid where ticked,
            // faint where not. The rows below, in the same order, are the legend.
            let found = model.result.reclaimableBytes
            let ticked = min(model.selectedBytes, found)
            VStack(alignment: .leading, spacing: AppTheme.Spacing.s) {
                BreakdownBar(segments: segments, showsUnselectedColors: true)
                HStack(spacing: AppTheme.Spacing.s) {
                    Text("\(ByteSize.string(ticked)) ticked")
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                    Spacer(minLength: AppTheme.Spacing.s)
                    Text("\(ByteSize.string(found - ticked)) left for you to decide")
                }
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .monospacedDigit()
                .contentTransition(.numericText())
                .accessibilityElement(children: .combine)
            }
        }
        .padding(AppTheme.Spacing.l)
        .card()
        .animation(AppTheme.Motion.standard, value: model.selectedBytes)
    }

    private var segments: [BreakdownSegment] {
        model.result.groups.map { group in
            BreakdownSegment(id: group.kind.id, title: group.kind.title, color: group.kind.style.tint,
                             total: group.totalBytes, selected: model.selectedBytes(in: group))
        }
    }
}

private struct CleanupSelectionBar: View {
    let model: CleanUpViewModel

    var body: some View {
        let parts = ByteSize.parts(model.selectedBytes)
        let unknown = model.selectionHasUnknownSizes && model.selectedBytes == 0
        HStack(spacing: AppTheme.Spacing.m) {
            HStack(spacing: AppTheme.Spacing.m) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(unknown ? "—" : parts.number)
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .tracking(-0.5)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    if !unknown {
                        Text(parts.unit)
                            .font(.system(size: 13, weight: .medium))
                    }
                }
                .foregroundStyle(model.selections.isEmpty ? AppTheme.Colors.textSecondary : AppSection.cleanUp.style.tint)
                Rectangle()
                    .fill(AppTheme.Colors.separator)
                    .frame(width: 1, height: 20)
                Text(model.selections.isEmpty ? "Nothing selected" : "\(model.selections.count) selected")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.selectionSummary)
            Spacer(minLength: 8)
            if model.selectionHasUpperBound || model.selectionHasUnknownSizes {
                Text(unknown ? "Size unavailable" : "Estimated")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AppTheme.Colors.textSecondary)
            }
            Button(action: model.requestClean) {
                HStack(spacing: 8) {
                    Text("Clean…")
                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .bold))
                }
            }
            .buttonStyle(CapsuleButtonStyle())
            .accessibilityLabel("Clean…")
            .keyboardShortcut(.defaultAction)
            .disabled(model.selections.isEmpty)
        }
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .floatingBar()
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.bottom, AppTheme.Spacing.m)
        .animation(AppTheme.Motion.quick, value: model.selectedBytes)
    }
}

// MARK: - Category

/// A category on one line: its checkbox, icon and name, how many items it has and their size.
/// Anywhere but the checkbox opens its dialog.
private struct CleanupGroupRow: View {
    let model: CleanUpViewModel
    let group: CleanupGroup

    private static let checkbox: CGFloat = 20
    private static let icon: CGFloat = 36
    private static let spacing: CGFloat = 14
    private static let margin: CGFloat = 16
    /// Where the name starts, so the dividers start there too.
    static let titleInset = margin + checkbox + spacing + icon + spacing

    private var isLocked: Bool { model.selectableItems(in: group).isEmpty }
    private var count: String { "\(group.items.count.formatted()) \(group.items.count == 1 ? "item" : "items")" }
    /// Shown when there's no size: everything is locked, or nothing could be measured.
    private var status: String {
        guard isLocked else { return "—" }
        return group.items.allSatisfy(\.needsFullDiskAccess) ? "No access" : "In use"
    }

    var body: some View {
        // Read once: it goes through every entry of every item in the category.
        let state = model.selectionState(in: group)
        HStack(spacing: Self.spacing) {
            SelectionBox(state: state, isDisabled: isLocked) {
                withAnimation(AppTheme.Motion.quick) { model.toggleAll(in: group) }
            }
            .frame(width: Self.checkbox, height: 24)
            .accessibilityLabel("Select \(group.kind.title)")

            Button { model.openedGroup = group.kind } label: {
                HStack(spacing: Self.spacing) {
                    // The same icon as on the scanning page: white on its category's colour.
                    IconTile(symbolName: group.kind.tileSymbolName, size: Self.icon, style: group.kind.style)

                    Text(group.kind.title)
                        .font(AppTheme.Typography.title2)
                        .foregroundStyle(AppTheme.Colors.textPrimary)
                        .lineLimit(1)

                    Spacer(minLength: AppTheme.Spacing.s)

                    Text(count)
                        .font(AppTheme.Typography.callout)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .monospacedDigit()

                    Group {
                        if group.totalBytes > 0 {
                            SizeText(bytes: group.totalBytes, emphasized: state != .off)
                        } else {
                            Text(status)
                                .font(AppTheme.Typography.callout)
                                .foregroundStyle(AppTheme.Colors.textSecondary)
                        }
                    }
                    .frame(width: 84, alignment: .trailing)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .frame(width: 22, height: 22)
                }
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cleanupGroup.\(group.kind.id)")
            .accessibilityLabel("\(group.kind.title), \(count), \(group.totalBytes > 0 ? ByteSize.string(group.totalBytes) : status == "—" ? "size unavailable" : status)")
            .accessibilityHint("Shows what's inside")
        }
        .padding(.horizontal, Self.margin)
        .hoverHighlight()
    }
}

// MARK: - Confirmation

/// Says exactly what will happen, grouped by whether it comes back, before anything runs.
struct ConfirmCleanSheet: View {
    let model: CleanUpViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var listHeight: CGFloat = 380

    private var buckets: [(Regeneration, [CleanupEngine.Selection])] {
        let order: [Regeneration] = [.permanent, .movedToTrash, .automatic, .redownloaded, .onDeviceConnect, .unusable]
        let grouped = Dictionary(grouping: model.selections) { $0.action.regeneration }
        return order.compactMap { regeneration in
            guard let items = grouped[regeneration], !items.isEmpty else { return nil }
            return (regeneration, items)
        }
    }

    private var hasPermanent: Bool {
        model.selections.contains { $0.action.regeneration == .permanent }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: AppTheme.Spacing.m) {
                IconTile(symbolName: "trash.fill", size: 38, style: AppSection.cleanUp.style)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Clean \(model.selections.count) \(model.selections.count == 1 ? "item" : "items")?")
                        .font(AppTheme.Typography.title)
                    Text(summary)
                        .font(AppTheme.Typography.callout)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(AppTheme.Spacing.l)

            RowDivider(leadingInset: 0)

            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.m) {
                    ForEach(buckets, id: \.0) { regeneration, selections in
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            RegenerationTag(regeneration: regeneration)
                            VStack(spacing: 0) {
                                ForEach(Array(selections.enumerated()), id: \.element.item.id) { index, selection in
                                    if index > 0 { RowDivider(leadingInset: AppTheme.Spacing.s) }
                                    ConfirmRow(selection: selection)
                                }
                            }
                            .card(radius: AppTheme.Radius.medium + 2)
                        }
                    }
                }
                .padding(AppTheme.Spacing.l)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .frame(height: min(listHeight, 380))

            RowDivider(leadingInset: 0)

            HStack {
                if hasPermanent {
                    InlineNote(text: "Items marked “Doesn't come back” can't be restored.", symbolName: "exclamationmark.triangle", tone: .warning)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .secondaryAction()
                    .keyboardShortcut(.cancelAction)
                Button("Clean") { model.confirmClean() }
                    .primaryAction()
                    .tint(AppSection.cleanUp.style.control)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(AppTheme.Spacing.l)
        }
        .frame(width: 480)
        .background(AppTheme.Colors.canvas)
    }

    private var summary: String {
        var parts = model.selectionHasUnknownSizes && model.selectedBytes == 0
            ? ["The size of the selected entries is unavailable."]
            : ["\(model.selectionHasUpperBound ? "Up to " : "About ")\(ByteSize.string(model.selectedFreeingBytes)) will be freed."]
        if model.selectionHasUnknownSizes && model.selectedBytes > 0 {
            parts.append("Some selected entries have no individual size estimate.")
        }
        let trashBytes = model.selectedBytes - model.selectedFreeingBytes
        if trashBytes > 0 {
            parts.append("\(ByteSize.string(trashBytes)) goes to the Trash.")
        }
        parts.append("CachePop measures the real amount from your disk afterwards.")
        return parts.joined(separator: " ")
    }
}

private struct ConfirmRow: View {
    let selection: CleanupEngine.Selection

    var body: some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.xs) {
            Text(selection.item.actions.count > 1 ? "\(selection.action.title) \(selection.item.title)" : selection.item.title)
                .font(AppTheme.Typography.body)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: AppTheme.Spacing.s)
            SizeText(bytes: selection.item.sizeBytes, isUpperBound: selection.item.sizeIsUpperBound)
        }
        .padding(.horizontal, AppTheme.Spacing.s)
        .padding(.vertical, 7)
    }
}
