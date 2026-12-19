// Licensed under GPL-3.0. See LICENSE.
// swiftc Nook/Managers/DevMCPServer/DevMCPSequencePlan.swift scripts/tests/DevMCPSequenceCheck.swift -o /tmp/sequencecheck && /tmp/sequencecheck
import Foundation

@main
enum DevMCPSequenceCheck {
    static func main() throws {
        let id = UUID()
        func plan(_ steps: [[String: Any]]) throws -> DevMCPSequencePlan {
            try .init(["actionId": id.uuidString, "steps": steps])
        }
        let fill: [String: Any] = ["action": "fill", "ref": "e1", "value": "sample"]
        let expect: [String: Any] = ["action": "expect", "selector": "#result", "count": 1, "timeout": 0]
        let disclosure: [String: Any] = ["action": "setDisclosure", "selector": "details", "open": true]
        let valid = try plan([fill, expect, disclosure])
        precondition(valid.id == id && valid.steps.map(\.action) == [.fill, .expect, .setDisclosure])
        for invalid in [
            ["action": "clickElement", "ref": "e1"],
            ["action": "press", "key": "Enter"],
            ["action": "uploadFile", "paths": ["/tmp/sample.txt"]],
            ["action": "evaluate", "code": "return true"],
            fill.merging(["submit": false]) { _, new in new },
            fill.merging(["tab": "other"]) { _, new in new },
            fill.merging(["selector": "#other"]) { _, new in new },
            expect.merging(["timeout": true]) { _, new in new },
            expect.merging(["count": 1.5]) { _, new in new },
            disclosure.merging(["open": 1]) { _, new in new },
            ["action": "expect", "state": "checked"],
        ] {
            do {
                _ = try plan([fill, invalid])
                preconditionFailure("Invalid second step was accepted")
            } catch let error as DevMCPSequencePlan.Invalid {
                precondition(error.step == 2)
            }
        }
        for steps in [[], Array(repeating: fill, count: 9)] {
            do {
                _ = try plan(steps)
                preconditionFailure("Invalid sequence length was accepted")
            } catch let error as DevMCPSequencePlan.Invalid {
                precondition(error.step == nil)
            }
        }
    }
}
