// Licensed under GPL-3.0. See LICENSE.

import NookBlocker
import WebKit

extension PageSession {
    public var agentObservation: AgentObservation? {
        guard !isQuiet, controller?.isInAgentSpace(itemID) == true else { return nil }
        return observationHistory
    }

    func attachAgentObservation(to view: WKWebView) {
        guard view === primaryWebView, !isQuiet, controller?.isInAgentSpace(itemID) == true else { return }
        let controller = view.configuration.userContentController
        if !controller.userScripts.contains(where: { $0.source.hasPrefix(AgentObservationScript.marker) }) {
            controller.addUserScript(AgentObservationScript.userScript)
        }
        controller.removeScriptMessageHandler(forName: AgentObservationScript.handlerName, contentWorld: AgentObservationScript.world)
        controller.add(self, contentWorld: AgentObservationScript.world, name: AgentObservationScript.handlerName)
        frameInspection = AgentFrameInspection(webView: view)
        if observationHistory == nil { observationHistory = AgentObservation() }
    }

    func detachAgentObservation(from view: WKWebView) {
        let controller = view.configuration.userContentController
        frameInspection?.detach(from: view)
        if view === primaryWebView { frameInspection = nil }
        let scripts = Array(controller.userScripts)
        guard scripts.contains(where: { $0.source.hasPrefix(AgentObservationScript.marker) }) else { return }
        controller.removeScriptMessageHandler(forName: AgentObservationScript.handlerName, contentWorld: AgentObservationScript.world)
        controller.resetUserScripts(to: scripts.nookOwned.filter { !$0.source.hasPrefix(AgentObservationScript.marker) && !$0.source.hasPrefix(AgentFrameInspection.marker) })
    }

    func receiveAgentObservation(_ message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let view = message.webView, view === primaryWebView else { return }
        agentObservation?.ingest(message.body)
    }

    func recordAgentObservation(_ kind: AgentObservationEvent.Kind, in view: WKWebView?) {
        guard let view, view === primaryWebView else { return }
        agentObservation?.record(kind)
    }
}
