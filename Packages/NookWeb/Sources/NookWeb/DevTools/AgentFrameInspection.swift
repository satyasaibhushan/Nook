// Licensed under GPL-3.0. See LICENSE.

import WebKit

/// Origin inventory for a single agent web view. Install before its first navigation.
@MainActor
public final class AgentFrameInspection: NSObject, WKScriptMessageHandler {
    public struct Frame: Encodable {
        public enum Relationship: String, Encodable {
            case sameOrigin, crossOrigin, opaque
        }

        public let origin: String?
        public let relationship: Relationship
    }

    public struct Inventory: Encodable {
        public let frames: [Frame]
        public let truncated: Bool
    }

    private struct Candidate {
        let documentID: String
        let frame: WKFrameInfo
    }

    static let marker = "// Nook Frame Inspection"
    private static let name = "nookAgentFrameInspection"
    private static let world = WKContentWorld.world(name: name)
    private static let limit = 32
    private weak var webView: WKWebView?
    private var mainDocumentID: String?
    private var candidates: [Candidate] = []
    private var discardedCandidates = false

    public init(webView: WKWebView) {
        self.webView = webView
        super.init()
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: Self.name, contentWorld: Self.world)
        controller.add(self, contentWorld: Self.world, name: Self.name)
        guard !controller.userScripts.contains(where: { $0.source.hasPrefix(Self.marker) }) else { return }
        controller.addUserScript(WKUserScript(source: """
            \(Self.marker)
            (() => {
              if (self !== top && parent !== top) return;
              const id = Array.from(crypto.getRandomValues(new Uint32Array(4))).join('-');
              globalThis.nookInspectionDocumentID = id;
              webkit.messageHandlers.nookAgentFrameInspection.postMessage(id);
            })();
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Self.world))
    }

    func detach(from view: WKWebView) {
        guard view === webView else { return }
        view.configuration.userContentController.removeScriptMessageHandler(forName: Self.name, contentWorld: Self.world)
        candidates.removeAll()
        mainDocumentID = nil
    }

    public func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === webView, let id = message.body as? String else { return }
        if message.frameInfo.isMainFrame {
            mainDocumentID = id
            candidates.removeAll()
            discardedCandidates = false
            return
        }
        guard mainDocumentID != nil else { return }
        candidates.append(Candidate(documentID: id, frame: message.frameInfo))
        if candidates.count > Self.limit {
            candidates.removeFirst()
            discardedCandidates = true
        }
    }

    /// Returns nil while the main document is unavailable or changes during the read.
    public func inventory(in view: WKWebView) async -> Inventory? {
        let deadline = DispatchTime.now() + .seconds(2)
        guard view === webView, !view.isLoading,
              let main = await read(in: view, frame: nil, before: deadline),
              main.id == mainDocumentID, main.origin != "null" else { return nil }
        let batch = candidates
        let truncated = discardedCandidates
        var frames: [Frame] = []
        for candidate in batch {
            guard !Task.isCancelled, DispatchTime.now() < deadline else { return nil }
            guard let live = await read(in: view, frame: candidate.frame, before: deadline),
                  live.id == candidate.documentID else { continue }
            let relationship: Frame.Relationship = live.origin == "null" ? .opaque
                : live.origin == main.origin ? .sameOrigin : .crossOrigin
            frames.append(Frame(origin: relationship == .opaque ? nil : live.origin, relationship: relationship))
        }

        guard let current = await read(in: view, frame: nil, before: deadline),
              main.id == current.id, main.id == mainDocumentID, main.origin == current.origin,
              !view.isLoading, !Task.isCancelled else { return nil }
        return Inventory(frames: frames, truncated: truncated)
    }

    // A frame handle can survive a navigation. Read the isolated document stamp and origin
    // together, and never consult frame request URLs or page-controlled DOM for the result.
    private func read(in view: WKWebView, frame: WKFrameInfo?, before deadline: DispatchTime) async
        -> (id: String, origin: String)? {
        guard DispatchTime.now() < deadline else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<(id: String, origin: String)?, Never>) in
            var pending: CheckedContinuation<(id: String, origin: String)?, Never>? = continuation
            // WebKit can leave a frame evaluation unanswered after a process swap.
            DispatchQueue.main.asyncAfter(deadline: min(deadline, .now() + .milliseconds(350))) {
                pending?.resume(returning: nil)
                pending = nil
            }
            view.callAsyncJavaScript("""
                if ((self === top) !== isMain || (!isMain && parent !== top)) return null;
                if (!['http:', 'https:'].includes(location.protocol)) return null;
                const id = globalThis.nookInspectionDocumentID;
                return id ? [id, self.origin] : null;
                """, arguments: ["isMain": frame == nil], in: frame, in: Self.world) { result in
                let values = try? result.get() as? [String]
                let identity: (id: String, origin: String)? = values.flatMap { $0.count == 2 ? ($0[0], $0[1]) : nil }
                pending?.resume(returning: identity)
                pending = nil
            }
        }
    }
}
