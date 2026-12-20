// Licensed under GPL-3.0. See LICENSE.
import Foundation

/// Recovery advice is informational only. Only receipt evidence, never page
/// text or a JavaScript exception, defines whether an action was dispatched.
enum DevMCPRecovery {
    static func advice(evidence: String, message: String?) -> [String: String]? {
        let code: String
        let next: String
        switch evidence {
        case "requestTimedOut", "reserved", "dispatchUncertain":
            code = "outcome_unknown"
            next = "action_receipt"
        case "expectationUnmet":
            code = "confirmation_missing"
            next = "expect"
        case "preflightFailed":
            code = "preflight_failed"
            next = "snapshot"
        default:
            return nil
        }
        var advice = ["code": code, "nextTool": next]
        if let message {
            let lower = message.lowercased()
            let hints = [
                ("ambiguous", "ambiguous", "snapshot"), ("multiple matches", "ambiguous", "snapshot"),
                ("ref is stale", "stale_ref", "snapshot"), ("identity changed", "ref_drifted", "snapshot"),
                ("did not retain", "field_rejected", "inspect_form"), ("is covered", "covered", "snapshot"),
                ("is disabled", "disabled", "inspect_form"), ("input paused", "paused", "handoff_status"),
                ("verification already matches", "already_satisfied", "snapshot")
            ]
            if let (_, hint, tool) = hints.first(where: { lower.contains($0.0) }) {
                advice["reason"] = hint
                advice["nextTool"] = tool
            }
        }
        return advice
    }
}
