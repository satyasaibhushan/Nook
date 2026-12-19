// Licensed under GPL-3.0. See LICENSE.

import Foundation
import NookWeb

extension DevMCPServer {
    static let observationTools = [
        AIToolDefinition(
            name: "observe",
            description: "Read the selected agent tab's recent changes, including navigation, DOM activity, short-lived alerts, live regions and busy states in its main document and discovered open shadow roots. Returns typed counts and timestamps without page text or addresses. Omit cursor for retained history; pass a cursor to read changes after it. A stale cursor missed evicted events; reset means the cursor is from another tab or view lifetime. Both return the retained history and a fresh cursor.",
            parameters: ["type": "object", "properties": ["cursor": ["type": "string"]]]
        ),
        AIToolDefinition(
            name: "wait_for_change",
            description: "Wait for the selected agent tab to advance past an observe cursor. Optionally pass kinds to wait only for matching batches. A timeout advances past unrelated events. A stale or reset cursor requires resync. Alternatively pass cursors mapping one to five named tabs to their observe cursors instead of tab and cursor. Returns the first matching tab. Retain the other cursors. Use expect for a page condition.",
            parameters: ["type": "object", "properties": [
                "cursors": ["type": "object", "minProperties": 1, "maxProperties": 5, "additionalProperties": ["type": "string"]],
                "cursor": ["type": "string"],
                "kinds": ["type": "array", "minItems": 1,
                          "items": ["type": "string", "enum": AgentObservationEvent.Kind.allCases.map(\.rawValue)]],
                "timeout": ["type": "number", "description": "Seconds to wait, default 5, maximum 20."]
            ]]
        ),
    ]

    func runObservation(_ name: String, args: [String: Any], session: PageSession?,
                        caller: AgentCaller?, tabs: TabsController) async -> [String: Any] {
        var source: String?
        let cursor = args["cursor"] as? String
        if args["cursor"] != nil, cursor == nil { return text("Cursor must be a string.", error: true) }
        let read: AgentObservation.Read
        if name == "wait_for_change" {
            let seconds = (args["timeout"] as? NSNumber)?.doubleValue ?? 5
            guard seconds.isFinite else { return text("Timeout must be finite.", error: true) }
            var kinds = Set<AgentObservationEvent.Kind>()
            if let filter = args["kinds"] {
                guard let names = filter as? [String], !names.isEmpty else {
                    return text("Pass a nonempty array of event kinds.", error: true)
                }
                for name in names {
                    guard let kind = AgentObservationEvent.Kind(rawValue: name) else {
                        return text("Unknown event kind.", error: true)
                    }
                    kinds.insert(kind)
                }
            }
            let deadline = ContinuousClock.now + .seconds(min(max(seconds, 0), 20))
            if let input = args["cursors"] {
                guard let caller, args["tab"] == nil, cursor == nil, let cursors = input as? [String: String],
                      (1...5).contains(cursors.count) else {
                    return text("Pass cursors for one to five named tabs without tab or cursor.", error: true)
                }
                var sources: [(String, String, PageSession, AgentObservation)] = []
                for (name, since) in cursors {
                    guard !name.isEmpty, let id = tabs.agentTab(named: name, of: caller),
                          let page = tabs.session(for: id), let log = page.agentObservation else {
                        return text("Each entry must name a loaded tab in this workspace.", error: true)
                    }
                    sources.append((name, since, page, log))
                }
                for (_, _, page, _) in sources { page.agentWaitCount += 1 }
                defer { for (_, _, page, _) in sources { page.agentWaitCount -= 1 } }
                let filter = kinds
                let winner = await withTaskGroup(of: (String, AgentObservation.Read).self) { group in
                    for (name, since, _, log) in sources {
                        group.addTask {
                            (name, await log.wait(after: since, until: deadline, kinds: filter))
                        }
                    }
                    let first = await group.next()
                    group.cancelAll()
                    return first
                }
                guard let (name, batch) = winner, let id = tabs.agentTab(named: name, of: caller),
                      sources.contains(where: { $0.0 == name && $0.2.itemID == id }) else {
                    return text("Observed tab closed or changed ownership.", error: true)
                }
                source = name
                read = batch
            } else {
                guard let cursor, let session, let observation = session.agentObservation else {
                    return text("Pass a cursor from observe and select a loaded tab.", error: true)
                }
                session.agentWaitCount += 1
                defer { session.agentWaitCount -= 1 }
                read = await observation.wait(after: cursor, until: deadline, kinds: kinds)
            }
            if Task.isCancelled { return text("Observation wait cancelled.", error: true) }
        } else {
            guard let observation = session?.agentObservation else {
                return text("Observation unavailable. Select a loaded agent tab.", error: true)
            }
            read = observation.read(since: cursor)
        }
        let status = name == "wait_for_change" && read.status == .current && read.events.isEmpty
            ? "timedOut" : read.status.rawValue
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var payload: [String: Any] = [
            "cursor": read.cursor,
            "status": status,
            "events": read.events.map { event in
                [
                    "sequence": event.seq,
                    "timestamp": formatter.string(from: event.timestamp),
                    "changes": Dictionary(uniqueKeysWithValues: event.changes.map { ($0.key.rawValue, $0.value) }),
                    "summary": event.summary,
                ] as [String: Any]
            },
        ]
        payload["tab"] = source
        var result = text(json(payload))
        result["structuredContent"] = payload
        return result
    }
}
