import SwiftUI

// The scan gauge, result figures and space breakdowns share the section's accent.

extension ByteSize {
    /// "99.93 GB" → ("99.93", "GB"), for a large number with a small unit beside it.
    static func parts(_ bytes: Int64) -> (number: String, unit: String) {
        let pieces = string(bytes).split(separator: " ", maxSplits: 1).map(String.init)
        return (pieces.first ?? "0", pieces.count > 1 ? pieces[1] : "")
    }
}

/// Primary action for intros and review bars.
struct CapsuleButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.moduleStyle) private var moduleStyle

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .background(Capsule().fill(moduleStyle.control)
                .shadow(color: moduleStyle.control.opacity(isEnabled ? 0.22 : 0), radius: 5, y: 2))
            .opacity(isEnabled ? (configuration.isPressed ? 0.86 : 1) : 0.5)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(AppTheme.Motion.quick, value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

/// The button that stops a scan or a clean: a neutral capsule with a stop mark, clear against
/// the page in light and dark.
struct StopButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "stop.fill")
                .font(.system(size: 9, weight: .bold))
                .accessibilityHidden(true)
            configuration.label
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(AppTheme.Colors.textPrimary)
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(Capsule().fill(AppTheme.Colors.buttonFill))
        .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.5)
        .scaleEffect(configuration.isPressed ? 0.97 : 1)
        .animation(AppTheme.Motion.quick, value: configuration.isPressed)
        .contentShape(Capsule())
    }
}

// MARK: - Ring

/// A dial for capacity and for measured progress. Only its arc animates.
struct HeroRing<Center: View>: View {
    let fraction: Double
    var tint: Color?
    var size: CGFloat = 164
    var lineWidth: CGFloat = 14
    @ViewBuilder var center: Center

    @Environment(\.moduleStyle) private var moduleStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var grown = false

    var body: some View {
        let shown = grown || reduceMotion ? min(max(fraction, 0), 1) : 0
        let stroke = StrokeStyle(lineWidth: lineWidth, lineCap: .round)
        let color = tint ?? moduleStyle.tint
        ZStack {
            Circle()
                .fill(AppTheme.Colors.card.opacity(0.84))
                .overlay(Circle().strokeBorder(.white.opacity(0.36)))
                .padding(-lineWidth * 1.5)
                .shadow(color: moduleStyle.control.opacity(0.16), radius: 12, y: 5)
            Circle().stroke(color.opacity(0.20), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: shown)
                .stroke(color, style: stroke)
                .rotationEffect(.degrees(-90))
                .shadow(color: color.opacity(0.32), radius: 4)
            if shown > 0 {
                Circle()
                    .fill(.white)
                    .frame(width: lineWidth * 0.6, height: lineWidth * 0.6)
                    .offset(y: -size / 2)
                    .rotationEffect(.degrees(360 * shown))
            }
            Circle()
                .inset(by: lineWidth)
                .stroke(color.opacity(0.42), style: StrokeStyle(lineWidth: 4, dash: [1, .pi * (size - 2 * lineWidth) / 60 - 1]))
            center
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.55), value: shown)
        .onAppear { grown = true }
    }
}

// MARK: - Tape

/// What a ruler shows: filled stretches (0…1 along it) and the labels under it.
struct Tape {
    struct Segment {
        let from: Double
        let to: Double
        let color: Color
        /// Drawn with thin stripes, for an estimate or a part that's changed.
        var striped = false
    }

    var segments: [Segment]
    /// What the segments don't cover, where that should be a shade of the page's colour
    /// rather than plain grey.
    var track: Color?
    var leading: String
    var center: String?
    var trailing: String
    var height: CGFloat = 10
}

/// A slim rounded ruler with tick marks underneath. Fills grow in when it appears.
struct TapeView: View {
    let tape: Tape
    @State private var grown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 5) {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(tape.track ?? AppTheme.Colors.track)
                    ForEach(Array(tape.segments.enumerated()), id: \.offset) { _, segment in
                        let start = width * min(max(segment.from, 0), 1)
                        let length = max(width * (min(max(segment.to, 0), 1) - min(max(segment.from, 0), 1)), segment.to > segment.from ? 3 : 0)
                        Group {
                            if segment.striped {
                                StripeShape()
                                    .fill(segment.color)
                                    .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                            } else {
                                RoundedRectangle(cornerRadius: tape.height / 2, style: .continuous)
                                    .fill(segment.color)
                            }
                        }
                        .frame(width: grown ? length : 0, height: tape.height)
                        .offset(x: start)
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: tape.height)

            HStack(spacing: 0) {
                ForEach(0..<11, id: \.self) { index in
                    Rectangle()
                        .fill(AppTheme.Colors.textTertiary.opacity(0.55))
                        .frame(width: 1, height: index.isMultiple(of: 5) ? 7 : 4)
                    if index < 10 { Spacer(minLength: 0) }
                }
            }
            .frame(height: 7, alignment: .top)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppTheme.Spacing.s) {
                    Text(tape.leading).fixedSize()
                    Spacer(minLength: 0)
                    if let center = tape.center {
                        Text(center).fixedSize()
                        Spacer(minLength: 0)
                    }
                    Text(tape.trailing).fixedSize()
                }
                FlowLayout(spacing: AppTheme.Spacing.m, lineSpacing: AppTheme.Spacing.xs) {
                    Text(tape.leading)
                    if let center = tape.center { Text(center) }
                    Text(tape.trailing)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(AppTheme.Colors.textSecondary)
            .monospacedDigit()
            .lineLimit(1)
        }
        .onAppear {
            if reduceMotion {
                grown = true
            } else {
                withAnimation(.easeOut(duration: 0.8).delay(0.1)) { grown = true }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Thin vertical stripes, 3 pt on and 3 pt off.
struct StripeShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        var x = rect.minX
        while x < rect.maxX {
            path.addRect(CGRect(x: x, y: rect.minY, width: min(3, rect.maxX - x), height: rect.height))
            x += 6
        }
        return path
    }
}

// MARK: - Header

/// On result pages keep the color at the edge, away from charts and totals.
struct SummarySurface: View {
    @Environment(\.moduleStyle) private var style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppTheme.Radius.hero, style: .continuous)
        shape.fill(AppTheme.Colors.card)
            .overlay(shape.fill(LinearGradient(colors: [style.tint.opacity(0.08), .clear],
                                               startPoint: .topLeading, endPoint: .center)))
            .overlay(shape.strokeBorder(AppTheme.Colors.cardEdge))
            .accessibilityHidden(true)
    }
}


/// The small capitals above a page's figure.
struct PageCaption: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(AppTheme.Colors.textSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}

/// The one large figure at the top of a page with results, with its unit beside it.
struct PageFigure: View {
    let value: String
    let unit: String
    /// When it reports a result, such as space freed.
    var tint: Color?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(value)
                .font(.system(size: 42, weight: .bold, design: .rounded))
                .tracking(-1)
                .foregroundStyle(tint ?? AppTheme.Colors.textPrimary)
                .monospacedDigit()
                .steadyFigure()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(unit)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .lineLimit(1)
        }
    }
}

/// The top of a page: caption, one large light number with its unit, an optional sentence,
/// the ruler, and actions on a single card.
struct TapeHeader<Actions: View, Accessory: View, Visual: View>: View {
    let caption: String
    let value: String
    let unit: String
    var detail: String?
    var tape: Tape?
    /// A colour for the number when it reports a result, such as space freed.
    var valueTint: Color?
    /// Top right, level with the caption: a secondary action such as Scan Again.
    let accessory: Accessory
    /// Under the number, for a picture the plain tape can't show (a breakdown by category).
    let visual: Visual
    let actions: Actions

    init(caption: String, value: String, unit: String, detail: String? = nil, tape: Tape? = nil,
         valueTint: Color? = nil,
         @ViewBuilder accessory: () -> Accessory, @ViewBuilder visual: () -> Visual,
         @ViewBuilder actions: () -> Actions) {
        self.caption = caption
        self.value = value
        self.unit = unit
        self.detail = detail
        self.tape = tape
        self.valueTint = valueTint
        self.accessory = accessory()
        self.visual = visual()
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: AppTheme.Spacing.m) {
                VStack(alignment: .leading, spacing: 0) {
                    PageCaption(text: caption)
                    PageFigure(value: value, unit: unit, tint: valueTint)

                    if let detail {
                        Text(detail)
                            .font(.system(size: 13))
                            .foregroundStyle(AppTheme.Colors.textSecondary)
                            .lineSpacing(1)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 560, alignment: .leading)
                            .padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
                // The same capsule on every page; Clean Up's Done sets its own style.
                accessory
                    .secondaryAction()
                    .fixedSize(horizontal: true, vertical: false)
            }

            if let tape {
                TapeView(tape: tape)
                    .padding(.top, 14)
            }

            visual
                .padding(.top, 14)

            actions
                .padding(.top, 16)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SummarySurface())
    }
}

extension TapeHeader where Actions == EmptyView {
    init(caption: String, value: String, unit: String, detail: String? = nil, tape: Tape? = nil,
         valueTint: Color? = nil,
         @ViewBuilder accessory: () -> Accessory, @ViewBuilder visual: () -> Visual) {
        self.init(caption: caption, value: value, unit: unit, detail: detail, tape: tape, valueTint: valueTint,
                  accessory: accessory, visual: visual, actions: { EmptyView() })
    }
}
