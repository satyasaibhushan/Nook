// Licensed under GPL-3.0. See LICENSE.

import Foundation

public struct AgentObservationEvent: DevLogEntry, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case interventionCompleted
        case navigationStarted, navigationCommitted, navigationFinished, navigationFailed, addressChanged
        case domChanged, alertAppeared, alertUpdated, alertDisappeared
        case statusAppeared, statusUpdated, statusDisappeared, busyStarted, busyEnded
    }

    public var id = 0
    public var seq = 0
    public var key: String? { nil }
    public let timestamp: Date
    public let changes: [Kind: Int]

    public var summary: String {
        Kind.allCases.compactMap { kind in
            changes[kind].map { "\(kind.rawValue) ×\($0)" }
        }.joined(separator: ", ")
    }
}

/// A live tab's history. Cursors identify the view lifetime and the last event read.
@MainActor
public final class AgentObservation {
    public struct Read: Sendable {
        public enum Status: String, Sendable { case initial, current, stale, reset, unavailable }
        public let cursor: String
        public let status: Status
        public let events: [AgentObservationEvent]
    }

    private var generation = UUID()
    private var history = DevLog<AgentObservationEvent>(capacity: 128)
    private var available = true
    private struct Waiter {
        let cursor: String
        let kinds: Set<AgentObservationEvent.Kind>
        let continuation: CheckedContinuation<Read, Never>
    }
    private var waiters: [UUID: Waiter] = [:]

    public var cursor: String { "\(generation.uuidString):\(history.lastSeq)" }

    public func read(since cursor: String?) -> Read {
        let current = self.cursor
        guard available else { return Read(cursor: current, status: .unavailable, events: []) }
        guard let cursor else { return Read(cursor: current, status: .initial, events: history.items) }
        let parts = cursor.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == generation.uuidString,
              let seq = Int(parts[1]), seq >= 0, seq <= history.lastSeq else {
            return Read(cursor: current, status: .reset, events: history.items)
        }
        let status: Read.Status = seq < history.dropped ? .stale : .current
        return Read(cursor: current, status: status, events: history.since(seq))
    }

    func record(_ kind: AgentObservationEvent.Kind) {
        append([kind: 1])
    }

    func ingest(_ body: Any) {
        guard let payload = body as? [String: Int] else { return }
        var changes: [AgentObservationEvent.Kind: Int] = [:]
        for kind in Self.domKinds {
            if let count = payload[kind.rawValue], (1...512).contains(count) { changes[kind] = count }
        }
        append(changes)
    }

    private static let domKinds: [AgentObservationEvent.Kind] = [
        .domChanged, .alertAppeared, .alertUpdated, .alertDisappeared,
        .statusAppeared, .statusUpdated, .statusDisappeared, .busyStarted, .busyEnded,
    ]

    private func append(_ changes: [AgentObservationEvent.Kind: Int]) {
        guard available, !changes.isEmpty else { return }
        history.append(AgentObservationEvent(timestamp: Date(), changes: changes))
        wakeWaiters(changes: changes)
    }

    func reset(available: Bool = true) {
        self.available = available
        generation = UUID()
        history = DevLog(capacity: history.capacity)
        wakeWaiters()
    }

    /// Checks and subscribes on the same actor, so changes during an async probe are visible.
    public func wait(after cursor: String, until deadline: ContinuousClock.Instant,
                     kinds: Set<AgentObservationEvent.Kind> = []) async -> Read {
        let initial = filteredRead(cursor, kinds: kinds)
        guard initial.status == .current, initial.events.isEmpty,
              !Task.isCancelled, deadline > .now else { return initial }
        let id = UUID()
        let timer = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            self?.resumeWaiter(id)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiters[id] = Waiter(cursor: initial.cursor, kinds: kinds, continuation: continuation)
            }
        } onCancel: {
            Task { @MainActor in self.resumeWaiter(id) }
        }
    }

    private func filteredRead(_ cursor: String, kinds: Set<AgentObservationEvent.Kind>) -> Read {
        let result = read(since: cursor)
        guard !kinds.isEmpty else { return result }
        return Read(cursor: result.cursor, status: result.status,
                    events: result.events.filter { !kinds.isDisjoint(with: $0.changes.keys) })
    }

    private func resumeWaiter(_ id: UUID) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        // Capture the matching batch now. A subsequent burst can evict it before the task resumes.
        waiter.continuation.resume(returning: filteredRead(waiter.cursor, kinds: waiter.kinds))
    }

    private func wakeWaiters(changes: [AgentObservationEvent.Kind: Int]? = nil) {
        for (id, waiter) in waiters {
            if let changes, !waiter.kinds.isEmpty, waiter.kinds.isDisjoint(with: changes.keys) { continue }
            resumeWaiter(id)
        }
    }
}
