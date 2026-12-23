// Licensed under GPL-3.0. See LICENSE.
import AppKit
import Testing
import WebKit
@testable import NookWeb

@MainActor
struct PageHostTests {
    /// WebKit adds the docked inspector beside the page, in the page's superview.
    @Test func dockedInspectorStaysWithThePage() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let caller = try fixture.tabs.startAgentCaller(id: "inspector", name: "Inspector", logins: nil)
        let id = try #require(await fixture.tabs.openAgentTab(URL(string: "about:blank")!, for: caller))
        let session = try #require(fixture.tabs.session(for: id))
        let page = try #require(session.webView)

        let window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 1200, height: 900),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let container = try #require(window.contentView)
        func place() -> PageHostView {
            let host = session.pageHost(for: page)
            if host.superview !== container { container.addSubview(host) }
            host.frame = container.bounds
            host.autoresizingMask = [.width, .height]
            host.holdPage()
            return host
        }
        let host = place()
        #expect(page.frame == container.bounds)
        window.orderBack(nil)
        try #require(await session.waitForLoad(timeout: .seconds(3), startGrace: .milliseconds(100)))

        let inspector = try #require(page.perform(NSSelectorFromString("_inspector"))?.takeUnretainedValue() as? NSObject)
        inspector.perform(NSSelectorFromString("show"))
        inspector.perform(NSSelectorFromString("attach"))
        defer { inspector.perform(NSSelectorFromString("close")) }
        // Docked once WebKit has shortened the page to make room.
        for _ in 0..<200 where host.subviews.count < 2 || page.frame == host.bounds {
            try await Task.sleep(for: .milliseconds(50))
        }
        let docked = try #require(host.subviews.first { $0 !== page })
        #expect(container.subviews == [host])

        // Another compositor pass, then a switch to another tab and back.
        #expect(place() === host)
        #expect(docked.superview === host)
        host.removeFromSuperview()
        #expect(place() === host)
        #expect(docked.superview === host)
        #expect(page.superview === host)

        window.setContentSize(NSSize(width: 1000, height: 800))
        try await Task.sleep(for: .milliseconds(200))
        #expect(docked.superview === host)
        #expect(page.frame.union(docked.frame) == host.bounds)
        #expect(page.frame.intersection(docked.frame).isEmpty)

        // Peek or an agent takes the page; the compositor gets it back without the old inspector.
        let other = NSView(frame: container.bounds)
        other.addSubview(page)
        #expect(place() === host)
        #expect(host.subviews == [page])
        #expect(page.frame == host.bounds)
    }
}
