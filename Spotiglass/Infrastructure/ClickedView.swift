import AppKit

/// The view under a mouse event. The sidebar and every song list watch the window's clicks, and
/// each asks what was hit: that goes through the whole window, about half a millisecond a time, and
/// all of them ask before the click reaches anything. So one event is looked up once (#675).
@MainActor
enum ClickedView {
    private static var lastEvent: NSEvent?
    private static weak var lastView: NSView?

    static func under(_ event: NSEvent) -> NSView? {
        if event !== lastEvent {
            lastEvent = event
            lastView = event.window?.contentView?.hitTest(event.locationInWindow)
        }
        return lastView
    }
}
