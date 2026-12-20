// Licensed under GPL-3.0. See LICENSE.

import CoreFoundation
import Foundation
import NookWeb
import WebKit

extension DevMCPServer {
    static let readPagesTool = AIToolDefinition(
        name: "read_pages",
        description: "Read one to five explicitly named open tabs in this workspace concurrently, in request order. Reads the main document body or first match for selector. Returns each tab's URL, title, capped text and truncation flag, or its error. Leaves tab selection and handoffs alone.",
        parameters: ["type": "object", "properties": [
            "tabs": ["type": "array", "minItems": 1, "maxItems": 5, "uniqueItems": true,
                     "items": ["type": "string", "minLength": 1]],
            "selector": ["type": "string", "minLength": 1, "maxLength": 1024],
            "maxChars": ["type": "integer", "minimum": 1, "maximum": 8000,
                         "description": "UTF-16 code units per tab. Defaults to 4000."],
        ], "required": ["tabs"]]
    )

    func readPages(_ args: [String: Any], caller: AgentCaller?, tabs: TabsController) async -> [String: Any] {
        guard args["saveTo"] == nil else { return text("read_pages returns content inline.", error: true) }
        guard args["tab"] == nil, let names = args["tabs"] as? [String],
              (1...5).contains(names.count), Set(names).count == names.count,
              names.allSatisfy({ !$0.isEmpty }) else {
            return text("Pass one to five distinct named tabs in tabs, without tab.", error: true)
        }
        let selector = args["selector"] as? String
        if args["selector"] != nil, !(selector.map { (1...1024).contains($0.utf16.count) } ?? false) {
            return text("Selector must be a nonempty string of at most 1024 UTF-16 code units.", error: true)
        }
        let limit: Int
        if let supplied = args["maxChars"] {
            guard let number = supplied as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  (1...8000).contains(number.doubleValue), number.doubleValue == number.doubleValue.rounded() else {
                return text("maxChars must be an integer from 1 to 8000.", error: true)
            }
            limit = number.intValue
        } else {
            limit = 4000
        }

        let reads = await withTaskGroup(of: (Int, BatchPageRead).self) { group in
            for (index, name) in names.enumerated() {
                group.addTask { @MainActor in
                    let read = await Self.readNamedPage(name, caller: caller, tabs: tabs, selector: selector, limit: limit)
                    return (index, read)
                }
            }
            var ordered = Array(repeating: BatchPageRead.failure("Read cancelled."), count: names.count)
            for await (index, read) in group { ordered[index] = read }
            return ordered
        }
        let pages = zip(names, reads).map { name, read -> [String: Any] in
            switch read {
            case .success(let page):
                return ["tab": name, "url": page.url, "title": page.title, "text": page.text,
                        "truncated": page.truncated]
            case .failure(let error):
                return ["tab": name, "error": error]
            }
        }
        return text(json(["pages": pages]))
    }

    private enum BatchPageRead: Sendable {
        case success(AgentPageRead)
        case failure(String)
    }

    private static func readNamedPage(_ name: String, caller: AgentCaller?, tabs: TabsController,
                                      selector: String?, limit: Int) async -> BatchPageRead {
        guard let caller, !caller.isDetached, let id = tabs.agentTab(named: name, of: caller),
              tabs.agentCaller(owning: id) === caller else {
            return .failure("No open tab with that name in this workspace.")
        }
        guard let session = tabs.session(for: id), let view = session.webView, !view.isLoading else {
            return .failure("Tab has no loaded document or is still loading.")
        }
        let callerID = caller.id
        let navigation = session.loadingNavigationID
        let url = view.url
        let read: BatchPageRead
        do {
            read = .success(try await AgentPageRead.read(view, selector: selector, limit: limit))
        } catch AgentPageRead.Failure.invalidSelector {
            read = .failure("Invalid CSS selector.")
        } catch AgentPageRead.Failure.noMatch {
            read = .failure("No matching element in the main document.")
        } catch {
            read = .failure("Could not read the document.")
        }
        guard !caller.isDetached, caller.id == callerID, tabs.agentCaller(owning: id) === caller,
              tabs.agentTab(named: name, of: caller) == id,
              tabs.session(for: id) === session, session.webView === view,
              session.loadingNavigationID == navigation, view.url == url, !view.isLoading else {
            return .failure("Tab closed, changed ownership or navigated while reading.")
        }
        return read
    }
}
