// Licensed under GPL-3.0. See LICENSE.
// swiftc Nook/Managers/DevMCPServer/DevMCPRecovery.swift scripts/tests/DevMCPRecoveryCheck.swift -o /tmp/recoverycheck && /tmp/recoverycheck
import Foundation

@main
struct DevMCPRecoveryCheck {
    static func main() {
        let uncertain = DevMCPRecovery.advice(evidence: "dispatchUncertain", message: "Target is ambiguous. Private text")
        precondition(uncertain == ["code": "outcome_unknown", "reason": "ambiguous", "nextTool": "snapshot"])
        precondition(DevMCPRecovery.advice(evidence: "expectationUnmet", message: nil)?["nextTool"] == "expect")
        precondition(DevMCPRecovery.advice(evidence: "reserved", message: nil)?["nextTool"] == "action_receipt")
        precondition(DevMCPRecovery.advice(evidence: "expectationPassed", message: "ambiguous") == nil)
        precondition(DevMCPRecovery.advice(evidence: "actionReturned", message: nil) == nil)
        let denied = DevMCPRecovery.advice(evidence: "preflightFailed", message: "Input paused for the person.")
        precondition(denied?["code"] == "preflight_failed" && denied?["nextTool"] == "handoff_status")
    }
}
