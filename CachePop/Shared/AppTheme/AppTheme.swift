import AppKit
import SwiftUI

/// CachePop's design tokens.
///
/// Quiet surfaces and text, with colour kept for content: each section has its own gradient
/// (`ModuleStyle`) for its icon, figures and primary action, and categories and data keep their
/// identifying hues. Status colours communicate success, warnings and destructive actions.
/// Colours adapt to light and dark appearances.
enum AppTheme {
    /// A compact scale: tight inside cards, a little more between them.
    enum Spacing {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 6
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 20
    }

    enum Radius {
        static let medium: CGFloat = 10
        static let large: CGFloat = 16
        static let bar: CGFloat = 18
        /// The card at the top of a page, on its start page and with its results alike.
        static let hero: CGFloat = 22
    }

    enum Colors {
        /// The fallback accent, for places outside any section (the menu bar panels). Inside
        /// the window, controls take their section's colour from `ModuleStyle.tint`.
        static let accent = Color(nsColor: .systemBlue)

        /// Behind sheets: a soft cool grey, so white cards stand off it; black in dark mode,
        /// like the cards. The main window uses `WindowBackground` instead.
        static let canvas = Color.dynamic(light: 0xF4F5F8, dark: 0x000000)
        /// The main window's background in dark mode, sidebar and pages alike.
        static let darkWindow = Color(nsColor: NSColor(hex: 0x171717, alpha: 1))
        static let sidebarSelection = Color.dynamic(light: 0x000000, lightAlpha: 0.06, dark: 0xFFFFFF, darkAlpha: 0.09)
        /// White in light mode; black in dark mode, on the dark grey window.
        static let card = Color.dynamic(light: 0xFFFFFF, dark: 0x000000)
        /// Raised plates and selections: white in light mode, black in dark mode, like cards.
        static let raised = Color.dynamic(light: 0xFFFFFF, dark: 0x000000)
        static let raisedShadow = Color.dynamic(light: 0x1B2233, lightAlpha: 0.10, dark: 0x000000, darkAlpha: 0.35)
        /// Neutral fill for icon tiles, pills and hover.
        static let tile = Color.dynamic(light: 0x000000, lightAlpha: 0.045, dark: 0xFFFFFF, darkAlpha: 0.07)
        static let hover = Color.dynamic(light: 0x000000, lightAlpha: 0.025, dark: 0xFFFFFF, darkAlpha: 0.035)
        /// Track behind bars and rings.
        static let track = Color.dynamic(light: 0x000000, lightAlpha: 0.07, dark: 0xFFFFFF, darkAlpha: 0.10)
        /// A neutral fill strong enough for a button standing on the bare page.
        static let buttonFill = Color.dynamic(light: 0x000000, lightAlpha: 0.10, dark: 0xFFFFFF, darkAlpha: 0.20)
        /// Ordinary buttons and menus (`NeutralButtonStyle`): macOS's own grey for an inactive window.
        static let neutralButton = Color.dynamic(light: 0x000000, lightAlpha: 0.08, dark: 0xFFFFFF, darkAlpha: 0.075)
        static let neutralButtonPressed = Color.dynamic(light: 0x000000, lightAlpha: 0.15, dark: 0xFFFFFF, darkAlpha: 0.15)
        static let separator = Color.dynamic(light: 0x000000, lightAlpha: 0.07, dark: 0xFFFFFF, darkAlpha: 0.08)
        /// A switch that's off: clear against a white card and a black one.
        static let switchOff = Color.dynamic(light: 0x000000, lightAlpha: 0.16, dark: 0xFFFFFF, darkAlpha: 0.24)

        static let textPrimary = Color(nsColor: .labelColor)
        static let textSecondary = Color(nsColor: .secondaryLabelColor)
        static let textTertiary = Color.dynamic(light: 0x686868, dark: 0xAAAAAA)
    }

    /// Meaning-carrying colours. Never decorative.
    enum Status {
        static let success = Color.dynamic(light: 0x1F9D55, dark: 0x34C77B)
        static let successSoft = Color.dynamic(light: 0x1F9D55, lightAlpha: 0.12, dark: 0x34C77B, darkAlpha: 0.18)
        static let warning = Color.dynamic(light: 0xC8710E, dark: 0xF2A33A)
        static let warningSoft = Color.dynamic(light: 0xE08A1E, lightAlpha: 0.12, dark: 0xF2A33A, darkAlpha: 0.16)
    }

    /// Category colours shared by legends, charts and small identifying icons.
    enum Palette {
        static let red = Hue(.systemRed)
        static let blue = Hue(.systemBlue)
        static let graphite = Hue(NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? 0x808080 : 0x555555, alpha: 1)
        })
        static let green = Hue(.systemGreen)
        static let orange = Hue(.systemOrange)
        static let turquoise = Hue(NSColor(hex: 0x13BFC8, alpha: 1))
        static let violet = Hue(NSColor(hex: 0x6C68EB, alpha: 1))
    }

    enum Typography {
        /// The one big figure on a page: free space, amount found, amount freed.
        static let hero = Font.system(size: 54, weight: .bold, design: .rounded)
        static let heroUnit = Font.system(size: 20, weight: .semibold, design: .rounded)
        /// Figures inside cards and tiles.
        static let figure = Font.system(size: 22, weight: .semibold, design: .rounded)
        /// Hero figures: free space, amount found, amount freed.
        static let display = Font.system(size: 30, weight: .semibold, design: .rounded)
        static let largeTitle = Font.system(size: 20, weight: .semibold)
        static let title = Font.system(size: 17, weight: .semibold)
        static let title2 = Font.system(size: 14, weight: .semibold)
        static let headline = Font.system(size: 13, weight: .semibold)
        static let body = Font.system(size: 13)
        static let callout = Font.system(size: 12)
        static let caption = Font.system(size: 11)
        static let size = Font.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit()
    }

    enum Layout {
        /// The first-launch window, with room for the whole sidebar and each page's bottom bar;
        /// macOS may restore a size the user chose later.
        static let defaultWindowSize = CGSize(width: 1100, height: 760)
        /// The smallest window: its height fits every sidebar row, Settings and the disk card, with
        /// about 12 pt to spare. Another sidebar row (38 pt) needs this taller. A window macOS
        /// restores smaller grows to it.
        static let minimumWindowSize = CGSize(width: 940, height: 720)
        /// Space between the window's edges and a page's content, the same on every page.
        static let pageGutter: CGFloat = 20
        /// Space between the page bar and a page's first card, the same on every page, so the top
        /// card doesn't move when a start page gives way to its results.
        static let pageTop: CGFloat = 16
        /// Space left under scrolling content for the floating action bar.
        static let actionBarClearance: CGFloat = 68
        /// Icons and tiles at the start of list rows.
        static let rowIcon: CGFloat = 24
    }

    enum Motion {
        static let quick = Animation.easeOut(duration: 0.18)
        static let standard = Animation.spring(response: 0.38, dampingFraction: 0.86)
    }
}

/// A category colour: `solid` for icon tiles and chart parts, `wash` for a faint tint.
struct Hue: Equatable {
    let solid: Color

    init(_ color: NSColor) {
        self.solid = Color(nsColor: color)
    }

    var wash: Color { solid.opacity(0.12) }
}

extension Color {
    /// A colour with separate light and dark values that follows the window's appearance.
    /// Nonisolated because AppKit resolves dynamic colours on whatever thread is drawing.
    nonisolated static func dynamic(light: UInt, lightAlpha: Double = 1, dark: UInt, darkAlpha: Double = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { @Sendable appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }
}

nonisolated extension NSColor {
    convenience init(hex: UInt, alpha: Double) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

extension View {
    /// The one primary action on a screen. It takes the section's colour from the tint.
    func primaryAction() -> some View {
        buttonStyle(ProminentButtonStyle())
            .controlSize(.large)
    }

    /// A secondary action next to the primary one: an ordinary button, a size up.
    func secondaryAction() -> some View {
        buttonStyle(NeutralButtonStyle())
            .controlSize(.large)
    }

    /// The text colour instead of the section's, for controls macOS tints (icon-only menus).
    func neutralTint() -> some View {
        tint(AppTheme.Colors.textPrimary)
    }

    /// A menu drawn like `NeutralButtonStyle`. macOS's own menu button takes the section's colour
    /// and changes with the window's state, so the grey is drawn behind a borderless one. `isLarge`
    /// is a capsule, for a menu beside a page's main button.
    func neutralMenu(isLarge: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: isLarge ? 15 : 7, style: .continuous)
        return menuStyle(.borderlessButton)
            .neutralTint()
            .padding(.horizontal, isLarge ? 14 : 10)
            .frame(minHeight: isLarge ? 30 : 24)
            .background(shape.fill(AppTheme.Colors.neutralButton))
            .contentShape(shape)
    }

    /// Stops a scan or a clean. Often the only button on the screen, so it has to be easy to
    /// find: a neutral capsule that stands out from the page in both appearances.
    func stopAction() -> some View {
        buttonStyle(StopButtonStyle())
    }

    /// The surface of a bar that floats over scrolling content: Liquid Glass, which belongs to
    /// controls above content rather than to the content itself.
    func floatingBar(radius: CGFloat = AppTheme.Radius.bar) -> some View {
        modifier(FloatingBarSurface(radius: radius))
    }

    /// A grouped surface: a card with no edge, white in light mode. Floating controls are the
    /// same colour, with a shadow.
    func card(padding: CGFloat = 0, radius: CGFloat = AppTheme.Radius.large, raised: Bool = false) -> some View {
        self
            .padding(padding)
            .background {
                // Even a clear shadow is blurred, so only raised cards have one.
                let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
                if raised {
                    shape.fill(AppTheme.Colors.card)
                        .shadow(color: AppTheme.Colors.raisedShadow, radius: 12, y: 4)
                } else {
                    shape.fill(AppTheme.Colors.card)
                }
            }
    }
}

private struct FloatingBarSurface: ViewModifier {
    let radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.card(radius: radius, raised: true)
        } else {
            content
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .shadow(color: AppTheme.Colors.raisedShadow, radius: 14, y: 5)
        }
    }
}

/// The app's ordinary button: a grey capsule with the text colour on it, white in dark mode.
/// It's drawn here because macOS's own bordered button takes the section's colour and turns
/// darker while the window is active; this one looks the same either way. Every button that
/// doesn't choose a style gets it (see `RootView`). Main actions set their own style
/// (`primaryAction()`, `CapsuleButtonStyle`), so only they carry the section's colour.
struct NeutralButtonStyle: ButtonStyle {
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let metrics = ButtonMetrics.of(controlSize)
        let shape = RoundedRectangle(cornerRadius: metrics.radius, style: .continuous)
        return configuration.label
            .font(.system(size: metrics.fontSize))
            .foregroundStyle(configuration.role == .destructive ? Color(nsColor: .systemRed) : AppTheme.Colors.textPrimary)
            .lineLimit(1)
            .padding(.horizontal, metrics.horizontal)
            .frame(minHeight: metrics.height)
            .background(shape.fill(configuration.isPressed ? AppTheme.Colors.neutralButtonPressed : AppTheme.Colors.neutralButton))
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.45)
    }
}

/// The main action in a sheet or a bar: filled in the view's tint (the section's colour) with
/// white text. Drawn here because macOS's own prominent button goes grey whenever the window
/// isn't in front, so the one button that matters looked switched off; this one looks the same
/// either way, like `NeutralButtonStyle`. Disabled, it's that neutral grey, dimmed, so it doesn't
/// read as a choice.
struct ProminentButtonStyle: ButtonStyle {
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let metrics = ButtonMetrics.of(controlSize)
        let shape = RoundedRectangle(cornerRadius: metrics.radius, style: .continuous)
        return configuration.label
            .font(.system(size: metrics.fontSize, weight: .semibold))
            .foregroundStyle(isEnabled ? Color.white : AppTheme.Colors.textPrimary)
            .lineLimit(1)
            .padding(.horizontal, metrics.horizontal)
            .frame(minHeight: metrics.height)
            .background {
                if isEnabled {
                    shape.fill(configuration.role == .destructive ? AnyShapeStyle(Color(nsColor: .systemRed)) : AnyShapeStyle(.tint))
                        .overlay(shape.fill(.black.opacity(configuration.isPressed ? 0.14 : 0)))
                } else {
                    shape.fill(AppTheme.Colors.neutralButton)
                }
            }
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.45)
    }
}

/// The app's switch: filled in the view's tint while on. Drawn here for the same reason as the
/// buttons: macOS's own loses its colour whenever the window isn't in front, so one that's on
/// looked off. VoiceOver and UI tests still find macOS's switch.
struct TintedSwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            Capsule()
                .fill(configuration.isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(AppTheme.Colors.switchOff))
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle()
                        .fill(.white)
                        .shadow(color: .black.opacity(0.22), radius: 1, y: 0.5)
                        .padding(2)
                }
                .frame(width: 34, height: 20)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .animation(AppTheme.Motion.quick, value: configuration.isOn)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
        }
    }
}

/// macOS's own sizes for a bordered button, shared by the app's two button styles.
private struct ButtonMetrics {
    let fontSize: CGFloat
    let horizontal: CGFloat
    let height: CGFloat
    let radius: CGFloat

    static func of(_ size: ControlSize) -> ButtonMetrics {
        switch size {
        case .mini: ButtonMetrics(fontSize: 10, horizontal: 7, height: 16, radius: 5)
        case .small: ButtonMetrics(fontSize: 11, horizontal: 9, height: 20, radius: 6)
        case .large, .extraLarge: ButtonMetrics(fontSize: 13, horizontal: 14, height: 28, radius: 14)
        default: ButtonMetrics(fontSize: 13, horizontal: 11, height: 24, radius: 7)
        }
    }
}

/// The main window's background, sidebar and pages alike. In light mode it's macOS's own
/// sidebar material, which takes a little colour from what's behind the window (macOS draws it
/// solid under Reduce Transparency); in dark mode it's a dark grey, with black cards on it.
struct WindowBackground: View {
    /// Clear at the top, solid from a little over halfway down: for the strip over the bottom
    /// of a list, so the rows fade out and are covered.
    var fadesIn = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if colorScheme == .dark {
                if fadesIn {
                    LinearGradient(
                        stops: [.init(color: AppTheme.Colors.darkWindow.opacity(0), location: 0),
                                .init(color: AppTheme.Colors.darkWindow, location: 0.55)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else {
                    AppTheme.Colors.darkWindow
                }
            } else {
                WindowMaterial(fadesIn: fadesIn)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// The light-mode material. It hides whatever the window draws under it, so a strip of it over
/// a list covers the rows there. Clicks and scrolling go through it to what's underneath.
private struct WindowMaterial: NSViewRepresentable {
    var fadesIn: Bool

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = PassThroughEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        if fadesIn { view.maskImage = Self.fadeMask }
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}

    /// Stretched to the view, so its height doesn't matter.
    private static let fadeMask: NSImage = {
        let image = NSImage(size: NSSize(width: 1, height: 100), flipped: false) { rect in
            NSGradient(colorsAndLocations: (.black, 0), (.black, 0.45), (.clear, 1))?.draw(in: rect, angle: 90)
            return true
        }
        image.resizingMode = .stretch
        return image
    }()

    private final class PassThroughEffectView: NSVisualEffectView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// MARK: - Section colour

/// A section's own colour. `gradient` fills its icon tile, always with white on top; buttons and
/// checkboxes take one flat shade, `control`; `tint` colours figures, rings and selection drawn
/// on the page, and is lighter in dark mode so it stays readable there.
nonisolated struct ModuleStyle: Equatable, Sendable {
    let start: Color
    let end: Color
    let tint: Color
    let tintEnd: Color
    /// A light shade of the colour, the same in both appearances: the second part of a bar
    /// whose first part is `control`.
    let light: Color

    init(start: UInt, end: UInt, darkStart: UInt, darkEnd: UInt) {
        self.start = Color(nsColor: NSColor(hex: start, alpha: 1))
        self.end = Color(nsColor: NSColor(hex: end, alpha: 1))
        light = Color(nsColor: NSColor(hex: darkEnd, alpha: 1))
        tint = .dynamic(light: start, dark: darkStart)
        tintEnd = .dynamic(light: end, dark: darkEnd)
    }

    /// For icon tiles.
    var gradient: LinearGradient {
        LinearGradient(colors: [start, end], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// A faint tint behind an icon or a selected row.
    var wash: Color { tint.opacity(0.13) }

    /// For controls with a white label or tick (prominent buttons, checkboxes): the gradient's
    /// dark start in both appearances, where the lighter dark-mode `tint` would wash the white out.
    var control: Color { start }
}

extension AppTheme {
    /// One style per section. Gradient starts are dark enough for white text and glyphs.
    nonisolated enum Modules {
        /// The app's main colour: the page it opens on, the disk bar in the sidebar and the menu
        /// bar panels all use it.
        static let smartScan = ModuleStyle(start: 0x2466EA, end: 0x4F8DFF, darkStart: 0x6A9DFF, darkEnd: 0x98BDFF)
        static let cleanUp = ModuleStyle(start: 0x0B8F63, end: 0x0FA98F, darkStart: 0x34D399, darkEnd: 0x4FE3C8)
        static let largeFiles = ModuleStyle(start: 0xD9600C, end: 0xF08A24, darkStart: 0xFF9A4D, darkEnd: 0xFFC062)
        static let duplicates = ModuleStyle(start: 0x0C8A80, end: 0x1EB3A2, darkStart: 0x3BD1BF, darkEnd: 0x7CE5D6)
        static let organize = ModuleStyle(start: 0x4C8C16, end: 0x7DB52B, darkStart: 0x9AD35C, darkEnd: 0xC3EB8E)
        static let photos = ModuleStyle(start: 0xDB3E7A, end: 0xF46B63, darkStart: 0xFF6FA3, darkEnd: 0xFF9488)
        static let diskUsage = ModuleStyle(start: 0x8A40D6, end: 0xCC49B4, darkStart: 0xB682F7, darkEnd: 0xEE86D6)
        static let apps = ModuleStyle(start: 0x5856F0, end: 0xA259F7, darkStart: 0x8E8CFF, darkEnd: 0xC29BFF)
        static let loginItems = ModuleStyle(start: 0xB87A00, end: 0xD99A1C, darkStart: 0xF2B844, darkEnd: 0xFFD772)
        static let maintenance = ModuleStyle(start: 0x0A8FB8, end: 0x2FB4DE, darkStart: 0x46C8F0, darkEnd: 0x82DCF7)
        static let systemMonitor = ModuleStyle(start: 0x4F6077, end: 0x7B8DA6, darkStart: 0x93A4BB, darkEnd: 0xB9C5D6)
        static let settings = ModuleStyle(start: 0x646B78, end: 0x8F96A3, darkStart: 0xA3A9B5, darkEnd: 0xC9CDD6)

        /// The section colours in an order where neighbours differ clearly, for a run of icons
        /// that each take their own.
        static let iconCycle = [smartScan, largeFiles, cleanUp, photos, apps, loginItems, maintenance, diskUsage]

        /// The colour of the icon at `index` in a run on a page drawn in `style`: the first
        /// takes the page's own colour and the rest go round the cycle from there.
        static func iconStyle(at index: Int, on style: ModuleStyle) -> ModuleStyle {
            let first = iconCycle.firstIndex(of: style) ?? 0
            return iconCycle[(first + index) % iconCycle.count]
        }
    }
}

extension EnvironmentValues {
    /// The colour of the section a view is in. Set once on the window's detail area.
    @Entry var moduleStyle: ModuleStyle = AppTheme.Modules.smartScan
}

/// The section's colour, washed faintly across the top of the window's detail area over
/// `WindowBackground`. Still, and drawn once: it sits behind pages that redraw every second.
struct ModuleBackdrop: View {
    let style: ModuleStyle
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if !reduceTransparency {
            LinearGradient(
                stops: [
                    .init(color: style.tint.opacity(0.16), location: 0),
                    .init(color: style.tintEnd.opacity(0.07), location: 0.45),
                    .init(color: style.tint.opacity(0), location: 1)
                ],
                startPoint: .topLeading,
                endPoint: .bottom
            )
            .frame(height: 300)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea()
            .accessibilityHidden(true)
        }
    }
}
