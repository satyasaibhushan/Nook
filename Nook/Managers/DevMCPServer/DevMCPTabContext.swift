// Licensed under GPL-3.0. See LICENSE.

import Foundation
import NookWeb

extension DevMCPServer {
    static let tabContextTool = AIToolDefinition(
        name: "tab_context",
        description: "Read a compact structural outline from one to five explicitly named tabs in this Agent workspace. Each source identifies its tab and supplies snapshot-compatible refs. Omits page text by default. Set includeNames for heading, button and link names.",
        parameters: ["type": "object", "properties": [
            "includeNames": ["type": "boolean"],
            "tabs": ["type": "array", "minItems": 1, "maxItems": 5, "uniqueItems": true,
                     "items": ["type": "string"]],
        ], "required": ["tabs"]]
    )

    func tabContext(_ args: [String: Any], caller: AgentCaller?, browser: BrowserManager) async -> [String: Any] {
        guard let names = args["tabs"] as? [String], (1...5).contains(names.count),
              Set(names).count == names.count, names.allSatisfy({ (1...128).contains($0.utf8.count) }),
              args["tab"] == nil else {
            return text("Pass one to five distinct tab names in tabs.", error: true)
        }
        guard let caller else { return text("No Agent workspace is available.", error: true) }
        let ids = names.compactMap { browser.tabs.agentTab(named: $0, of: caller) }
        guard ids.count == names.count, Set(ids).count == ids.count else {
            return text("Every tab must resolve to a distinct tab in this workspace.", error: true)
        }

        var sources: [[String: Any]] = []
        for (name, id) in zip(names, ids) {
            if Task.isCancelled { return text("Tab context cancelled.", error: true) }
            var source: [String: Any] = ["tab": name, "tabId": id.uuidString]
            do {
                guard browser.tabs.agentTab(named: name, of: caller) == id,
                      try browser.agentWebView(for: caller, tab: id) != nil,
                      let session = browser.tabs.session(for: id) else {
                    source["status"] = "unavailable"
                    sources.append(source)
                    continue
                }
                let outline = try await session.agentContextOutline(includeNames: args["includeNames"] as? Bool == true)
                if browser.tabs.agentTab(named: name, of: caller) == id, let outline {
                    source["outline"] = outline
                } else {
                    source["status"] = "unavailable"
                }
            } catch {
                source["status"] = "unavailable"
            }
            sources.append(source)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: sources, options: [.sortedKeys]) else {
            return text("Could not encode tab context.", error: true)
        }
        return text(String(decoding: data, as: UTF8.self))
    }
}
