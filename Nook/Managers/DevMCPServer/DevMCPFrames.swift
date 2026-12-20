// Licensed under GPL-3.0. See LICENSE.

import Foundation
import NookWeb

extension DevMCPServer {
    static let frameTool = AIToolDefinition(
        name: "inspect_frames",
        description: "Report the committed origins and origin relationships of observed direct frames in a loaded agent tab. Reports opaque frames without their origins. Includes no paths or frame content.",
        parameters: ["type": "object", "properties": [:] as [String: Any]]
    )

    func runFrameInspection(session: PageSession, inspection: AgentFrameInspection?) async -> [String: Any] {
        guard session.isAgentPage, let view = session.webView, let inspection else {
            return text("Frame inspection requires a loaded agent tab.", error: true)
        }
        let navigation = session.loadingNavigationID
        guard let result = await inspection.inventory(in: view),
              session.isAgentPage, session.webView === view, session.loadingNavigationID == navigation else {
            return text("Frame inventory unavailable. Wait for the page to finish loading and retry.", error: true)
        }
        guard let data = try? JSONEncoder().encode(result) else {
            return text("Could not encode frame inventory.", error: true)
        }
        return text(String(decoding: data, as: UTF8.self))
    }
}
