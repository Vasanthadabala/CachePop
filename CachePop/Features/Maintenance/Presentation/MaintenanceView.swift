import SwiftUI

/// A short list of specific fixes. Each card says what the job does, when it's worth running
/// and what you'll notice afterwards, so nothing here is run "just in case".
struct MaintenanceView: View {
    @Bindable var model: MaintenanceViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.l) {
                intro
                    .revealOnAppear(0)

                VStack(spacing: AppTheme.Spacing.m) {
                    ForEach(model.tasks) { card($0) }
                }
                .revealOnAppear(1)
            }
            .padding(AppTheme.Spacing.xl)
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

    private func card(_ task: MaintenanceTask) -> some View {
        MaintenanceCard(
            task: task,
            state: model.state(for: task),
            lastRun: model.lastRun[task.id],
            isLocked: model.isBusy,
            onRun: { model.request(task) }
        )
    }

    private var intro: some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.l) {
            IconTile(symbolName: AppSection.maintenance.tileSymbolName, size: 54, style: AppSection.maintenance.style)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Fixes for when something misbehaves")
                    .font(AppTheme.Typography.largeTitle)
                    .accessibilityAddTraits(.isHeader)
                Text("macOS looks after itself, so none of these needs running on a schedule. Each one fixes a specific problem and says what you'll notice afterwards. Nothing here deletes your files.")
                    .font(AppTheme.Typography.body)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
        .card(radius: 20)
    }
}

private struct MaintenanceCard: View {
    let task: MaintenanceTask
    let state: MaintenanceViewModel.RunState
    let lastRun: Date?
    let isLocked: Bool
    let onRun: () -> Void

    @Environment(\.moduleStyle) private var moduleStyle

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.m) {
            HStack(alignment: .top, spacing: AppTheme.Spacing.m) {
                IconTile(symbolName: task.symbolName, size: 36, tone: .accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title)
                        .font(AppTheme.Typography.title2)
                    Text(task.summary)
                        .font(AppTheme.Typography.callout)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 6) {
                FactLine(label: "Use it when", text: task.whenToUse)
                FactLine(label: "Afterwards", text: task.afterwards)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: AppTheme.Radius.medium, style: .continuous).fill(AppTheme.Colors.tile))

            HStack(spacing: AppTheme.Spacing.s) {
                status
                Spacer(minLength: AppTheme.Spacing.s)
                if state == .running {
                    Spinner(size: 14, color: moduleStyle.tint)
                } else {
                    Button(state == .done ? "Run Again" : "Run", action: onRun)
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .disabled(isLocked)
                        .accessibilityLabel("Run \(task.title)")
                }
            }
        }
        .padding(AppTheme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .animation(AppTheme.Motion.quick, value: state)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("maintenance.\(task.id.rawValue)")
    }

    @ViewBuilder
    private var status: some View {
        switch state {
        case .running:
            Text(task.needsAdministrator ? "Waiting for macOS…" : "Running…")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.Colors.textSecondary)
        case .done:
            Pill(text: "Done", symbolName: "checkmark", tone: .success)
        case .cancelled:
            Pill(text: "Cancelled", symbolName: "xmark")
        case .failed(let message):
            InlineNote(text: message, symbolName: "exclamationmark.triangle", tone: .warning)
        case .idle:
            HStack(spacing: 6) {
                if task.needsAdministrator {
                    Pill(text: "Asks for your password", symbolName: "lock")
                }
                Text(lastRun.map { "Last run \($0.formatted(.relative(presentation: .named)))" } ?? task.duration)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
                    .lineLimit(1)
            }
        }
    }
}

/// "Use it when  A site won't load…": a label and what it says, on one wrapped line.
private struct FactLine: View {
    let label: String
    let text: String

    var body: some View {
        Text("\(Text(label).fontWeight(.semibold).foregroundStyle(AppTheme.Colors.textPrimary))  \(Text(text).foregroundStyle(AppTheme.Colors.textSecondary))")
            .font(AppTheme.Typography.caption)
            .lineSpacing(1.5)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
    }
}
