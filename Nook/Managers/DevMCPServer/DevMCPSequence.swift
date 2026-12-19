// Licensed under GPL-3.0. See LICENSE.
import Foundation
import NookWeb
import WebKit

extension DevMCPServer {
    static let riskTool = AIToolDefinition(
        name: "action_risk",
        description: "Estimate an action's risk without dispatching it. Supply the action and its target. English labels and form semantics are hints only. Unknown controls require an explicit call. Never use a classification as consent.",
        parameters: ["type": "object", "required": ["action"], "properties": [
            "action": ["type": "string", "enum": ["expect", "fill", "setDisclosure", "clickElement", "press", "uploadFile"]],
            "ref": ["type": "string"], "selector": ["type": "string"], "text": ["type": "string"],
            "submit": ["type": "boolean"],
        ]]
    )

    func actionRisk(_ args: [String: Any], session: PageSession?) async -> [String: Any] {
        guard let session, let name = args["action"] as? String, DevMCPSequencePlan.Action(rawValue: name) != nil else {
            return text("Select a tab and pass a supported action.", error: true)
        }
        let arguments: [String: Any] = ["spec": Self.targetSpec(args), "action": name, "submit": args["submit"] as? Bool == true]
        guard let risk = try? await session.agentScript("return __nookSequence.risk(spec, action, submit)", arguments: arguments) as? String else {
            return text("Target unavailable. Take a new snapshot.", error: true)
        }
        return text(risk)
    }

    static let sequenceTool = AIToolDefinition(
        name: "sequence",
        description: "Run up to eight steps on one open tab. Save the actionId UUID before calling. Reusing it in the same workspace returns the receipt without replay. Steps allow non-sensitive fill, expect, and native setDisclosure on an ungrouped details element. Use separate calls for clicks, key presses and uploads. Progress contains step indices and outcomes without page data.",
        parameters: ["type": "object", "required": ["actionId", "steps"], "properties": [
            "actionId": ["type": "string", "format": "uuid"],
            "steps": ["type": "array", "minItems": 1, "maxItems": 8, "items": [
                "oneOf": [
                    sequenceStepSchema("fill", required: ["value"], properties: ["value": ["type": "string"]]),
                    sequenceStepSchema("setDisclosure", required: ["open"], properties: ["open": ["type": "boolean"]]),
                    sequenceStepSchema("expect", required: [], properties: [
                        "url": ["type": "string"], "title": ["type": "string"], "state": ["type": "string"],
                        "text": ["type": "string"], "value": ["type": "string"], "count": ["type": "integer"],
                        "timeout": ["type": "number", "minimum": 0, "maximum": 2], "exact": ["type": "boolean"],
                    ]),
                ],
            ]],
        ]]
    )

    private static func sequenceStepSchema(_ action: String, required: [String],
                                           properties: [String: Any]) -> [String: Any] {
        var fields = properties
        fields["action"] = ["const": action]
        fields["ref"] = ["type": "string"]
        fields["selector"] = ["type": "string"]
        return ["type": "object", "properties": fields, "required": ["action"] + required,
                "additionalProperties": false]
    }

    func runSequence(_ plan: DevMCPSequencePlan, tab: UUID?, caller: AgentCaller,
                     browser: BrowserManager) async -> [String: Any] {
        let workspace = DevMCPReceipts.workspaceKey(name: caller.workspace, folder: caller.folderID)
        do {
            if let previous = try await receipts.lookup(plan.id, workspace: workspace) {
                return receiptResponse(previous.response)
            }
        } catch {
            return text("Sequence receipts are unavailable.", error: true)
        }

        let tabs = browser.tabs
        guard let tab, caller.callsInFlight == 1, caller.interventions[tab] == nil,
              tabs.agentTabs(of: caller).contains(tab), sequenceTabs.insert(tab).inserted else {
            return text("Select an idle, open tab that has not been handed off.", error: true)
        }
        defer { sequenceTabs.remove(tab) }
        guard let view = try? browser.agentWebView(for: caller, tab: tab),
              let page = tabs.session(for: tab), page.webView === view, !view.isLoading else {
            return text("The sequence tab is unavailable or loading.", error: true)
        }

        do { try page.beginAgentInput() }
        catch { return text(error.localizedDescription, error: true) }
        var succeeded = false
        defer { page.endAgentInput(succeeded: succeeded) }

        let owner = caller.id
        let navigation = page.loadingNavigationID
        let url = view.url
        let title = view.title
        let order = tabs.agentTabs(of: caller)
        let dialogs = page.agentDialogCount
        let sequenceID = UUID().uuidString
        func check() throws {
            try page.requireAgentControl()
            guard tabs.agentCallers[owner] === caller, tabs.agentTabs(of: caller) == order,
                  tabs.session(for: tab) === page, caller.interventions[tab] == nil,
                  page.webView === view, !view.isLoading, view.url == url, view.title == title,
                  page.loadingNavigationID == navigation, page.agentDialogCount == dialogs else {
                throw ActionError("pageChanged")
            }
        }

        let receipt: DevMCPReceipt
        do {
            try check()
            let (saved, inserted) = try await receipts.reserve(
                DevMCPReceipt(id: plan.id, workspace: workspace, tab: tab, action: "sequence", created: Date())
            )
            guard inserted else { return receiptResponse(saved.response) }
            receipt = saved
        } catch {
            return text("Could not reserve the sequence receipt. No step was dispatched.", error: true)
        }

        var completed = 0
        var inFlight: Int?
        var reason = "preflightFailed"
        do {
            try check()
            _ = try await page.agentScript("__nookSequence.begin(id)", arguments: ["id": sequenceID])
            var prepared: [DevMCPSequencePlan.Step] = []
            for step in plan.steps {
                try check()
                let spec = Self.targetSpec(step.arguments.filter { $0.key != "text" })
                let ref = try await page.agentScript("return __nookSequence.preflight(spec, action, id, value)",
                                                     arguments: ["spec": spec, "action": step.action.rawValue,
                                                                 "id": sequenceID, "value": step.arguments["value"] ?? ""]) as? String
                guard let ref else { throw ActionError("preflightFailed") }
                var arguments = step.arguments
                if !ref.isEmpty {
                    arguments.removeValue(forKey: "selector")
                    arguments["ref"] = ref
                }
                prepared.append(.init(action: step.action, arguments: arguments))
            }

            for step in prepared {
                reason = "pageChanged"
                try check()
                reason = "receiptUnavailable"
                let index = completed + 1
                _ = try await receipts.record(receipt, evidence: .sequenceRunning,
                                              progress: .init(completed: completed, inFlight: index, reason: nil))
                inFlight = index
                reason = "pageChanged"
                try check()
                reason = "stepFailed"
                switch step.action {
                case .fill:
                    _ = try await fill(page, spec: Self.targetSpec(step.arguments), step.arguments,
                                       sequenceID: sequenceID, check: check)
                case .setDisclosure:
                    _ = try await page.agentInputScript("__nookSequence.setDisclosure(ref, open, id)",
                                                   arguments: ["ref": step.arguments["ref"] ?? "",
                                                               "open": step.arguments["open"] ?? false, "id": sequenceID])
                case .expect:
                    let report = await expect(step.arguments, session: page, sequenceID: sequenceID, check: check)
                    guard report["isError"] as? Bool == false else { throw ActionError("expectationUnmet") }
                case .clickElement, .press, .uploadFile:
                    throw ActionError("explicitCallRequired")
                }

                if step.action.risk == .classifyTarget {
                    try await Task.sleep(for: .milliseconds(300))
                }
                reason = "pageChanged"
                try check()
                _ = try await page.agentScript("__nookSequence.check(id)", arguments: ["id": sequenceID])
                try check()
                completed = index
                inFlight = nil
                reason = "receiptUnavailable"
                _ = try await receipts.record(receipt, evidence: .sequenceRunning,
                                              progress: .init(completed: completed, inFlight: nil, reason: nil))
            }
            let saved = try await receipts.record(receipt, evidence: .sequenceCompleted,
                                                  progress: .init(completed: completed, inFlight: nil, reason: nil))
            succeeded = true
            return receiptResponse(saved.response, report: text("Completed \(completed) sequence steps."))
        } catch {
            if Task.isCancelled { reason = "cancelled" }
            if !Task.isCancelled, let action = error as? ActionError, action.message == "expectationUnmet" {
                reason = action.message
                inFlight = nil
            }
            let saved = try? await receipts.record(receipt, evidence: .sequenceStopped,
                                                   progress: .init(completed: completed, inFlight: inFlight, reason: reason))
            return receiptResponse(saved?.response ?? receipt.response,
                                   report: text("Sequence stopped after \(completed) completed steps.", error: true))
        }
    }
}
