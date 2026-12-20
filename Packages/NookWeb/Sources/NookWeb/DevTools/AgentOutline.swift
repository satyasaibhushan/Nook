// Licensed under GPL-3.0. See LICENSE.
import Foundation

/// Keep control state separate from the outline. Text on a page can itself
/// look like a ref or a state marker, and must never be parsed as one.
public struct AgentOutline: Sendable {
    public let text: String
    let controls: [String: [String: String]]

    init?(_ result: Any?) {
        guard let object = result as? [String: Any], let outline = object["text"] as? String,
              let states = object["controls"] as? [String: [String: String]] else { return nil }
        text = outline
        controls = states
    }

    public func changes(since previous: AgentOutline) -> String {
        var lines: [String] = []
        for key in controls.keys.sorted() {
            guard let current = controls[key], let old = previous.controls[key], current != old else { continue }
            var changes: [String] = []
            for field in Set(old.keys).union(current.keys).sorted() where old[field] != current[field] {
                if field == "value" || field == "name" {
                    changes.append(field + " changed")
                } else {
                    changes.append(field + "=" + (current[field] ?? "unset"))
                }
            }
            lines.append("[ref=\(key)] " + changes.joined(separator: ", "))
            if lines.count == 20 { break }
        }
        let diff = DevHandoff.snapshotDiff(old: previous.text, new: text)
        guard !lines.isEmpty else { return diff }
        if previous.text != text { lines.append(diff) }
        return (["Control changes (up to 20):"] + lines).joined(separator: "\n")
    }
}
