import SwiftUI

/// The title and live status stay visible as results scroll.
/// It sits in the window's title-bar row and works like a title bar: it drags the window, and a
/// double-click fills the screen or shrinks the window back. It has no fill of its own, so the
/// section's colour shows through from behind.
struct PageBar<Accessory: View>: View {
    let section: AppSection
    let subtitle: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Text(section.title)
                    .accessibilityIdentifier("pageTitle")
                    .font(.system(size: 20, weight: .bold))
                    .tracking(-0.55)
                    .fixedSize()
                    .accessibilityAddTraits(.isHeader)
                if !subtitle.isEmpty {
                    Circle().fill(AppTheme.Colors.textTertiary.opacity(0.65))
                        .frame(width: 3, height: 3)
                        .accessibilityHidden(true)
                    Text(subtitle)
                        .font(AppTheme.Typography.body)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 0)
            }
            .padding(.leading, AppTheme.Layout.pageGutter)
            .padding(.top, 10)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .fillsWindowOnDoubleClick()

            accessory.fixedSize(horizontal: true, vertical: false)
                .padding(.top, 10)
        }
        .padding(.trailing, AppTheme.Layout.pageGutter)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .allowsWindowActivationEvents(true)
    }

    static var height: CGFloat { 52 }
}
