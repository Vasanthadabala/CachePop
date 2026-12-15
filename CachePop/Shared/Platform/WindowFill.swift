import AppKit
import SwiftUI

/// What a double-click on the window's top strip does: fill the screen, and again to shrink back
/// to the default size where the window was. A Mac set to minimize or do nothing on a title-bar
/// double-click (Desktop & Dock settings) gets that instead.
@MainActor
enum WindowFill {
    /// Where the window was before it last filled the screen, so it shrinks back in place.
    private static var placeBeforeFilling: (window: ObjectIdentifier, frame: NSRect)?

    static func doubleClicked(_ window: NSWindow) {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": window.miniaturize(nil)
        case "None": break
        default: toggle(window)
        }
    }

    static func toggle(_ window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen),
              let area = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let frame = isFilling(window.frame, area) ? shrunk(window, in: area) : area
        placeBeforeFilling = frame == area ? (ObjectIdentifier(window), window.frame) : nil
        let animates = window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        window.setFrame(frame, display: true, animate: animates)
    }

    /// Fills the screen, give or take a point or two of rounding.
    static func isFilling(_ frame: NSRect, _ area: NSRect) -> Bool {
        frame.width >= area.width - 2 && frame.height >= area.height - 2
    }

    /// The default size, its top-left corner where the window was before it filled the screen,
    /// or in the middle of the screen if it wasn't seen smaller. Always on the screen.
    private static func shrunk(_ window: NSWindow, in area: NSRect) -> NSRect {
        let size = AppTheme.Layout.defaultWindowSize
        let width = min(size.width, area.width), height = min(size.height, area.height)
        var frame = NSRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
        if let place = placeBeforeFilling, place.window == ObjectIdentifier(window), area.intersects(place.frame) {
            frame.origin = NSPoint(x: place.frame.minX, y: place.frame.maxY - height)
        }
        frame.origin.x = min(max(frame.minX, area.minX), area.maxX - width)
        frame.origin.y = min(max(frame.minY, area.minY), area.maxY - height)
        return frame
    }
}

extension View {
    /// Double-clicking here fills the screen or shrinks the window back, like a title bar.
    func fillsWindowOnDoubleClick() -> some View {
        simultaneousGesture(TapGesture(count: 2).onEnded {
            if let window = NSApp.currentEvent?.window ?? NSApp.keyWindow {
                WindowFill.doubleClicked(window)
            }
        })
    }
}
