// Licensed under GPL-3.0. See LICENSE.
import NookSettings
import Testing
import WebKit
@testable import NookBlocker

@MainActor
struct TabExceptionTests {
    private final class View: WKWebView {
        override var url: URL? { URL(string: "https://example.org/form") }
        var reloads = 0
        override func reloadFromOrigin() -> WKNavigation? {
            reloads += 1
            return nil
        }
    }

    private final class Page: BlockablePage {
        let itemID = UUID()
        let isOAuthFlow = false
        let view = View(frame: .zero, configuration: WKWebViewConfiguration())
        var webView: WKWebView? { view }
    }

    @Test func temporaryExceptionStaysInOneTabUntilRestoredOrLeavingTheSite() {
        let settings = NookSettingsService()
        let original = settings.adBlockerWhitelist
        let blocker = ContentBlockerManager(settings: settings)
        let first = Page(), other = Page()
        blocker.setTabException(for: first, active: true)
        #expect(blocker.hasTabException(for: first))
        #expect(!blocker.hasTabException(for: other))
        #expect(first.view.reloads == 1)
        blocker.setTabException(for: first, active: false)
        #expect(!blocker.hasTabException(for: first))
        #expect(first.view.reloads == 2)

        blocker.setTabException(for: first, active: true)
        blocker.setupContentBlockerScripts(for: URL(string: "https://example.org/next")!, in: first.view, tab: first)
        #expect(blocker.hasTabException(for: first))
        blocker.setupContentBlockerScripts(for: URL(string: "https://other.example.org/")!, in: first.view, tab: first)
        #expect(!blocker.hasTabException(for: first))
        #expect(other.view.reloads == 0)
        #expect(settings.adBlockerWhitelist == original)
    }
}
