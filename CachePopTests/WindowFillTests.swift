import AppKit
import Testing
@testable import CachePop

/// A double-click on the window's top strip fills the screen, and another shrinks it back to the
/// default size where it was.
@MainActor
@Suite(.enabled(if: NSScreen.main != nil))
struct WindowFillTests {
    private func window(_ frame: NSRect) -> NSWindow {
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.setFrame(frame, display: false)
        return window
    }

    private var area: NSRect { NSScreen.main!.visibleFrame }

    @Test func fillsTheScreenThenShrinksBackToTheDefaultSizeInPlace() {
        let size = AppTheme.Layout.defaultWindowSize
        let start = NSRect(x: area.minX + 40, y: area.maxY - 40 - size.height, width: size.width, height: size.height)
        let window = window(start)

        WindowFill.toggle(window)
        #expect(window.frame == area)
        #expect(WindowFill.isFilling(window.frame, area))

        WindowFill.toggle(window)
        #expect(window.frame == start)
        #expect(!WindowFill.isFilling(window.frame, area))
    }

    @Test func aResizedWindowShrinksToTheDefaultSizeNotItsOldSize() {
        let start = NSRect(x: area.minX + 20, y: area.maxY - 20 - 740, width: 960, height: 740)
        let window = window(start)

        WindowFill.toggle(window)
        WindowFill.toggle(window)

        #expect(window.frame.size == AppTheme.Layout.defaultWindowSize)
        #expect(window.frame.minX == start.minX)
        #expect(window.frame.maxY == start.maxY)
        #expect(area.contains(window.frame))
    }

    @Test func aWindowThatStartedFullShrinksToTheMiddleOfTheScreen() {
        let window = window(area)

        WindowFill.toggle(window)

        #expect(window.frame.size == AppTheme.Layout.defaultWindowSize)
        #expect(abs(window.frame.midX - area.midX) <= 1)
        #expect(abs(window.frame.midY - area.midY) <= 1)
    }
}
