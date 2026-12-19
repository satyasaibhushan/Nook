// Licensed under GPL-3.0. See LICENSE.
import CoreFoundation
import Foundation

struct DevMCPSequencePlan {
    enum Action: String {
        case fill, expect, setDisclosure, clickElement, press, uploadFile

        enum Risk: Equatable { case readOnly, classifyTarget, explicitCall }

        var risk: Risk {
            switch self {
            case .expect: .readOnly
            case .fill, .setDisclosure: .classifyTarget
            case .clickElement, .press, .uploadFile: .explicitCall
            }
        }
    }

    struct Step {
        let action: Action
        let arguments: [String: Any]
    }

    struct Invalid: Error {
        let step: Int?
        var message: String {
            if let step { return "Invalid or unsupported sequence step \(step)." }
            return "Pass an actionId UUID and one to eight sequence steps."
        }
    }

    let id: UUID
    let steps: [Step]

    init(_ arguments: [String: Any]) throws {
        guard Set(arguments.keys).isSubset(of: ["actionId", "steps", "tab", "workspace"]),
              ["tab", "workspace"].allSatisfy({ arguments[$0] == nil || Self.nonempty(arguments[$0]) }),
              let id = (arguments["actionId"] as? String).flatMap(UUID.init(uuidString:)),
              let entries = arguments["steps"] as? [[String: Any]], (1...8).contains(entries.count)
        else { throw Invalid(step: nil) }
        self.id = id
        steps = try entries.enumerated().map { index, entry in
            guard let action = (entry["action"] as? String).flatMap(Action.init(rawValue:)),
                  action.risk != .explicitCall else { throw Invalid(step: index + 1) }
            var args = entry
            args.removeValue(forKey: "action")
            let targets = ["ref", "selector"].filter { args[$0] != nil }
            guard targets.count <= 1, targets.allSatisfy({ Self.nonempty(args[$0]) }) else {
                throw Invalid(step: index + 1)
            }
            let allowed: Set<String>
            switch action {
            case .fill:
                allowed = ["ref", "selector", "value"]
                guard targets.count == 1, Self.validString(args["value"]) else { throw Invalid(step: index + 1) }
            case .setDisclosure:
                allowed = ["ref", "selector", "open"]
                guard targets.count == 1, Self.boolean(args["open"]) else { throw Invalid(step: index + 1) }
            case .expect:
                let predicates = ["url", "title", "state", "text", "value", "count"]
                allowed = Set(predicates + ["ref", "selector", "exact", "timeout"])
                guard predicates.contains(where: { args[$0] != nil }),
                      predicates.dropLast().allSatisfy({ args[$0] == nil || Self.validString(args[$0]) }),
                      (args["state"] == nil && args["value"] == nil) || !targets.isEmpty,
                      args["exact"] == nil || Self.boolean(args["exact"]),
                      args["state"] == nil || Self.states.contains(args["state"] as? String ?? "")
                else { throw Invalid(step: index + 1) }
                if let count = args["count"] {
                    guard args["selector"] != nil, let number = Self.number(count),
                          (0...10_000).contains(number), number.rounded() == number
                    else { throw Invalid(step: index + 1) }
                }
                if let timeout = args["timeout"] {
                    guard let number = Self.number(timeout), (0...2).contains(number)
                    else { throw Invalid(step: index + 1) }
                } else {
                    args["timeout"] = 1
                }
            case .clickElement, .press, .uploadFile:
                throw Invalid(step: index + 1)
            }
            guard Set(args.keys).isSubset(of: allowed) else { throw Invalid(step: index + 1) }
            return Step(action: action, arguments: args)
        }
    }

    private static let states: Set<String> = [
        "visible", "hidden", "attached", "detached", "enabled", "disabled", "checked", "unchecked", "focused", "filled"
    ]

    private static func validString(_ value: Any?) -> Bool {
        guard let string = value as? String else { return false }
        return string.utf8.count <= 4096
    }

    private static func nonempty(_ value: Any?) -> Bool {
        validString(value) && !(value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func boolean(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func number(_ value: Any) -> Double? {
        guard let number = value as? NSNumber, !boolean(value) else { return nil }
        return number.doubleValue
    }
}
