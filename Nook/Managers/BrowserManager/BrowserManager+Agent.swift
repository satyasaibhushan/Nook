// Licensed under GPL-3.0. See LICENSE.
//
//  BrowserManager+Agent.swift
//  Nook
//
//  Keeps DevMCP agents' pages rendering while the person looks at another space. WebKit treats
//  a page outside any window as hidden (no rendering, 1 Hz timers), so agent pages sit in a
//  browser window, in a view placed outside the window's content area: nothing draws, no
//  tracking area or click reaches them, and WebKit still counts them visible. After 30 s with
//  no call from its caller a page leaves the window, so an idle one costs what a background
//  tab does.
//

import AppKit
import WebKit
import NookWeb

extension BrowserManager {
    private static let agentIdleDelay: Duration = .seconds(30)
    /// How long after parking a caller's tabs are closed.
    private static let agentCloseDelay: Duration = .seconds(30 * 60)

    func installAgentPageHost() {
        tabs.onAgentPage = { [weak self] session in
            guard let self, let caller = self.tabs.agentCaller(owning: session.itemID),
                  !caller.isParked || caller.callsInFlight > 0 else { return }
            caller.isParked = false
            self.hostAgentPage(session)
            self.scheduleAgentIdle(caller)
        }
    }

    /// `caller`'s page in `tab`, else its current one, loaded, in a window and counted as used.
    /// Nil while it has no tab; throws when the tab's page cannot be made.
    func agentWebView(for caller: AgentCaller, tab: UUID? = nil) throws -> WKWebView? {
        guard let id = tab ?? tabs.agentCurrentTab(of: caller) else { return nil }
        guard let session = tabs.ensureSession(for: id) else { throw AgentPageError.noPage }
        session.loadWebViewIfNeeded()
        guard let view = session.webView else { throw AgentPageError.noPage }
        compositorManager.markTabAccessed(id)
        caller.isParked = false
        hostAgentPage(session)
        scheduleAgentIdle(caller)
        return view
    }

    /// An existing window can host an agent page even when it is occluded. A minimized or
    /// ordered-out window cannot, and a private window must never host the Agent space.
    private func agentHostWindows() -> [NSWindow] {
        guard let registry = windowRegistry else { return [] }
        let preferred = registry.mostRecentRegularWindow?.window
        let others = registry.windows.values.filter { !$0.isIncognito }.compactMap(\.window)
        return ([preferred].compactMap { $0 } + others.filter { $0 !== preferred })
            .filter { $0.isVisible && !$0.isMiniaturized && $0.contentView != nil }
    }

    /// Leaves compositor-owned views alone. Only the offscreen host can be moved by an agent.
    func hostAgentPage(_ session: PageSession) {
        guard let view = session.webView else { return }
        let windows = agentHostWindows()
        let viewport = tabs.agentCaller(owning: session.itemID)?.viewport
        if let current = view.window {
            guard let host = view.superview as? AgentPageHostView else { return }
            if windows.contains(where: { $0 === current }) || windows.isEmpty {
                Self.size(view, in: host, to: viewport)
                return
            }
        }
        guard let content = windows.first?.contentView else { return }
        Self.attach(view, to: content, viewport: viewport)
    }

    /// Re-enter WebKit's window lifecycle on the same view. Prefer another eligible window
    /// when available. The offscreen host cannot take input and no window is ordered or activated.
    func recoverAgentRendering(_ session: PageSession) -> Bool {
        guard let view = session.webView, let caller = tabs.agentCaller(owning: session.itemID),
              view.superview is AgentPageHostView || view.superview == nil else { return false }
        let windows = agentHostWindows()
        let window = windows.first(where: { $0 !== view.window }) ?? windows.first
        guard let content = window?.contentView else { return false }
        Self.attach(view, to: content, viewport: caller.viewport)
        return true
    }

    private static func attach(_ view: WKWebView, to content: NSView, viewport: CGSize?) {
        let host = content.subviews.first { $0 is AgentPageHostView } ?? {
            let host = AgentPageHostView(frame: content.bounds.offsetBy(dx: -AgentPageHostView.offset, dy: 0))
            host.autoresizingMask = [.width, .height]
            host.alphaValue = 0
            // Clipped and outside the content area, so its visible rect, and every tracking area
            // in it, is empty.
            host.clipsToBounds = true
            content.addSubview(host, positioned: .below, relativeTo: nil)
            return host
        }()
        view.removeFromSuperview()
        host.addSubview(view)
        Self.size(view, in: host, to: viewport)
    }

    /// Resizes `caller`'s hosted pages to its viewport. False when a window shows the Agent
    /// space, whose pages keep that window's size.
    @discardableResult
    func applyAgentViewport(_ caller: AgentCaller) -> Bool {
        var hosted = true
        for id in tabs.agentTabs(of: caller) {
            guard let view = tabs.session(for: id)?.webView, view.window != nil else { continue }
            if let host = view.superview as? AgentPageHostView { Self.size(view, in: host, to: caller.viewport) } else { hosted = false }
        }
        return hosted
    }

    private static func size(_ view: NSView, in host: NSView, to viewport: CGSize?) {
        if let viewport {
            view.autoresizingMask = []
            view.frame = CGRect(origin: .zero, size: viewport)
        } else {
            view.frame = host.bounds
            view.autoresizingMask = [.width, .height]
        }
    }

    /// Takes `caller`'s pages out of the host once it has made no call for `agentIdleDelay`, and
    /// closes its tabs `agentCloseDelay` later unless a window shows the Agent space or a tab is
    /// handed to the person. A detached caller ends with its tabs.
    private func scheduleAgentIdle(_ caller: AgentCaller) {
        caller.idleTask?.cancel()
        caller.idleTask = Task { @MainActor [weak self, weak caller] in
            repeat {
                try? await Task.sleep(for: Self.agentIdleDelay)
                if Task.isCancelled { return }
            } while caller?.callsInFlight ?? 0 > 0
            guard let self, let caller else { return }
            caller.isParked = true
            for id in self.tabs.agentTabs(of: caller) {
                if let view = self.tabs.session(for: id)?.webView, view.superview is AgentPageHostView {
                    view.removeFromSuperview()
                }
            }
            try? await Task.sleep(for: Self.agentCloseDelay)
            if Task.isCancelled { return }
            guard caller.callsInFlight == 0, self.tabs.agentHandoffs(of: caller).isEmpty,
                  !self.tabs.regularWindows.contains(where: { $0.spaceID == self.tabs.agentSpaceID }) else { return }
            self.tabs.closeAgentTabs(of: caller)
            if caller.isDetached { self.tabs.endAgentCaller(caller.id) }
        }
    }
}

enum AgentPageError: LocalizedError {
    case noPage
    var errorDescription: String? { "The agent's tab has no page" }
}

/// Holds agent pages out of sight: transparent, outside the content area, never the target
/// of a click.
final class AgentPageHostView: NSView {
    /// How far left of the content area the host sits; wider than any window.
    static let offset: CGFloat = 20_000
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func accessibilityChildren() -> [Any]? { [] }
}
