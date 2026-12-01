import AppKit
import CoreText

/// Draws a menu bar item's reading into one small Retina bitmap.
///
/// Readings change every second, all day. Drawn with SwiftUI's `ImageRenderer`, four of them
/// kept about 60 MB in use and took several times the CPU, so they're drawn directly instead.
/// The origin is at the bottom left.
@MainActor
struct MenuBarCanvas {
    enum Alignment { case leading, center, trailing }

    /// An SF Symbol, tinted and drawn once: drawing one from scratch parses its artwork again.
    struct Symbol {
        let image: CGImage
        let size: CGSize

        init?(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .white) {
            let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
            guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration),
                  let context = MenuBarCanvas.context(size: symbol.size) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            // Menu bar readings look the same in light and dark mode.
            (NSAppearance(named: .aqua) ?? .currentDrawing()).performAsCurrentDrawingAppearance {
                symbol.draw(in: CGRect(origin: .zero, size: symbol.size))
            }
            NSGraphicsContext.restoreGraphicsState()
            guard let image = context.makeImage() else { return nil }
            self.image = image
            self.size = symbol.size
        }
    }

    static let scale: CGFloat = 2

    let size: CGSize
    private let context: CGContext

    /// Where a single line or symbol is centered: half a point above the middle.
    var center: CGPoint { CGPoint(x: size.width / 2, y: size.height / 2 + 0.5) }

    /// The image for an item `width` points wide, with the height and side insets every item shares.
    static func image(width: CGFloat, draw: (MenuBarCanvas) -> Void) -> NSImage {
        let size = CGSize(width: MenuBarItemLayout.contentWidth(for: width), height: MenuBarItemLayout.height)
        guard let context = context(size: size) else { return NSImage(size: size) }
        draw(MenuBarCanvas(size: size, context: context))
        guard let bitmap = context.makeImage() else { return NSImage(size: size) }
        let image = NSImage(cgImage: bitmap, size: size)
        image.isTemplate = false
        return image
    }

    /// One line of white text, centered vertically in `rect` and made smaller if it's too wide.
    func text(_ string: String, size fontSize: CGFloat, weight: NSFont.Weight, opacity: CGFloat = 1,
              in rect: CGRect, alignment: Alignment = .center) {
        guard !string.isEmpty, rect.width > 0 else { return }
        var ascent: CGFloat = 0, descent: CGFloat = 0
        var line = Self.line(string, size: fontSize, weight: weight, opacity: opacity)
        var width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        if width > rect.width {
            line = Self.line(string, size: max(1, fontSize * rect.width / width), weight: weight, opacity: opacity)
            width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        }
        let x = switch alignment {
        case .leading: rect.minX
        case .center: rect.midX - width / 2
        case .trailing: rect.maxX - width
        }
        // Baselines sit on whole pixels, as SwiftUI places them, so digits stay sharp.
        let baseline = rect.midY - (ascent - descent) / 2
        context.textPosition = CGPoint(x: x, y: (baseline * Self.scale).rounded(.up) / Self.scale)
        CTLineDraw(line, context)
    }

    /// `symbol` at its own size, centered on `center`.
    func symbol(_ symbol: Symbol?, at center: CGPoint) {
        guard let symbol else { return }
        // Whole pixels keep the symbol as sharp as it was drawn.
        let x = ((center.x - symbol.size.width / 2) * Self.scale).rounded() / Self.scale
        let y = ((center.y - symbol.size.height / 2) * Self.scale).rounded(.up) / Self.scale
        let drawn = CGSize(width: CGFloat(symbol.image.width) / Self.scale, height: CGFloat(symbol.image.height) / Self.scale)
        context.draw(symbol.image, in: CGRect(origin: CGPoint(x: x, y: y), size: drawn))
    }

    /// How wide `string` is on one line, with digits that all take the same width.
    static func width(of string: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line(string, size: size, weight: weight, opacity: 1), nil, nil, nil))
    }

    private static func line(_ string: String, size: CGFloat, weight: NSFont.Weight, opacity: CGFloat) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: opacity)
        ]))
    }

    private static func context(size: CGSize) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int((size.width * scale).rounded(.up)),
                                      height: Int((size.height * scale).rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        return context
    }
}
