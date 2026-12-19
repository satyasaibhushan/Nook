// Licensed under GPL-3.0. See LICENSE.
//
// Run from the repository root:
// swiftc -parse-as-library Packages/NookWeb/Sources/NookWeb/DevTools/{DevLog,AgentObservation,AgentObservationScript}.swift Packages/NookWeb/Checks/AgentObservationCheck.swift -o /tmp/nook-observation-check && /tmp/nook-observation-check

import Foundation
import WebKit

@main
@MainActor
final class AgentObservationCheck: NSObject, WKScriptMessageHandler {
    let history = AgentObservation()

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        precondition(message.frameInfo.isMainFrame)
        history.ingest(message.body)
    }

    static func main() async throws {
        let check = AgentObservationCheck()
        try await check.webKit()
        await check.cursors()
    }

    func webKit() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let controller = config.userContentController
        controller.add(self, contentWorld: AgentObservationScript.world, name: AgentObservationScript.handlerName)
        controller.addUserScript(AgentObservationScript.userScript)
        defer {
            controller.removeScriptMessageHandler(forName: AgentObservationScript.handlerName, contentWorld: AgentObservationScript.world)
        }
        let view = WKWebView(frame: .zero, configuration: config)
        let start = history.cursor
        view.loadHTMLString("""
            <!doctype html><main id="region"><input type="password"></main>
            <script>
              const region = document.querySelector('#region');
              const alert = document.createElement('div');
              alert.setAttribute('role', 'alert');
              alert.textContent = 'PRIVATE_ALERT';
              region.append(alert);
              alert.remove();
              region.setAttribute('aria-busy', 'true');
              region.setAttribute('aria-busy', 'false');
              document.querySelector('input').value = 'PRIVATE_VALUE';
              try { window.webkit.messageHandlers.nookAgentObservation.postMessage({alertAppeared: 77}); } catch (_) {}
            </script>
            """, baseURL: nil)
        let kinds: [AgentObservationEvent.Kind] = [.alertAppeared, .alertDisappeared, .busyStarted, .busyEnded]
        let first = await collect(kinds, after: start)
        for kind in kinds { precondition(first.events.compactMap { $0.changes[kind] }.reduce(0, +) == 1) }
        precondition(first.events.allSatisfy { !$0.summary.contains("PRIVATE") })

        let statusStart = history.cursor
        _ = try await view.callAsyncJavaScript("""
            const host = document.createElement('div');
            const root = host.attachShadow({ mode: 'open' });
            root.innerHTML = '<span role="status"></span>';
            document.body.append(host);
            """, arguments: [:], in: nil, contentWorld: .page)
        _ = await collect([.statusAppeared], after: statusStart)
        let updateStart = history.cursor
        _ = try await view.callAsyncJavaScript("""
            const status = document.querySelector('body > div').shadowRoot.firstElementChild;
            status.textContent = 'PRIVATE_STATUS';
            status.firstChild.data = 'PRIVATE_UPDATE';
            for (let i = 0; i < 200; i++) document.body.className = 'state-' + i;
            """, arguments: [:], in: nil, contentWorld: .page)
        let update = await collect([.statusUpdated], after: updateStart)
        precondition(update.events.count <= 2)
        precondition(update.events.allSatisfy { !$0.summary.contains("PRIVATE") })

        let next = history.cursor
        view.loadHTMLString("<div role='status'>PRIVATE_NEXT_DOCUMENT</div>", baseURL: nil)
        _ = await collect([.statusAppeared], after: next)
    }

    func collect(_ kinds: [AgentObservationEvent.Kind], after start: String) async -> AgentObservation.Read {
        let deadline = ContinuousClock.now + .seconds(5)
        var read = history.read(since: start)
        while !kinds.allSatisfy({ kind in read.events.contains { $0.changes[kind] != nil } }) {
            precondition(ContinuousClock.now < deadline, "Missing \(kinds) in \(read.events.map(\.summary))")
            _ = await history.wait(after: read.cursor, until: deadline)
            read = history.read(since: start)
        }
        return read
    }

    func cursors() async {
        let log = AgentObservation()
        let first = log.cursor
        let waiter = Task { await log.wait(after: first, until: .now + .seconds(5)) }
        await Task.yield()
        log.record(.navigationStarted)
        let changed = await waiter.value
        precondition(changed.events.first?.changes == [.navigationStarted: 1])
        let empty = await log.wait(after: changed.cursor, until: .now + .milliseconds(10))
        precondition(empty.status == .current && empty.events.isEmpty && empty.cursor == changed.cursor)

        let source = Task { @MainActor in
            log.record(.domChanged)
            log.record(.alertAppeared)
            for _ in 0..<130 { log.record(.domChanged) }
        }
        let filtered = await log.wait(after: changed.cursor, until: .now + .seconds(1), kinds: [.alertAppeared])
        await source.value
        precondition(filtered.events.count == 1 && filtered.events.first?.changes == [.alertAppeared: 1])
        let start = log.cursor
        log.record(.domChanged)
        let timeout = await log.wait(after: start, until: .now + .milliseconds(10), kinds: [.busyEnded])
        precondition(timeout.events.isEmpty && timeout.cursor == log.cursor)
        let stale = log.read(since: first)
        precondition(stale.status == .stale && stale.events.count == 128)
        precondition(log.read(since: AgentObservation().cursor).status == .reset)

        let pending = Task { await log.wait(after: stale.cursor, until: .now + .seconds(5)) }
        await Task.yield()
        log.reset()
        let reset = await pending.value
        precondition(reset.status == .reset && reset.events.isEmpty && reset.cursor != stale.cursor)

        let cancelled = Task { await log.wait(after: reset.cursor, until: .now + .seconds(5)) }
        await Task.yield()
        cancelled.cancel()
        let cancelledRead = await cancelled.value
        precondition(cancelledRead.events.isEmpty)
        log.reset(available: false)
        precondition(log.read(since: reset.cursor).status == .unavailable)
    }
}
