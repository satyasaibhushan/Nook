// Licensed under GPL-3.0. See LICENSE.
import Foundation
import NookWeb

extension DevMCPServer {
    static let extractionTools: [AIToolDefinition] = [
        AIToolDefinition(
            name: "inspect_form",
            description: "Inspect visible form controls and submit readiness from DOM validation. Optionally scope by CSS selector or snapshot ref. Returns labels, refs, required, missing and invalid states, and select option labels. Field values are omitted. Unknown readiness is null.",
            parameters: ["type": "object", "properties": [
                "selector": ["type": "string"], "ref": ["type": "string"],
            ]]
        ),
        AIToolDefinition(
            name: "query_rows",
            description: "Extract named fields using CSS selectors relative to each matching row. Missing fields are null. Set href on a field to return text and an HTTP(S) link without its query or fragment. Optional scroll collects across bounded viewport steps, deduplicates by keyField or extracted fields, and restores the starting position. Scroll the selected scope, document, or a nested scroll container.",
            parameters: ["type": "object", "required": ["rowSelector", "fields"], "properties": [
                "selector": ["type": "string"], "ref": ["type": "string"],
                "rowSelector": ["type": "string"], "limit": ["type": "integer", "minimum": 1, "maximum": 200],
                "fields": ["type": "array", "minItems": 1, "maxItems": 15, "items": [
                    "type": "object", "required": ["name", "selector"], "properties": [
                        "name": ["type": "string"], "selector": ["type": "string"],
                        "href": ["type": "boolean"],
                    ],
                ]],
                "keyField": ["type": "string"],
                "scroll": ["type": "object", "properties": [
                    "selector": ["type": "string"],
                    "steps": ["type": "integer", "minimum": 1, "maximum": 10],
                    "waitMs": ["type": "integer", "minimum": 50, "maximum": 500],
                ]],
            ]]
        ),
    ]

    func extractPage(_ name: String, _ args: [String: Any], session: PageSession) async throws -> [String: Any] {
        func string(_ value: Any?, max: Int = 1000) -> String? {
            guard let value = value as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  value.utf8.count <= max else { return nil }
            return value
        }
        var request: [String: Any] = [:]
        for key in ["selector", "ref"] where args[key] != nil {
            guard let value = string(args[key]) else { return text("Pass a valid \(key).", error: true) }
            request[key] = value
        }
        guard request.count < 2 else { return text("Pass either ref or selector.", error: true) }
        switch name {
        case "inspect_form": break
        case "query_rows":
            guard let rowSelector = string(args["rowSelector"]),
                  let fields = args["fields"] as? [[String: Any]], (1...15).contains(fields.count) else {
                return text("Pass rowSelector and one to fifteen fields.", error: true)
            }
            var names = Set<String>()
            var fieldSpecs: [[String: Any]] = []
            for field in fields {
                guard let fieldName = string(field["name"], max: 100),
                      let selector = string(field["selector"]), names.insert(fieldName).inserted else {
                    return text("Each field needs a unique name and a selector.", error: true)
                }
                fieldSpecs.append(["name": fieldName, "selector": selector, "href": field["href"] as? Bool == true])
            }
            request["rowSelector"] = rowSelector
            request["fields"] = fieldSpecs
            request["limit"] = min(200, max(1, args["limit"] as? Int ?? 50))
            if let value = args["keyField"] {
                guard let key = value as? String, names.contains(key) else {
                    return text("keyField must name an extracted field.", error: true)
                }
                request["keyField"] = key
            }
            if let value = args["scroll"] {
                guard let scroll = value as? [String: Any] else {
                    return text("Pass scroll as an object.", error: true)
                }
                var spec: [String: Any] = [
                    "steps": min(10, max(1, scroll["steps"] as? Int ?? 5)),
                    "waitMs": min(500, max(50, scroll["waitMs"] as? Int ?? 150)),
                ]
                if let value = scroll["selector"] {
                    guard let selector = string(value) else { return text("Pass a valid scroll selector.", error: true) }
                    spec["selector"] = selector
                }
                request["scroll"] = spec
            }
        default: return text("Unknown extraction tool.", error: true)
        }
        let extracted = try await session.agentExtract(name, arguments: request)
        var result = text(json(extracted))
        result["structuredContent"] = extracted
        return result
    }
}
