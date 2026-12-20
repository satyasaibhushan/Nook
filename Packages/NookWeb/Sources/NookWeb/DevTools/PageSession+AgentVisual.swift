// Licensed under GPL-3.0. See LICENSE.
import AppKit
import WebKit

extension PageSession {
    public enum AgentGesture: String {
        case hover, doubleClick, drag
    }

    public struct AgentVisualGeometry: Equatable {
        public struct Label: Equatable {
            public let ref: String
            public let rect: CGRect
        }

        public let viewport: CGSize
        public let labels: [Label]
    }

    public func agentVisualGeometry(cropRef: String?) async throws -> AgentVisualGeometry {
        let result = try await agentVisualScript("""
            return visual.geometry(crop);
            """, arguments: ["crop": cropRef ?? ""])
        guard let result = result as? [String: Any],
              let width = result["width"] as? Double, let height = result["height"] as? Double,
              width > 0, height > 0, let rows = result["labels"] as? [[String: Any]] else {
            throw AgentInputError.page("The viewport is unavailable.")
        }
        let labels = try rows.map { row in
            guard let ref = row["ref"] as? String, let x = row["x"] as? Double,
                  let y = row["y"] as? Double, let w = row["width"] as? Double,
                  let h = row["height"] as? Double, w > 0, h > 0 else {
                throw AgentInputError.page("The element bounds are unavailable.")
            }
            return AgentVisualGeometry.Label(ref: ref, rect: CGRect(x: x, y: y, width: w, height: h))
        }
        return AgentVisualGeometry(viewport: CGSize(width: width, height: height), labels: labels)
    }

    public func agentGesture(_ gesture: AgentGesture, ref: String, destinationRef: String? = nil) async throws {
        guard isAgentPage, let view = webView, let window = view.window, !view.isLoading else {
            throw AgentInputError.noPage
        }
        guard (gesture == .drag) == (destinationRef != nil), destinationRef != ref else {
            throw AgentInputError.page("Drag requires distinct source and destination refs.")
        }
        try beginAgentInput()
        var succeeded = false
        defer { endAgentInput(succeeded: succeeded) }
        let navigation = loadingNavigationID
        let responder = window.firstResponder
        defer { if window.firstResponder !== responder { window.makeFirstResponder(responder) } }
        let handler = "agentGesture" + UUID().uuidString
        let receipt = AgentGestureReceipt()
        let controller = view.configuration.userContentController
        controller.add(receipt, contentWorld: DevPickerScript.world, name: handler)
        defer { controller.removeScriptMessageHandler(forName: handler, contentWorld: DevPickerScript.world) }

        func checkPage() throws {
            try requireAgentControl()
            guard webView === view, view.window === window, !view.isLoading,
                  loadingNavigationID == navigation else {
                throw AgentInputError.page("The gesture page changed. Take a new snapshot.")
            }
        }

        func send(_ type: NSEvent.EventType, _ selector: Selector, at point: CGPoint, count: Int) {
            let location = view.convert(point, to: nil)
            guard let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count,
                pressure: type == .leftMouseDown || (type == .leftMouseDragged && count > 0) ? 1 : 0
            ) else { return }
            Self.sendToWebKit(event, selector, of: view)
        }

        func point(_ target: String, event: String, scroll: Bool = false) async throws -> CGPoint {
            try checkPage()
            let result = try await agentVisualScript(
                "return visual.prepare(ref, event, handler, scroll);",
                arguments: ["ref": target, "event": event, "handler": handler, "scroll": scroll]
            )
            try checkPage()
            guard let spot = result as? [String: Double], let x = spot["x"], let y = spot["y"],
                  let width = spot["width"], let height = spot["height"], width > 0, height > 0 else {
                throw AgentInputError.page("The gesture target is unavailable.")
            }
            let local = CGPoint(x: view.bounds.minX + x * view.bounds.width / width,
                                y: view.bounds.minY + (view.isFlipped ? y : height - y) * view.bounds.height / height)
            guard view.bounds.contains(local) else { throw AgentInputError.noPage }
            return local
        }

        func confirm(_ event: String) async throws {
            let deadline = ContinuousClock.now + .milliseconds(500)
            while receipt.events[event] == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard receipt.events.removeValue(forKey: event) == true else {
                throw AgentInputError.page("WebKit did not confirm \(event) on the target. Take a new snapshot.")
            }
            try checkPage()
        }

        var pressed = false
        defer {
            if pressed {
                send(.leftMouseUp, #selector(NSResponder.mouseUp(with:)), at: CGPoint(x: -1, y: -1), count: 1)
            }
        }

        if let destinationRef {
            _ = try await agentVisualScript("visual.distinct(source, destination);",
                                            arguments: ["source": ref, "destination": destinationRef])
        }
        switch gesture {
        case .hover:
            let target = try await point(ref, event: "mousemove", scroll: true)
            guard NSEvent.pressedMouseButtons == 0 else {
                throw AgentInputError.page("Wait for the person's mouse buttons to be released.")
            }
            // WebKit filters passive moves in inactive windows. Its drag-motion path
            // delivers a trusted DOM move without any pressed button or preceding down.
            send(.leftMouseDragged, #selector(NSResponder.mouseDragged(with:)), at: target, count: 0)
            try await confirm("mousemove")
        case .doubleClick:
            var firstPoint: CGPoint?
            for count in 1...2 {
                let target = try await point(ref, event: count == 1 ? "click" : "dblclick", scroll: count == 1)
                guard firstPoint == nil || firstPoint == target else {
                    throw AgentInputError.page("The target moved after the first click. Take a new snapshot.")
                }
                firstPoint = target
                send(.leftMouseDown, #selector(NSResponder.mouseDown(with:)), at: target, count: count)
                send(.leftMouseUp, #selector(NSResponder.mouseUp(with:)), at: target, count: count)
                try await confirm(count == 1 ? "click" : "dblclick")
            }
        case .drag:
            guard let destinationRef else { return }
            _ = try await point(destinationRef, event: "")
            let source = try await point(ref, event: "mousedown")
            send(.leftMouseDown, #selector(NSResponder.mouseDown(with:)), at: source, count: 1)
            pressed = true
            try await confirm("mousedown")
            let destination = try await point(destinationRef, event: "")
            for step in 1...8 {
                let progress = CGFloat(step) / 8
                let location = CGPoint(x: source.x + (destination.x - source.x) * progress,
                                       y: source.y + (destination.y - source.y) * progress)
                send(.leftMouseDragged, #selector(NSResponder.mouseDragged(with:)), at: location, count: 1)
            }
            let release = try await point(destinationRef, event: "mouseup")
            guard release == destination else {
                throw AgentInputError.page("The drop target moved. Take a new snapshot.")
            }
            send(.leftMouseUp, #selector(NSResponder.mouseUp(with:)), at: release, count: 1)
            pressed = false
            try await confirm("mouseup")
        }
        succeeded = true
    }

    private func agentVisualScript(_ body: String, arguments: [String: Any]) async throws -> Any? {
        try await agentInputScript(AgentVisualScript.source + "\n" + body, arguments: arguments)
    }
}

@MainActor
private final class AgentGestureReceipt: NSObject, WKScriptMessageHandler {
    var events: [String: Bool] = [:]

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any],
              let event = body["event"] as? String, let matches = body["matches"] as? Bool else { return }
        events[event] = matches
    }
}
