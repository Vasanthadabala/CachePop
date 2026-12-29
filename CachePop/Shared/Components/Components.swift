import SwiftUI
import UniformTypeIdentifiers

// The small set of building blocks every screen is made from. If a screen needs something
// that isn't here, add it here rather than styling it inline.

// MARK: - Motion

/// Cards fade up into place when a screen opens, a beat apart, so the eye follows them in
/// order. Reduce Motion shows them at once.
struct RevealOnAppear: ViewModifier {
    let order: Int
    @State private var isShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .offset(y: isShown || reduceMotion ? 0 : 5)
            .onAppear {
                guard !isShown else { return }
                if reduceMotion {
                    isShown = true
                } else {
                    withAnimation(.easeOut(duration: 0.18).delay(Double(min(order, 4)) * 0.025)) {
                        isShown = true
                    }
                }
            }
    }
}

extension View {
    func revealOnAppear(_ order: Int = 0) -> some View {
        modifier(RevealOnAppear(order: order))
    }
}

/// The heading row at the top of a card: icon tile, title, subtitle, trailing controls.
struct CardHeader<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var symbolName: String?
    /// Only when the card is one of several categories told apart by colour.
    var hue: Hue?
    /// For a card that stands for a part of the page: its icon white on this colour. Without
    /// `hue` or `style` the icon is neutral, for cards repeated once per thing found.
    var style: ModuleStyle?
    var artwork: PromoArtwork?
    @ViewBuilder var trailing: Trailing

    init(_ title: String, subtitle: String? = nil, symbolName: String? = nil, hue: Hue? = nil, style: ModuleStyle? = nil,
         artwork: PromoArtwork? = nil,
         @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.hue = hue
        self.style = style
        self.artwork = artwork
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: AppTheme.Spacing.s) {
            if let artwork {
                PromoIcon(artwork, size: 40)
            } else if let symbolName {
                IconTile(symbolName: symbolName, hue: hue, style: style)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(AppTheme.Typography.title2)
                if let subtitle {
                    Text(subtitle)
                        .font(AppTheme.Typography.callout)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .steadyFigure()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: AppTheme.Spacing.s)
            trailing.fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, AppTheme.Spacing.m)
        .padding(.vertical, 10)
    }
}

/// The top of a sheet: its icon white on its colour, a title, a line or two, and Done or nothing.
struct SheetHeader<Trailing: View>: View {
    let title: String
    let detail: String
    let symbolName: String
    let style: ModuleStyle
    @ViewBuilder var trailing: Trailing

    init(_ title: String, detail: String, symbolName: String, style: ModuleStyle,
         @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.detail = detail
        self.symbolName = symbolName
        self.style = style
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.m) {
            IconTile(symbolName: symbolName, size: 38, style: style)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(AppTheme.Typography.title)
                    .accessibilityAddTraits(.isHeader)
                Text(detail)
                    .font(AppTheme.Typography.callout)
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: AppTheme.Spacing.s)
            trailing.fixedSize()
        }
    }
}

/// A search box in the app's own grey. macOS's draws a blue ring around itself on every page,
/// whatever the page's colour.
struct SearchField: View {
    let prompt: String
    @Binding var text: String
    var identifier = "search"

    @FocusState private var isFocused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: AppTheme.Spacing.xs) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.Colors.textTertiary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(AppTheme.Typography.body)
                .focused($isFocused)
                .accessibilityIdentifier(identifier)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(shape.fill(AppTheme.Colors.neutralButton))
        // Where typing goes, in the page's colour.
        .overlay(shape.strokeBorder(TintShapeStyle.tint.opacity(isFocused ? 0.55 : 0), lineWidth: 1.5))
        .contentShape(shape)
        .onTapGesture { isFocused = true }
        .animation(AppTheme.Motion.quick, value: isFocused)
    }
}

// MARK: - Icons

/// A symbol in a soft rounded square. Neutral by default; accent only for the active thing.
struct IconTile: View {
    enum Tone { case neutral, accent, success, warning }

    let symbolName: String
    var size: CGFloat = 28
    var tone: Tone = .neutral
    /// A category's colour, shared with its chart and legend: a white glyph on it, drawn like a
    /// sidebar icon, so a category reads the same wherever it's shown.
    var hue: Hue?
    /// A white glyph on a section colour: the section's own icon, and the icon of each
    /// category or point on a page, drawn the same way as the sidebar's.
    var style: ModuleStyle?

    @Environment(\.moduleStyle) private var moduleStyle

    private var foreground: Color {
        switch tone {
        case .neutral: AppTheme.Colors.textSecondary
        case .accent:  moduleStyle.tint
        case .success: AppTheme.Status.success
        case .warning: AppTheme.Status.warning
        }
    }

    private var fill: Color {
        switch tone {
        case .neutral: AppTheme.Colors.tile
        case .accent:  moduleStyle.wash
        case .success: AppTheme.Status.successSoft
        case .warning: AppTheme.Status.warningSoft
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        if let style {
            colouredTile(shape, fill: AnyShapeStyle(style.gradient))
        } else if let hue {
            colouredTile(shape, fill: AnyShapeStyle(hue.solid))
        } else {
            Image(systemName: symbolName)
                .font(.system(size: size * 0.44, weight: .medium))
                .foregroundStyle(foreground)
                .frame(width: size, height: size)
                .background(shape.fill(fill))
        }
    }
}

extension IconTile {
    /// The lit upper bevel and darker lower edge echo the promo's sculpted enamel icons.
    fileprivate func colouredTile(_ shape: RoundedRectangle, fill: AnyShapeStyle) -> some View {
        Image(systemName: symbolName)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background {
                shape.fill(fill)
                    .overlay {
                        shape.fill(LinearGradient(
                            stops: [.init(color: .white.opacity(0.18), location: 0),
                                    .init(color: .clear, location: 0.25),
                                    .init(color: .clear, location: 0.7),
                                    .init(color: .black.opacity(0.22), location: 1)],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
            }
            .overlay(shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.52), .black.opacity(0.26)], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 1))
            .overlay {
                shape.inset(by: size * 0.07)
                    .strokeBorder(.white.opacity(0.14), lineWidth: 0.7)
            }
    }
}

/// A file or app icon from Finder, at a fixed size.
struct FinderIcon: View {
    let path: String
    var size: CGFloat = 28
    var fallback: UTType = .item
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
            } else {
                Image(systemName: fallback == .applicationBundle ? "app" : "doc")
                    .foregroundStyle(AppTheme.Colors.textSecondary)
            }
        }
        .frame(width: size, height: size)
        .task(id: "\(path)|\(size)|\(fallback.identifier)") {
            image = nil
            let loaded = await IconCache.load(forFile: path, points: size, fallback: fallback)
            guard !Task.isCancelled else { return }
            image = loaded
        }
        .onDisappear { image = nil }
    }
}

// MARK: - Pills and notes

/// A small capsule label. Neutral unless it reports a state: green when all is well, orange
/// when something needs care.
struct Pill: View {
    enum Tone { case neutral, success, warning }

    let text: String
    var symbolName: String?
    var tone: Tone = .neutral
    var symbolColor: Color?

    private var foreground: Color {
        switch tone {
        case .neutral: AppTheme.Colors.textSecondary
        case .success: AppTheme.Status.success
        case .warning: AppTheme.Status.warning
        }
    }

    private var fill: Color {
        switch tone {
        case .neutral: AppTheme.Colors.tile
        case .success: AppTheme.Status.successSoft
        case .warning: AppTheme.Status.warningSoft
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            if let symbolName {
                Image(systemName: symbolName)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(symbolColor ?? foreground)
            }
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(fill))
        .fixedSize()
    }
}

/// Whether data comes back once removed, as a pill. Only "Doesn't come back" is coloured.
struct RegenerationTag: View {
    let regeneration: Regeneration

    var body: some View {
        Pill(text: regeneration.label, symbolName: regeneration.symbolName, tone: regeneration.isLossy ? .warning : .neutral)
    }
}

/// Icon and caption-sized text, closer together than the default label.
struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        // On the first line's baseline, for a note that runs to two.
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            configuration.icon
                .imageScale(.small)
            configuration.title
        }
    }
}

/// A single-line note under a row: a caution, or why something is skipped.
struct InlineNote: View {
    enum Tone { case neutral, warning }

    let text: String
    var symbolName = "info.circle"
    var tone: Tone = .neutral

    var body: some View {
        Label(text, systemImage: symbolName)
            .font(AppTheme.Typography.caption)
            .foregroundStyle(tone == .warning ? AppTheme.Status.warning : AppTheme.Colors.textSecondary)
            .labelStyle(TightLabelStyle())
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Selection

enum SelectionState {
    case off, on, mixed
}

/// CachePop's checkbox: a rounded square that fills with the accent when ticked, with a
/// "mixed" state for select-all on a group.
struct SelectionBox: View {
    let state: SelectionState
    var isDisabled = false
    let action: () -> Void

    @Environment(\.moduleStyle) private var moduleStyle

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(state == .off ? AppTheme.Colors.raised : moduleStyle.control)
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(state == .off ? AppTheme.Colors.textTertiary.opacity(0.7) : .clear, lineWidth: 1.2)
                if state != .off {
                    Image(systemName: state == .on ? "checkmark" : "minus")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                }
            }
            .frame(width: 17, height: 17)
            .contentShape(Rectangle())
            .animation(AppTheme.Motion.quick, value: state)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1)
        .accessibilityAddTraits(state == .on ? [.isButton, .isSelected] : .isButton)
        .accessibilityValue(state == .on ? "Selected" : state == .mixed ? "Partly selected" : "Not selected")
    }
}

// MARK: - Figures

extension View {
    /// For a figure that changes while it's on screen: the new one simply replaces the old.
    ///
    /// Never `.numericText()`. It blurs and scales each digit on every frame, macOS draws those
    /// letters on the processor, and it keeps a picture of every size it drew: 40 changes of one
    /// large figure took 110 MB that wasn't given back, and 130 ms of CPU each. Menu bar
    /// readings changed like that every second. `check-architecture.py` refuses it.
    func steadyFigure() -> some View {
        contentTransition(.identity)
    }
}

/// A byte count, right-aligned in lists. "Up to" marks sizes that can overcount shared storage.
struct SizeText: View {
    let bytes: Int64
    var isUpperBound = false
    var emphasized = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            if isUpperBound {
                Text("up to")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.Colors.textTertiary)
            }
            Text(ByteSize.string(bytes))
                .font(AppTheme.Typography.size)
                .foregroundStyle(emphasized ? AppTheme.Colors.textPrimary : AppTheme.Colors.textSecondary)
                .steadyFigure()
        }
        .lineLimit(1)
        .fixedSize()
    }
}

/// A big byte figure split into number and unit, e.g. "18.3" + "GB".
struct FigureText: View {
    let bytes: Int64
    var font: Font = AppTheme.Typography.display

    var body: some View {
        let parts = ByteSize.string(bytes).split(separator: " ", maxSplits: 1).map(String.init)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(parts.first ?? "0")
                .font(font)
                .monospacedDigit()
                .steadyFigure()
            if parts.count > 1 {
                Text(parts[1])
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppTheme.Colors.textSecondary)
            }
        }
    }
}

// MARK: - Breakdown

/// One part of a breakdown bar, in its category colour.
struct BreakdownSegment: Identifiable {
    let id: String
    let title: String
    let color: Color
    let total: Int64
    let selected: Int64
}

/// Keeps tiny categories visible without making the whole bar wider than its container.
nonisolated enum BreakdownGeometry {
    static let gap: CGFloat = 3

    static func widths(for bytes: [Int64], availableWidth: CGFloat) -> [CGFloat] {
        guard !bytes.isEmpty else { return [] }
        let width = max(availableWidth - gap * CGFloat(bytes.count - 1), 0)
        let minimum = min(6, width / CGFloat(bytes.count))
        let remainder = max(width - minimum * CGFloat(bytes.count), 0)
        let total = bytes.reduce(0.0) { $0 + Double(max($1, 0)) }
        return bytes.map { minimum + (total > 0 ? remainder * CGFloat(Double(max($0, 0)) / total) : remainder / CGFloat(bytes.count)) }
    }
}

/// What was found, by category: each segment's width is its share, its colour where selected
/// and plain track where not.
struct BreakdownBar: View {
    let segments: [BreakdownSegment]
    /// What isn't selected is a faint shade of its own segment's colour.
    var showsUnselectedColors = false
    /// What isn't selected is this one shade, whichever segment it is in.
    var unselectedColor: Color?

    var body: some View {
        GeometryReader { proxy in
            let visible = segments.filter { $0.total > 0 }
            let widths = BreakdownGeometry.widths(for: visible.map(\.total), availableWidth: proxy.size.width)
            HStack(spacing: BreakdownGeometry.gap) {
                ForEach(Array(visible.enumerated()), id: \.element.id) { index, segment in
                    let segmentWidth = widths[index]
                    let selectedFraction = segment.total > 0 ? min(max(Double(segment.selected) / Double(segment.total), 0), 1) : 0
                    ZStack(alignment: .leading) {
                        Rectangle().fill(unselectedColor
                                         ?? (showsUnselectedColors ? segment.color.opacity(0.25) : AppTheme.Colors.track))
                        Rectangle()
                            .fill(segment.color)
                            .frame(width: segmentWidth * CGFloat(selectedFraction))
                    }
                    .frame(width: segmentWidth)
                    .animation(AppTheme.Motion.standard, value: selectedFraction)
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 10)
        .accessibilityHidden(true)
    }
}

/// A legend entry for the breakdown bar.
struct LegendItem: View {
    let segment: BreakdownSegment

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(segment.color)
                .frame(width: 10, height: 10)
            Text(segment.title)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.Colors.textSecondary)
            Text(ByteSize.string(segment.total))
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(AppTheme.Colors.textPrimary)
        }
        .fixedSize()
    }
}

// MARK: - Bars and banners

/// The floating glass bar at the bottom of a review list: what's selected, and the primary action.
struct FloatingActionBar<Actions: View>: View {
    let summary: String
    var detail: String?
    @ViewBuilder var actions: Actions

    var body: some View {
        ZStack(alignment: .bottom) {
            ActionBarScrim()
            bar
        }
    }

    private var bar: some View {
        HStack(spacing: AppTheme.Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(summary)
                    .font(AppTheme.Typography.headline)
                    .monospacedDigit()
                    .steadyFigure()
                if let detail {
                    Text(detail)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: AppTheme.Spacing.m)
            actions.fixedSize(horizontal: true, vertical: false)
        }
        .padding(.leading, AppTheme.Spacing.l)
        .padding(.trailing, AppTheme.Spacing.s)
        .padding(.vertical, AppTheme.Spacing.s)
        .floatingBar()
        .padding(.horizontal, AppTheme.Spacing.xl)
        .padding(.bottom, AppTheme.Spacing.m)
    }
}

/// Behind a floating bar: the list fades out as it reaches the bar and is covered from the
/// bar's middle down, so no row shows through the gap under it.
struct ActionBarScrim: View {
    var body: some View {
        WindowBackground(fadesIn: true)
            .frame(height: 84)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
    }
}

/// A small spinning arc for "working on it", drawn in SwiftUI so it fades and moves with the
/// rest of a row.
///
/// At most 30 frames a second, like `ProgressRing`. A repeating animation redrew it at the
/// display's full rate (120 Hz on ProMotion) for as long as anything was busy, which in the
/// sidebar can be minutes.
struct Spinner: View {
    var size: CGFloat = 12
    var lineWidth: CGFloat = 1.6
    var color: Color = AppTheme.Colors.textSecondary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// One turn takes this long.
    nonisolated static let period: Double = 0.9

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            Circle()
                .trim(from: 0.08, to: 0.78)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(reduceMotion ? 0 : Self.angle(at: context.date)))
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel("In progress")
    }

    /// Where the arc points at `date`, in degrees: one full turn every `period`.
    nonisolated static func angle(at date: Date) -> Double {
        date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period * 360
    }
}

/// For rows that act as buttons: they dim a little while pressed, so a click is felt.
struct PressableRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(AppTheme.Motion.quick, value: configuration.isPressed)
    }
}

/// A calm, full-width notice with an optional action.
struct NoticeBanner: View {
    enum Tone { case info, success, warning }

    let text: String
    var tone: Tone = .info
    var actionTitle: String?
    var action: (() -> Void)?
    var onDismiss: (() -> Void)?

    private var symbol: String {
        switch tone {
        case .info:    "info"
        case .success: "checkmark"
        case .warning: "exclamationmark"
        }
    }

    private var tileTone: IconTile.Tone {
        switch tone {
        case .info:    .neutral
        case .success: .success
        case .warning: .warning
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.s) {
            IconTile(symbolName: symbol, size: 22, tone: tileTone)
            Text(text)
                .font(AppTheme.Typography.callout)
                .foregroundStyle(AppTheme.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: AppTheme.Spacing.xs)
            if let actionTitle, let action {
                // Named here too: a sheet doesn't get the window's button style.
                Button(actionTitle, action: action)
                    .buttonStyle(NeutralButtonStyle())
                    .controlSize(.small)
            }
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppTheme.Colors.textTertiary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
        .card(padding: AppTheme.Spacing.s, radius: AppTheme.Radius.medium + 2)
    }
}

// MARK: - States

/// Centred progress for scanning and cleaning.
struct ProgressPanel: View {
    let title: String
    var detail: String?
    /// nil shows an indeterminate circular arc.
    var progress: Double?
    var cancelTitle = "Stop"
    var onCancel: (() -> Void)?

    var body: some View {
        VStack(spacing: AppTheme.Spacing.xl) {
            ProgressRing(progress: progress)

            VStack(spacing: 6) {
                Text(title)
                    .font(AppTheme.Typography.largeTitle)
                    .multilineTextAlignment(.center)
                if let detail {
                    Text(detail)
                        .font(AppTheme.Typography.body)
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 440)
                        .contentTransition(.opacity)
                }
            }

            if let onCancel {
                Button(cancelTitle, action: onCancel)
                    .stopAction()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The same ring for measured progress and scans whose total is not known yet, drawn in one
/// flat shade of the section's colour.
struct ProgressRing: View {
    let progress: Double?
    var size: CGFloat = 96
    var lineWidth: CGFloat = 9
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.moduleStyle) private var moduleStyle

    var body: some View {
        let stroke = StrokeStyle(lineWidth: lineWidth, lineCap: .round)
        ZStack {
            Circle().stroke(moduleStyle.tint.opacity(0.14), lineWidth: lineWidth)
            if let progress {
                let fraction = min(max(progress, 0), 1)
                Circle()
                    .trim(from: 0, to: max(fraction, 0.02))
                    .stroke(moduleStyle.tint, style: stroke)
                    .rotationEffect(.degrees(-90))
                    .animation(AppTheme.Motion.standard, value: fraction)
                Text("\(Int(fraction * 100))%")
                    .font(.system(size: size * 0.22, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .steadyFigure()
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
                    Circle()
                        .trim(from: 0, to: 0.28)
                        .stroke(moduleStyle.tint, style: stroke)
                        .rotationEffect(.degrees(reduceMotion ? -90 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2 * 360 - 90))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progress")
        .accessibilityValue(progress.map { "\(Int(min(max($0, 0), 1) * 100)) percent" } ?? "In progress")
    }
}

/// Shown when a list has nothing in it.
struct EmptyStateView<Actions: View>: View {
    let symbolName: String
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    init(symbolName: String, title: String, message: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.symbolName = symbolName
        self.title = title
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: AppTheme.Spacing.s) {
            IconTile(symbolName: symbolName, size: 56, tone: .accent)
                .padding(.bottom, AppTheme.Spacing.s)
            Text(title)
                .font(AppTheme.Typography.title)
            Text(message)
                .font(AppTheme.Typography.body)
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            actions
                .padding(.top, AppTheme.Spacing.xs)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(AppTheme.Spacing.xl)
    }
}

/// Hairline between rows inside a card, inset to line up with row text.
struct RowDivider: View {
    var leadingInset: CGFloat = AppTheme.Spacing.m

    var body: some View {
        Rectangle()
            .fill(AppTheme.Colors.separator)
            .frame(height: 1)
            .padding(.leading, leadingInset)
    }
}

// MARK: - Hover

private struct HoverHighlight: ViewModifier {
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background(isHovered ? AppTheme.Colors.hover : .clear)
            .onHover { hovering in
                withAnimation(AppTheme.Motion.quick) { isHovered = hovering }
            }
    }
}

extension View {
    /// A faint wash behind a row while the pointer is over it.
    func hoverHighlight() -> some View {
        modifier(HoverHighlight())
    }

    /// Scroll content that ends above the floating action bar.
    func clearsActionBar() -> some View {
        padding(.bottom, AppTheme.Layout.actionBarClearance)
    }
}

extension NSWorkspace {
    func revealInFinder(_ path: String) {
        selectFile(path, inFileViewerRootedAtPath: "")
    }
}

// MARK: - Layout

/// Lays children out left to right and wraps to a new line when they don't fit, like text.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(rows.count - 1, 0)) * lineSpacing
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let extra = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if extra > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}

// MARK: - Charts

/// A small line chart of recent values, newest on the right.
struct Sparkline: View {
    let values: [Double]
    var minimum: Double = 0
    /// nil scales to the largest value shown.
    var maximum: Double?
    var color: Color
    var capacity = SystemMonitorViewModel.historyLength

    var body: some View {
        GeometryReader { proxy in
            let points = SparklineGeometry.points(values, minimum: minimum, maximum: maximum, capacity: capacity, in: proxy.size)
            ZStack {
                if let first = points.first, let last = points.last {
                    Path { path in
                        path.move(to: CGPoint(x: first.x, y: proxy.size.height))
                        points.forEach { path.addLine(to: $0) }
                        path.addLine(to: CGPoint(x: last.x, y: proxy.size.height))
                        path.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [color.opacity(0.7), color.opacity(0.35)],
                                         startPoint: .top, endPoint: .bottom))
                    Path { path in
                        path.move(to: first)
                        points.dropFirst().forEach { path.addLine(to: $0) }
                    }
                    .stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .background(AppTheme.Colors.tile.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }
}

enum SparklineGeometry {
    /// Points for `values`, right-aligned so the chart fills in from the right as samples arrive.
    static func points(_ values: [Double], minimum: Double, maximum: Double?, capacity: Int, in size: CGSize) -> [CGPoint] {
        guard values.count > 1, size.width > 0 else { return [] }
        let top = max(maximum ?? values.max() ?? 1, minimum + 0.0001)
        let step = size.width / CGFloat(max(capacity - 1, 1))
        let start = size.width - step * CGFloat(values.count - 1)
        return values.enumerated().map { index, value in
            let fraction = min(max((value - minimum) / (top - minimum), 0), 1)
            return CGPoint(x: start + step * CGFloat(index), y: size.height - 2 - (size.height - 4) * CGFloat(fraction))
        }
    }
}
