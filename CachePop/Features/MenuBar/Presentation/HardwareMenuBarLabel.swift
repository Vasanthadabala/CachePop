import AppKit

@MainActor
enum HardwareMenuBarLabel {
    private static let sensors = MenuBarCanvas.Symbol("waveform.path.ecg", size: 15, weight: .medium)
    // The same colors as Metric.outgoing and Metric.incoming.
    private static let upArrow = MenuBarCanvas.Symbol("arrow.up", size: 7, weight: .medium, color: .systemRed)
    private static let downArrow = MenuBarCanvas.Symbol("arrow.down", size: 7, weight: .medium, color: .systemBlue)

    static func sensorsImage() -> NSImage {
        MenuBarCanvas.image(width: MenuBarItemLayout.compactWidth) { canvas in
            canvas.symbol(sensors, at: canvas.center)
        }
    }

    static func networkImage(upload: String, download: String) -> NSImage {
        MenuBarCanvas.image(width: MenuBarItemLayout.compactWidth) { canvas in
            draw(upload, arrow: upArrow, at: 11, on: canvas)
            draw(download, arrow: downArrow, at: 1.5, on: canvas)
        }
    }

    /// One row, 9.5 points high from `y`: the arrow, the amount, then its unit in a fixed column.
    private static func draw(_ value: String, arrow: MenuBarCanvas.Symbol?, at y: CGFloat, on canvas: MenuBarCanvas) {
        let parts = value.dropFirst().split(whereSeparator: \.isWhitespace)
        let amount = parts.first.map(String.init) ?? "—"
        let unit = parts.dropFirst().joined(separator: " ")
        let height: CGFloat = 9.5, arrowWidth: CGFloat = 6, unitWidth: CGFloat = 18, spacing: CGFloat = 1.5
        canvas.symbol(arrow, at: CGPoint(x: arrowWidth / 2, y: y + height / 2))
        let amountX = arrowWidth + spacing
        let unitX = canvas.size.width - unitWidth
        canvas.text(amount, size: 9, weight: .medium,
                    in: CGRect(x: amountX, y: y, width: unitX - spacing - amountX, height: height), alignment: .trailing)
        canvas.text(unit, size: 7.5, weight: .regular, opacity: 0.85,
                    in: CGRect(x: unitX, y: y, width: unitWidth, height: height), alignment: .leading)
    }

    static func batteryImage(percent: Int?, isCharging: Bool, isPluggedIn: Bool = false) -> NSImage {
        BatteryMenuBarIcon.image(percent: percent, showsBolt: isCharging || isPluggedIn)
    }
}
