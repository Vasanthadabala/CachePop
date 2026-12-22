import SwiftUI

/// A short list of specific fixes: a name, one line saying when to use it, and a Run button.
/// What each one does, and what follows, is in its tooltip, so the page itself stays quiet.
struct MaintenanceView: View {
    @Bindable var model: MaintenanceViewModel

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(model.tasks.enumerated()), id: \.element.id) { index, task in
                    if index > 0 { RowDivider(leadingInset: MaintenanceRow.textInset) }
                    let isWaiting = model.isWaitingForPrompt(task)
                    MaintenanceRow(
                        task: task,
                        iconStyle: AppTheme.Modules.iconStyle(at: index, on: AppTheme.Modules.maintenance),
                        state: model.state(for: task),
                        lastRun: model.lastRun[task.id],
                        isLocked: model.isBusy || isWaiting,
                        waitingNote: isWaiting ? MaintenanceViewModel.waitingNote : nil,
                        onRun: { model.request(task) }
                    )
                }
            }
            .card()
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.large, style: .continuous))
            .revealOnAppear(0)
            .padding(.horizontal, AppTheme.Layout.pageGutter)
            .padding(.top, AppTheme.Layout.pageTop)
            .padding(.bottom, AppTheme.Spacing.xl)
            .frame(maxWidth: .infinity)
        }
        .confirmationDialog(
            model.taskToConfirm.map { "\($0.title)?" } ?? "",
            isPresented: Binding(get: { model.taskToConfirm != nil }, set: { if !$0 { model.taskToConfirm = nil } }),
            presenting: model.taskToConfirm
        ) { _ in
            Button("Run") { model.confirm() }
            Button("Cancel", role: .cancel) { model.taskToConfirm = nil }
        } message: { task in
            Text(task.caution ?? "")
        }
    }
}

/// One fix on a line: its icon and name, when to use it, and its button.
private struct MaintenanceRow: View {
    let task: MaintenanceTask
    /// Each fix has its own colour, so one is quick to find again.
    let iconStyle: ModuleStyle
    let state: MaintenanceViewModel.RunState
    let lastRun: Date?
    let isLocked: Bool
    /// Why it can't run now: another section's password prompt is open.
    var waitingNote: String?
    let onRun: () -> Void

    private static let margin: CGFloat = 14
    private static let icon: CGFloat = 32
    private static let spacing: CGFloat = 12
    /// Where the name starts, so the dividers start there too.
    static let textInset = margin + icon + spacing

    @Environment(\.moduleStyle) private var moduleStyle

    var body: some View {
        HStack(spacing: Self.spacing) {
            IconTile(symbolName: task.symbolName, size: Self.icon, style: iconStyle)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(task.title)
                    .font(AppTheme.Typography.headline)
                Text(line)
                    .font(AppTheme.Typography.callout)
                    .foregroundStyle(isFailure ? AppTheme.Status.warning : AppTheme.Colors.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: AppTheme.Spacing.s)

            mark
                .frame(width: 16)

            ZStack {
                if state == .running {
                    Spinner(size: 14, color: moduleStyle.tint)
                } else {
                    Button("Run", action: onRun)
                        .buttonStyle(NeutralButtonStyle())
                        .controlSize(.regular)
                        .disabled(isLocked)
                        .accessibilityLabel("Run \(task.title)")
                        .accessibilityHint(task.detail)
                }
            }
            // The spinner takes the button's place without moving the row.
            .frame(minWidth: 52)
        }
        .padding(.horizontal, Self.margin)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .hoverHighlight()
        .help(tooltip)
        .animation(AppTheme.Motion.quick, value: state)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("maintenance.\(task.id.rawValue)")
    }

    private var isFailure: Bool {
        guard waitingNote == nil else { return false }
        if case .failed = state { return true } else { return false }
    }

    /// When to use it, why it's waiting, or what went wrong the last time it ran.
    private var line: String {
        if let waitingNote { return waitingNote }
        if case .failed(let message) = state { return message }
        return task.hint
    }

    /// Beside the button: done, or a lock for a fix that asks for a password.
    @ViewBuilder
    private var mark: some View {
        if state == .done {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(AppTheme.Status.success)
                .transition(.scale.combined(with: .opacity))
                .accessibilityLabel("Done")
        } else if task.needsAdministrator, state != .running {
            Image(systemName: "lock.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(AppTheme.Colors.textTertiary)
                .accessibilityLabel("Asks for your password")
        }
    }

    /// Everything the page leaves out, for whoever wants it.
    private var tooltip: String {
        var parts = [task.detail]
        if task.needsAdministrator { parts.append("Asks for your password.") }
        if let lastRun { parts.append("Last run \(lastRun.formatted(.relative(presentation: .named))).") }
        return parts.joined(separator: " ")
    }
}
