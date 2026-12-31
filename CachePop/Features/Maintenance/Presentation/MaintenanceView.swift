import SwiftUI

/// Each task explains when to use it, with its effects available before running it.
struct MaintenanceView: View {
    @Bindable var model: MaintenanceViewModel

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], spacing: 16) {
                ForEach(Array(model.tasks.enumerated()), id: \.element.id) { index, task in
                    let isWaiting = model.isWaitingForPrompt(task)
                    MaintenanceCard(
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

private struct MaintenanceCard: View {
    let task: MaintenanceTask
    /// Each fix has its own colour, so one is quick to find again.
    let iconStyle: ModuleStyle
    let state: MaintenanceViewModel.RunState
    let lastRun: Date?
    let isLocked: Bool
    /// Why it can't run now: another section's password prompt is open.
    var waitingNote: String?
    let onRun: () -> Void

    @State private var showsDetails = false
    @Environment(\.moduleStyle) private var moduleStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                IconTile(symbolName: task.symbolName, size: 40, style: iconStyle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title).font(.system(size: 15, weight: .semibold))
                    if let lastRun {
                        Text("Last run \(lastRun.formatted(.relative(presentation: .named)))")
                            .font(AppTheme.Typography.caption)
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                    }
                }
                Spacer(minLength: 0)
                Button {
                    showsDetails.toggle()
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 15))
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("About \(task.title)")
                .popover(isPresented: $showsDetails) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(task.title).font(AppTheme.Typography.title2)
                        Text(tooltip).font(AppTheme.Typography.body).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(width: 260, alignment: .leading)
                    .padding(16)
                }
            }

            Text(line)
                .font(AppTheme.Typography.body)
                .foregroundStyle(isFailure ? AppTheme.Status.warning : AppTheme.Colors.textSecondary)
                .lineLimit(2, reservesSpace: true)
                .help(line)

            HStack(spacing: 6) {
                status
                Spacer(minLength: 6)
                Button("Run", action: onRun)
                    .secondaryAction()
                    .disabled(isLocked)
                    .accessibilityLabel("Run \(task.title)")
                    .accessibilityHint(task.detail)
            }
            .font(AppTheme.Typography.callout)
        }
        .card(padding: 18)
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

    @ViewBuilder
    private var status: some View {
        if state == .running {
            Spinner(size: 14, color: moduleStyle.tint)
            Text("Running…").foregroundStyle(moduleStyle.tint)
        } else if state == .done {
            Label("Done", systemImage: "checkmark.circle.fill")
                .foregroundStyle(AppTheme.Status.success)
        } else if task.needsAdministrator {
            Label("Admin password required", systemImage: "lock.fill")
                .foregroundStyle(AppTheme.Colors.textSecondary)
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
