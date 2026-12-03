// Licensed under GPL-3.0. See LICENSE.
// swiftc Packages/NookUI/Sources/NookUI/HoverTracking.swift scripts/tests/HoverTrackingSuspendCheck.swift -o /tmp/nook-hover-suspend && /tmp/nook-hover-suspend
//
//  A hover view under a covering layer (Peek) must report no hover while suspended, drop the
//  hover it had, and pick the pointer up again when the layer lifts. The window is never shown:
//  it is placed around wherever the pointer already is.

import AppKit

@main
struct HoverTrackingSuspendCheck {
    @MainActor static func main() {
        _ = NSApplication.shared
        let mouse = NSEvent.mouseLocation
        let window = NSWindow(contentRect: NSRect(x: mouse.x - 100, y: mouse.y - 100, width: 200, height: 200),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = HoverTrackingNSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        view.always = true
        var events: [Bool] = []
        view.onHover = { events.append($0) }

        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        func entered() {
            view.mouseEntered(with: NSEvent.enterExitEvent(with: .mouseEntered, location: NSPoint(x: 100, y: 100), modifierFlags: [], timestamp: 0,
                                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!)
        }

        window.contentView?.addSubview(view)
        settle()
        guard events == [true] else {
            fatalError("the pointer no longer counts as inside the unshown window, so the check proves nothing: \(events)")
        }

        view.suspended = true
        settle()
        precondition(events == [true, false], "suspending must drop the hover: \(events)")
        entered()
        settle()
        precondition(events == [true, false], "a suspended view took a mouse-entered: \(events)")

        view.suspended = false
        settle()
        precondition(events == [true, false, true], "lifting the suspension must find the pointer again: \(events)")

        // Suspended from the start, as a row created under Peek is.
        let covered = HoverTrackingNSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        covered.always = true
        covered.suspended = true
        var coveredEvents: [Bool] = []
        covered.onHover = { coveredEvents.append($0) }
        window.contentView?.addSubview(covered)
        settle()
        precondition(coveredEvents.isEmpty, "a view created suspended reported hover: \(coveredEvents)")
        print("HoverTrackingSuspendCheck ok")
    }
}
