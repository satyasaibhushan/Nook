// Licensed under GPL-3.0. See LICENSE.
import Foundation
import WebKit

/// The caller specifies a positive, visible result. Refuse an already satisfied
/// condition before sending input, so an old confirmation cannot verify a retry.
public struct AgentOutcome {
    public enum Failure: String, LocalizedError {
        case invalid = "Pass verify with a nonempty selector and exact text."
        case ambiguous = "Verification target is ambiguous. Narrow the selector."
        case alreadyPresent = "Verification already matches. Inspect the page before acting."
        case unavailable = "The verification target could not be checked."

        public var errorDescription: String? { rawValue }
    }

    let selector: String
    let text: String

    public init(_ value: Any) throws {
        guard let fields = value as? [String: String], fields.count == 2,
              let selector = fields["selector"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              let text = fields["text"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              (1...512).contains(selector.count), (1...1000).contains(text.count) else { throw Failure.invalid }
        self.selector = selector
        self.text = text
    }

    @MainActor private func matches(_ page: PageSession) async throws -> Bool {
        let result = try await page.agentInputScript("""
            const nodes = __nookDevPicker.matches(selector);
            const node = nodes.next().value;
            if (!node) return false;
            if (!nodes.next().done) return 'ambiguous';
            if (__nookDevPicker.sensitive(node) || !node.checkVisibility({opacityProperty: true, visibilityProperty: true})) return false;
            const probe = __nookAgent.probe({ref: __nookDevPicker.ref(node)});
            return probe.visible && typeof node.innerText === 'string' && node.innerText.trim() === expected;
            """, arguments: ["selector": selector, "expected": text])
        try page.requireAgentControl()
        if result as? String == "ambiguous" { throw Failure.ambiguous }
        guard let matched = result as? Bool else { throw Failure.unavailable }
        return matched
    }

    @MainActor public func preflight(_ page: PageSession) async throws {
        let navigation = page.loadingNavigationID
        guard let view = page.webView, !view.isLoading else { throw Failure.unavailable }
        if try await matches(page) { throw Failure.alreadyPresent }
        guard view === page.webView, !view.isLoading, navigation == page.loadingNavigationID else { throw Failure.unavailable }
    }

    @MainActor public func wait(on page: PageSession, timeout: Duration = .seconds(5)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        repeat {
            guard (try? page.requireAgentControl()) != nil, let view = page.webView else { return false }
            let navigation = page.loadingNavigationID
            let observation = page.agentObservation
            let cursor = observation?.cursor
            if (try? await matches(page)) == true, view === page.webView, navigation == page.loadingNavigationID {
                return true
            }
            let next = min(deadline, ContinuousClock.now + .milliseconds(200))
            if let observation, let cursor {
                _ = await observation.wait(after: cursor, until: next)
            } else {
                try? await ContinuousClock().sleep(until: next)
            }
        } while ContinuousClock.now < deadline
        return false
    }
}

extension DevLog where Entry == DevNetworkEntry {
    /// The log also renumbers old requests on completion. Only their original ID
    /// tells us whether they started during this action. Never include request data.
    public func actionStatuses(after cursor: Int) -> [String] {
        items.lazy.filter { $0.id > cursor && $0.hasDetail }.suffix(8).map { entry in
            let method = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"].contains(entry.method) ? entry.method : "request"
            let status = entry.status.flatMap { (100...599).contains($0) ? String($0) : nil }
            return method + " " + (status ?? entry.state.rawValue)
        }
    }
}
