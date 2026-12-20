// Licensed under GPL-3.0. See LICENSE.
import AppKit
import NookWeb
import WebKit

extension DevMCPServer {
    /// Call only for an explicit labels or crop request on the resolved Agent tab.
    func visualScreenshot(_ args: [String: Any], session: PageSession?, caller: AgentCaller?) async throws -> [String: Any] {
        guard let session, let caller, let view = session.webView,
              session.controller?.agentCaller(owning: session.itemID) === caller else {
            return text("Select an open Agent tab.", error: true)
        }
        let labels = args["labels"] as? Bool == true
        let cropRef = args["cropRef"] as? String
        guard labels != (cropRef != nil), cropRef?.isEmpty != true else {
            return text("Pass labels: true or one nonempty cropRef.", error: true)
        }
        let navigation = session.loadingNavigationID
        let bounds = view.bounds
        let url = view.url
        func check() throws {
            try session.requireAgentControl()
            guard !caller.secretFillInProgress, !caller.attemptedSecretWrite, !session.agentSecretCapturePaused,
                  !view.isLoading, session.webView === view, session.loadingNavigationID == navigation,
                  view.bounds == bounds, view.url == url,
                  session.controller?.agentCaller(owning: session.itemID) === caller else {
                throw ActionError("Visual capture is unavailable after secret fill or when the tab changes.")
            }
        }
        try session.beginAgentInput()
        var succeeded = false
        defer { session.endAgentInput(succeeded: succeeded) }
        try check()
        let geometry = try await session.agentVisualGeometry(cropRef: cropRef)
        try check()
        guard bounds.width > 0, bounds.height > 0 else { throw ActionError("The viewport has no area.") }
        let sx = bounds.width / geometry.viewport.width
        let sy = bounds.height / geometry.viewport.height
        let config = WKSnapshotConfiguration()
        if !labels, let crop = geometry.labels.first?.rect {
            let y = view.isFlipped ? crop.minY * sy : bounds.height - crop.maxY * sy
            config.rect = CGRect(x: bounds.minX + crop.minX * sx, y: bounds.minY + y,
                                 width: crop.width * sx, height: crop.height * sy)
        }
        let width = (args["maxWidth"] as? NSNumber)?.doubleValue ?? 1200
        guard width.isFinite, (64...4096).contains(width) else {
            throw ActionError("maxWidth must be between 64 and 4096.")
        }
        config.snapshotWidth = NSNumber(value: min(labels ? bounds.width : config.rect.width,
                                                   width / (view.window?.backingScaleFactor ?? 2)))
        let image = try await view.takeSnapshot(configuration: config)
        try check()
        guard geometry == (try await session.agentVisualGeometry(cropRef: cropRef)) else {
            throw ActionError("The visible elements changed during capture. Take a new screenshot.")
        }
        try check()
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else {
            throw ActionError("Snapshot encoding failed.")
        }

        var content: [[String: String]] = []
        if labels {
            let mapping = Self.drawVisualLabels(geometry, on: bitmap)
            content.append(["type": "text", "text": json(mapping)])
        }
        guard let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
            throw ActionError("Snapshot encoding failed.")
        }
        content.append(["type": "image", "data": jpeg.base64EncodedString(), "mimeType": "image/jpeg"])
        succeeded = true
        return ["content": content]
    }

    static let gestureTools: [AIToolDefinition] = [
        AIToolDefinition(name: "hover",
            description: "Send trusted pointer movement to a current main-document ref. CSS :hover may remain inactive in a background window.",
            parameters: ["type": "object", "required": ["ref"], "properties": ["ref": ["type": "string"]]]),
        AIToolDefinition(name: "doubleClick",
            description: "Double-click a current main-document ref with trusted mouse input. Stops if the target changes after the first click.",
            parameters: ["type": "object", "required": ["ref"], "properties": ["ref": ["type": "string"]]]),
        AIToolDefinition(name: "drag",
            description: "Drag between two distinct visible main-document refs using mouse events. For pointer-driven controls only. Use handoff for native drag-and-drop.",
            parameters: ["type": "object", "required": ["ref", "destinationRef"], "properties": [
                "ref": ["type": "string"], "destinationRef": ["type": "string"]
            ]])
    ]

    private static func drawVisualLabels(_ geometry: PageSession.AgentVisualGeometry,
                                         on bitmap: NSBitmapImageRep) -> [[String: String]] {
        bitmap.size = NSSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return [] }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }
        let scaleX = bitmap.size.width / geometry.viewport.width
        let scaleY = bitmap.size.height / geometry.viewport.height
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        var occupied: [CGRect] = []
        var mapping: [[String: String]] = []
        for label in geometry.labels {
            let number = String(mapping.count + 1)
            let title = NSAttributedString(string: number, attributes: attributes)
            let size = title.size()
            let width = size.width + 8, height = size.height + 4
            guard bitmap.size.width >= width, bitmap.size.height >= height else { break }
            let rect = CGRect(x: min(label.rect.minX * scaleX, bitmap.size.width - width),
                              y: max(0, min(bitmap.size.height - height,
                                            bitmap.size.height - label.rect.minY * scaleY - height)),
                              width: width, height: height)
            guard !occupied.contains(where: { $0.intersects(rect) }) else { continue }
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
            title.draw(at: CGPoint(x: rect.minX + 4, y: rect.minY + 2))
            occupied.append(rect)
            mapping.append(["label": number, "ref": label.ref])
        }
        return mapping
    }
}
