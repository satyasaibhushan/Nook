// Licensed under GPL-3.0. See LICENSE.

import Foundation
import NookWeb

extension DevMCPServer {
    static let guideTool = AIToolDefinition(
        name: "guide",
        description: "Temporarily highlight a snapshot ref in a named Agent tab and explain what to do there. The callout can replay when the person opens the existing handoff link within five minutes.",
        parameters: ["type": "object", "properties": [
            "tab": ["type": "string"], "ref": ["type": "string"], "reason": ["type": "string"],
        ], "required": ["tab", "ref", "reason"]]
    )

    func guide(_ args: [String: Any], session: PageSession) async -> [String: Any] {
        guard let ref = args["ref"] as? String, !ref.isEmpty, ref.utf8.count <= 128,
              let reason = (args["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !reason.isEmpty, reason.utf8.count <= 400 else {
            return text("Pass a snapshot ref and a reason of at most 400 bytes.", error: true)
        }
        do {
            guard try await session.showAgentGuide(ref: ref, reason: reason) else {
                return text("The target is stale or hidden. Take a fresh snapshot.", error: true)
            }
            return text("Highlighted the target for 15 seconds. Use handoff to give the person an open link.")
        } catch {
            return text("The tab could not display the guide.", error: true)
        }
    }
}
