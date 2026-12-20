// Licensed under GPL-3.0. See LICENSE.
import AppKit
import Testing
import WebKit
@testable import NookWeb

@MainActor
struct AgentVisualTests {
    @Test func labelsAndCropsUsePickerRefs() async throws {
        let view = makeView()
        let result = try await script("""
            document.body.innerHTML = '<button style="position:absolute; left:24px; top:32px">Test</button>';
            const el = document.querySelector('button');
            const ref = __nookDevPicker.ref(el);
            const labels = visual.geometry('').labels;
            const crop = visual.geometry(ref).labels;
            return labels.length === 1 && labels[0].ref === ref &&
                   JSON.stringify(labels) === JSON.stringify(crop) && crop[0].x === 24 && crop[0].y === 32;
            """, in: view)
        #expect(result as? Bool == true)
    }

    @Test func rejectsCoveredStaleAndSensitiveTargets() async throws {
        let view = makeView()
        let result = try await script("""
            document.body.innerHTML = '<button>Test</button>';
            const el = document.querySelector('button');
            const ref = __nookDevPicker.ref(el);
            const rejects = run => { try { run(); return false; } catch { return true; } };
            const cover = document.createElement('div');
            cover.style = 'position:fixed; inset:0; z-index:9999';
            document.body.append(cover);
            const covered = rejects(() => visual.prepare(ref, '', '', false));
            cover.remove();
            el.remove();
            const stale = rejects(() => visual.prepare(ref, '', '', false));
            document.body.innerHTML = '<button><span>Nested</span></button>';
            const outer = __nookDevPicker.ref(document.querySelector('button'));
            const inner = __nookDevPicker.ref(document.querySelector('span'));
            const ambiguous = rejects(() => visual.distinct(outer, inner));
            document.body.innerHTML = '<input autocomplete="one-time-code">';
            const sensitive = rejects(() => visual.geometry(''));
            return covered && stale && ambiguous && sensitive;
            """, in: view)
        #expect(result as? Bool == true)
    }

    @Test func nativeGesturesReachTheirTargets() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let tabs = fixture.tabs
        let caller = try tabs.startAgentCaller(id: "gestures", name: "Gestures", logins: nil)
        let id = try #require(await tabs.openAgentTab(URL(string: "about:blank")!, for: caller))
        let page = try #require(tabs.session(for: id))
        let view = try #require(page.webView)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        try #require(await page.waitForLoad(timeout: .seconds(3), startGrace: .milliseconds(100)))
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML = '<button id="source">Source</button><button id="destination" style="margin-left:180px">Destination</button>';
            window.events = [];
            for (const type of ['pointermove', 'mouseover', 'mouseenter', 'mousemove', 'dblclick', 'mousedown', 'mouseup']) {
              document.addEventListener(type, event => {
                if (event.isTrusted) events.push(type + ':' + event.target.id);
              });
            }
            """)
        let result = try await page.agentInputScript("""
            return ['source', 'destination'].map(id => __nookDevPicker.ref(document.getElementById(id)));
            """)
        let refs = try #require(result as? [String])
        try #require(refs.count == 2)
        try await page.agentGesture(.hover, ref: refs[0])
        let hoverEvents = try #require(try await view.evaluateJavaScript("window.events") as? [String])
        #expect(hoverEvents.contains("mousemove:source"))
        #expect(hoverEvents.contains("mouseover:source"))
        #expect(!hoverEvents.contains("mousedown:source"))
        try await page.agentGesture(.doubleClick, ref: refs[0])
        try await page.agentGesture(.drag, ref: refs[0], destinationRef: refs[1])
        let events = try #require(try await view.evaluateJavaScript("window.events") as? [String])
        #expect(events.contains("dblclick:source"))
        #expect(events.filter { $0.hasPrefix("mousedown") || $0.hasPrefix("mouseup") }.suffix(2) == ["mousedown:source", "mouseup:destination"])
    }

    private func makeView() -> WKWebView {
        WKWebView(frame: CGRect(x: 0, y: 0, width: 480, height: 360))
    }

    private func script(_ body: String, in view: WKWebView) async throws -> Any? {
        try await view.callAsyncJavaScript(
            DevPickerScript.source + "\n" + AgentVisualScript.source + "\n" + body,
            arguments: [:], in: nil, contentWorld: DevPickerScript.world
        )
    }
}
