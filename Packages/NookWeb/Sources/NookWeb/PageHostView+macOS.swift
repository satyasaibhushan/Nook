// Licensed under GPL-3.0. See LICENSE.
//
//  PageHostView+macOS.swift
//  NookWeb
//

#if os(macOS)
import AppKit
import WebKit

/// The view a browser window places, sizes and removes for a page. WebKit docks the Web Inspector
/// as a sibling of the web view and resizes both to share their superview. Inside a host of their
/// own they stay together through tab switches, splits and compositor passes; a container that
/// held the web view directly took the inspector for stale content and removed it.
public final class PageHostView: NSView {
    public let page: WKWebView

    init(page: WKWebView) {
        self.page = page
        super.init(frame: page.frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override public var mouseDownCanMoveWindow: Bool { false }

    /// Puts the page here, filling the host, unless it already is. Call it once the host is in
    /// its container, so the page moves straight from one window hierarchy to the next.
    /// Afterwards the page's frame is WebKit's to change: a docked inspector takes part of it.
    public func holdPage() {
        guard page.superview !== self else { return }
        // What is left belongs to a page view that Peek, Picture in Picture or an agent took.
        subviews.forEach { $0.removeFromSuperview() }
        addSubview(page)
        page.frame = bounds
        page.autoresizingMask = [.width, .height]
        page.isHidden = false
    }

    /// Exact for a page on its own: autoresizing accumulates rounding and cannot grow from zero.
    override public func resizeSubviews(withOldSize oldSize: NSSize) {
        if subviews.count == 1, subviews[0] === page {
            if page.frame != bounds { page.frame = bounds }
        } else {
            super.resizeSubviews(withOldSize: oldSize)
        }
    }
}

extension PageSession {
    /// The host for `webView`, kept by the session so a docked inspector survives the page being
    /// out of the window.
    public func pageHost(for webView: WKWebView) -> PageHostView {
        if let pageHost, pageHost.page === webView { return pageHost }
        let host = PageHostView(page: webView)
        pageHost = host
        return host
    }
}
#endif
