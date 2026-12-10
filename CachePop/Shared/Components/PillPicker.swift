import SwiftUI

/// A row of choices with the chosen one on a plate, white in light mode and black in dark mode
/// like a card. It stands in for macOS's segmented control, whose plate can't be recoloured,
/// and tells VoiceOver and UI tests that it is one.
struct PillPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    /// Stretches across the space offered, instead of fitting its labels.
    var fillsWidth = false

    @Namespace private var plate
    @State private var hovered: Value?
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        EqualWidthSegments(spacing: 2, fills: fillsWidth) {
            ForEach(options.indices, id: \.self) { index in
                segment(options[index].value, label: options[index].label)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(AppTheme.Colors.tile))
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityRepresentation {
            Picker(title, selection: $selection) {
                ForEach(options.indices, id: \.self) { index in
                    Text(options[index].label).tag(options[index].value)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private func segment(_ value: Value, label: String) -> some View {
        let isSelected = value == selection
        return Button {
            withAnimation(AppTheme.Motion.quick) { selection = value }
        } label: {
            Text(label)
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected || hovered == value ? AppTheme.Colors.textPrimary : AppTheme.Colors.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(AppTheme.Colors.raised)
                            .shadow(color: AppTheme.Colors.raisedShadow, radius: 2, y: 1)
                            .matchedGeometryEffect(id: "plate", in: plate)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hovered = hovering ? value : (hovered == value ? nil : hovered)
        }
    }
}

/// Lays its segments out side by side, each as wide as the widest, like a segmented control.
private struct EqualWidthSegments: Layout {
    var spacing: CGFloat
    var fills: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let widest = sizes.map(\.width).max() ?? 0
        let height = sizes.map(\.height).max() ?? 0
        let natural = widest * CGFloat(subviews.count) + spacing * CGFloat(subviews.count - 1)
        guard fills, let offered = proposal.width, offered.isFinite else { return CGSize(width: natural, height: height) }
        return CGSize(width: offered, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let count = CGFloat(subviews.count)
        let width = max((bounds.width - spacing * (count - 1)) / count, 0)
        var x = bounds.minX
        for subview in subviews {
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}
