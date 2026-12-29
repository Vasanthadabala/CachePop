import SwiftUI

struct FeatureIntroPoint {
    let symbolName: String
    let title: String
    let subtitle: String
    /// Its own colour, where it has one elsewhere in the app. Without one it takes the next
    /// colour in the run, starting from the page's.
    var style: ModuleStyle?
    /// The whole story, for a card that only has room for the short one.
    var help: String?
    var artwork: PromoArtwork?
}

/// A section before its scan: what it's for and one button at the top, then what the scan
/// covers as a grid of small cards.
struct FeatureIntroScreen<Header: View>: View {
    let points: [FeatureIntroPoint]
    let pointsTitle: String
    @ViewBuilder var header: Header

    @Environment(\.moduleStyle) private var moduleStyle

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                header
                    .revealOnAppear(0)
                VStack(alignment: .leading, spacing: 10) {
                    Text(pointsTitle)
                        .font(AppTheme.Typography.title2)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .padding(.leading, 2)
                        .accessibilityAddTraits(.isHeader)
                    // Rows of two, so the cards in a row are the same height.
                    Grid(alignment: .topLeading, horizontalSpacing: AppTheme.Spacing.m, verticalSpacing: AppTheme.Spacing.m) {
                        ForEach(0..<((points.count + 1) / 2), id: \.self) { row in
                            GridRow {
                                // An odd one out takes the whole row rather than leave a hole.
                                FeatureIntroPointView(point: points[row * 2], style: style(at: row * 2))
                                    .gridCellColumns(row * 2 + 1 < points.count ? 1 : 2)
                                if row * 2 + 1 < points.count {
                                    FeatureIntroPointView(point: points[row * 2 + 1], style: style(at: row * 2 + 1))
                                }
                            }
                        }
                    }
                }
                .revealOnAppear(1)
            }
            // Full width: the header fills the detail area at every window size.
            .padding(.horizontal, AppTheme.Layout.pageGutter)
            .padding(.top, AppTheme.Layout.pageTop)
            .padding(.bottom, AppTheme.Spacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func style(at index: Int) -> ModuleStyle {
        points[index].style ?? AppTheme.Modules.iconStyle(at: index, on: moduleStyle)
    }
}

private struct FeatureIntroPointView: View {
    let point: FeatureIntroPoint
    let style: ModuleStyle

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            if let artwork = point.artwork {
                PromoIcon(artwork, size: 36)
            } else {
                IconTile(symbolName: point.symbolName, size: 32, style: style)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(point.title).font(AppTheme.Typography.headline)
                Text(point.subtitle)
                    .font(AppTheme.Typography.callout)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .card()
        .help(point.help ?? "")
        .accessibilityElement(children: .combine)
    }
}

/// One action per scan. Storage pages show the disk as a ring at the right; the others show
/// the section's own emblem.
struct FeatureIntroHeader<Actions: View>: View {
    let section: AppSection
    var caption: String?
    let title: String
    var unit: String?
    let detail: String
    var disk: DiskInfo?
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: AppTheme.Spacing.xl) {
            VStack(alignment: .leading, spacing: 5) {
                if let caption { PageCaption(text: caption) }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .font(.system(size: unit == nil ? 30 : 50, weight: .bold, design: .rounded))
                        .tracking(unit == nil ? -0.6 : -1.5)
                        .monospacedDigit()
                        .lineLimit(unit == nil ? 2 : 1)
                        .minimumScaleFactor(0.7)
                    if let unit {
                        Text(unit)
                            .font(AppTheme.Typography.heroUnit)
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                            .lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                Text(detail)
                    .font(AppTheme.Typography.body)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 480, alignment: .leading)
                actions.padding(.top, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let disk, disk.totalBytes > 0 {
                StorageDial(disk: disk)
            } else {
                PromoIcon(section.artwork, size: 128)
                    .padding(.horizontal, 10)
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 24)
        .card(radius: AppTheme.Radius.hero)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("featureIntroHeader")
    }
}

private struct StorageDial: View {
    let disk: DiskInfo

    var body: some View {
        let percent = Int((disk.usedFraction * 100).rounded())
        HeroRing(fraction: disk.usedFraction, tint: disk.isLow ? AppTheme.Status.warning : nil, size: 128, lineWidth: 12) {
            VStack(spacing: 0) {
                Text("\(percent)%")
                    .font(.system(size: 27, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("used")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
            }
        }
        .padding(.horizontal, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(percent) percent of disk space used")
    }
}
