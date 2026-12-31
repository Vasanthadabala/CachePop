import SwiftUI

/// Static artwork drawn at the header's actual size. The leading half stays quiet
/// for text. Feature pages reuse the contours in their own section color.
struct ScanArtwork: View {
    let style: ModuleStyle

    var body: some View {
        ZStack {
            AppTheme.Colors.card
            LinearGradient(colors: [style.tint.opacity(0.02), style.tint.opacity(0.06), style.tintEnd.opacity(0.25)],
                           startPoint: .leading, endPoint: .trailing)
            contours
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0.38),
                                             .init(color: .white, location: 0.66)],
                                     startPoint: .leading, endPoint: .trailing))
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var contours: some View {
        let sky = style.tintEnd
        let violet = style.tint
        let indigo = style.control
        return Canvas { context, size in
            let w = size.width, h = size.height
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: w * x, y: h * y) }
            func ribbon(from y: CGFloat, via a: CGPoint, _ b: CGPoint, to end: CGFloat,
                        colors: [Color]) {
                var curve = Path()
                curve.move(to: point(0, y))
                curve.addCurve(to: point(1, end), control1: a, control2: b)
                context.stroke(curve, with: .color(.white.opacity(0.22)), lineWidth: 0.8)
                curve.addLine(to: point(1, 1))
                curve.addLine(to: point(0, 1))
                curve.closeSubpath()
                context.fill(curve, with: .linearGradient(Gradient(colors: colors),
                                                          startPoint: point(0.18, 0.9), endPoint: point(1, 0.58)))
            }

            context.opacity = 0.23
            ribbon(from: 1.26, via: point(0.54, 1.2), point(0.62, -0.18), to: 0.44,
                   colors: [.clear, sky.opacity(0.24), .white.opacity(0.14)])
            ribbon(from: 1.22, via: point(0.57, 0.93), point(0.70, 0.23), to: 0.76,
                   colors: [.clear, sky.opacity(0.75), indigo.opacity(0.42)])
            ribbon(from: 1.08, via: point(0.42, 0.54), point(0.57, 1.22), to: 0.31,
                   colors: [.clear, violet.opacity(0.72), .white.opacity(0.42)])
            ribbon(from: 0.95, via: point(0.45, 1.26), point(0.54, 0.20), to: 0.91,
                   colors: [.clear, indigo.opacity(0.65), violet.opacity(0.9)])
            ribbon(from: 1.14, via: point(0.62, 0.5), point(0.51, 1.48), to: 0.51,
                   colors: [.clear, indigo.opacity(0.74), sky.opacity(0.7)])

            // A fan of fine lines, spaced progressively farther apart.
            for index in 0..<12 {
                let t = CGFloat(index * index) / 121
                var line = Path()
                line.move(to: point(0.24, 1.08))
                line.addCurve(to: point(1, 0.78 + 0.32 * t),
                              control1: point(0.50, 0.94 - 0.64 * t), control2: point(0.60, 0.35 + 0.76 * t))
                context.stroke(line, with: .color(.white.opacity(0.18 - t * 0.1)), lineWidth: 0.75)
            }
            let stars = [(0.50, 0.09, 3.0), (0.59, 0.14, 5), (0.58, 0.31, 2),
                         (0.66, 0.82, 4), (0.94, 0.22, 4.5), (0.97, 0.4, 2), (0.91, 0.76, 3)]
            context.opacity = 0.8
            for (x, y, r) in stars {
                let center = point(x, y)
                var path = Path()
                path.move(to: CGPoint(x: center.x, y: center.y - r * 1.3))
                for (dx, dy) in [(r, 0.0), (0.0, r * 1.3), (-r, 0.0), (0.0, -r * 1.3)] {
                    path.addQuadCurve(to: CGPoint(x: center.x + dx, y: center.y + dy), control: center)
                }
                context.fill(path, with: .color(style.tint.opacity(0.45)))
            }
        }
    }
}
