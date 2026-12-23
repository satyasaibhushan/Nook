// Licensed under GPL-3.0. See LICENSE.
import AppKit
import Testing
import WebKit
@testable import NookWeb

/// Silent clips, played through Nook's page configuration.
@MainActor
struct AlertSoundTests {
    @Test func staleChimeDoesNotSoundWhenThePageOpens() async throws {
        let view = try await makePage()
        try await start("chime", seconds: 1.5, in: view)
        try await start("song", seconds: 8, in: view)
        try await Task.sleep(for: .seconds(2.5))
        #expect(try await string("chime.readyState + ' ' + song.readyState", in: view) == "0 0")

        let window = show(view)
        defer { window.close() }
        try await wait(for: "song.currentTime > 0 && chime.readyState > 0", in: view)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await string("chime.paused + ' ' + song.paused", in: view) == "true false")
        #expect(try await string("String(chime.currentTime < 0.2)", in: view) == "true")
    }

    @Test func freshChimeSounds() async throws {
        let view = try await makePage()
        try await start("chime", seconds: 1.5, in: view)
        let window = show(view)
        defer { window.close() }
        try await wait(for: "chime.ended", in: view)
    }

    @Test func finishedChimeLeavesNowPlayingUntilPlayedAgain() async throws {
        let view = try await makePage()
        let window = show(view)
        defer { window.close() }
        try await start("chime", seconds: 1.5, in: view)
        try await wait(for: "chime.ended", in: view)
        try await wait(for: "window.nativeMuted(chime)", in: view)
        #expect(try await string("String(chime.muted)", in: view) == "false")

        try await start(nil, seconds: 0, in: view)
        #expect(try await string("nativeMuted(chime) + ' ' + chime.muted", in: view) == "false false")
        try await wait(for: "chime.ended && nativeMuted(chime)", in: view)
        _ = try await string("chime.muted = true; chime.play(); String(nativeMuted(chime))", in: view)
        #expect(try await string("nativeMuted(chime) + ' ' + chime.muted", in: view) == "true true")
    }

    private func makePage() async throws -> WKWebView {
        let configuration = BrowserConfiguration.shared.cacheOptimizedWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // Runs before the shared scripts, so it reads what WebKit holds, not what the page sees.
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: """
            (() => {
              const native = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'muted').get;
              window.nativeMuted = clip => native.call(clip);
            })();
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        for script in configuration.userContentController.userScripts { controller.addUserScript(script) }
        configuration.userContentController = controller
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        view.loadHTMLString("<p>Mail</p>", baseURL: URL(string: "https://mail.test/"))
        try await wait(for: "document.readyState === 'complete' && !!window.nativeMuted", in: view)
        return view
    }

    private func show(_ view: WKWebView) -> NSWindow {
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(view)
        window.orderBack(nil)
        return window
    }

    /// Plays a new silent clip kept in `window[name]`, or the existing chime again.
    private func start(_ name: String?, seconds: Double, in view: WKWebView) async throws {
        guard let name else {
            _ = try await string("chime.play().catch(() => {}); 'ok'", in: view)
            return
        }
        _ = try await string("""
            (() => {
              const rate = 8000, bytes = rate * \(seconds) * 2, wav = new DataView(new ArrayBuffer(44 + bytes));
              const text = (at, s) => [...s].forEach((c, i) => wav.setUint8(at + i, c.charCodeAt(0)));
              text(0, 'RIFF'); wav.setUint32(4, 36 + bytes, true); text(8, 'WAVEfmt ');
              wav.setUint32(16, 16, true); wav.setUint16(20, 1, true); wav.setUint16(22, 1, true);
              wav.setUint32(24, rate, true); wav.setUint32(28, rate * 2, true);
              wav.setUint16(32, 2, true); wav.setUint16(34, 16, true);
              text(36, 'data'); wav.setUint32(40, bytes, true);
              window.\(name) = new Audio(URL.createObjectURL(new Blob([wav], { type: 'audio/wav' })));
              \(name).play().catch(() => {});
              return 'ok';
            })()
            """, in: view)
    }

    private func string(_ script: String, in view: WKWebView) async throws -> String? {
        try await view.evaluateJavaScript(script) as? String
    }

    private func wait(for condition: String, in view: WKWebView) async throws {
        for _ in 0..<160 {
            if try await string("String(\(condition))", in: view) == "true" { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("Timed out waiting for \(condition)")
    }
}
