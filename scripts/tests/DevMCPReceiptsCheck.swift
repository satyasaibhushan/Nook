// Licensed under GPL-3.0. See LICENSE.
// swiftc Nook/Managers/DevMCPServer/DevMCPReceipts.swift scripts/tests/DevMCPReceiptsCheck.swift -o /tmp/receiptcheck && /tmp/receiptcheck
import Foundation

@main
struct DevMCPReceiptsCheck {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("receipts.sqlite")
        let store = DevMCPReceipts(file: file)
        let tab = UUID()
        let workspace = DevMCPReceipts.workspaceKey(name: "Synthetic Workspace", folder: UUID())
        let other = DevMCPReceipts.workspaceKey(name: "Other Workspace", folder: UUID())
        let same = DevMCPReceipts.workspaceKey(name: "synthetic workspace", folder: UUID())
        precondition(workspace == same && workspace != other)
        let action = DevMCPReceipt(id: UUID(), workspace: workspace, tab: tab, action: "clickElement", created: Date())
        let first = try await store.reserve(action)
        precondition(first.inserted && first.0.outcome == .pending)

        let reopened = DevMCPReceipts(file: file)
        let saved = try await reopened.lookup(action.id, workspace: workspace)
        precondition(saved?.evidence == .reserved && saved?.tab == tab)
        let outside = try await reopened.lookup(action.id, workspace: other)
        precondition(outside == nil)
        let duplicate = try await reopened.reserve(
            DevMCPReceipt(id: action.id, workspace: workspace, tab: UUID(), action: "press", created: Date())
        )
        precondition(!duplicate.inserted && duplicate.0.tab == tab && duplicate.0.action == "clickElement")

        let completed = try await store.record(action, evidence: .actionReturned)
        precondition(completed.outcome == .pending)
        let unmet = try await store.record(action, evidence: .expectationUnmet)
        precondition(unmet.outcome == .pending)
        let verified = try await reopened.record(action, evidence: .expectationPassed)
        precondition(verified.outcome == .verified)
        let later = try await store.record(action, evidence: .expectationUnmet)
        precondition(later.outcome == .verified && later.evidence == .expectationPassed)

        let rejected = DevMCPReceipt(id: UUID(), workspace: workspace, tab: nil, action: "fill", created: Date())
        _ = try await store.reserve(rejected)
        let failed = try await store.record(rejected, evidence: .preflightFailed)
        precondition(failed.outcome == .failed)
        let restarted = try await reopened.lookup(rejected.id, workspace: workspace)
        precondition(restarted?.outcome == .failed)

        let sequence = DevMCPReceipt(id: UUID(), workspace: workspace, tab: tab, action: "sequence", created: Date())
        _ = try await store.reserve(sequence)
        _ = try await store.record(sequence, evidence: .sequenceRunning,
                                   progress: .init(completed: 0, inFlight: 1, reason: nil))
        _ = try await store.record(sequence, evidence: .sequenceRunning,
                                   progress: .init(completed: 1, inFlight: 2, reason: nil))
        let replay = try await reopened.reserve(sequence)
        precondition(!replay.inserted && replay.0.response["completedSteps"] == "1")
        precondition(replay.0.response["inFlightStep"] == "2")
        let stopped = try await store.record(sequence, evidence: .sequenceStopped,
                                             progress: .init(completed: 1, inFlight: 2, reason: "pageChanged"))
        precondition(stopped.outcome == .pending && stopped.response["stopReason"] == "pageChanged")

        let extra = DevMCPReceipt(id: UUID(), workspace: other, tab: tab, action: "press", created: Date())
        async let one = store.reserve(extra)
        async let two = reopened.reserve(extra)
        let results = try await [one, two]
        precondition(results.filter(\.inserted).count == 1)
        for _ in 0..<1025 {
            _ = try await store.reserve(DevMCPReceipt(id: UUID(), workspace: workspace, tab: tab, action: "fill", created: Date()))
        }
        let original = try await store.lookup(action.id, workspace: workspace)
        precondition(original?.outcome == .verified)
        let persisted = try Data(contentsOf: file)
        precondition(persisted.range(of: Data("Synthetic Workspace".utf8)) == nil)
        let laterDate = Date().addingTimeInterval(8 * 24 * 60 * 60)
        let expired = try await store.lookup(action.id, workspace: workspace, now: laterDate)
        precondition(expired == nil)
        let recent = DevMCPReceipt(id: UUID(), workspace: other, tab: tab, action: "press", created: laterDate)
        _ = try await store.reserve(recent, now: laterDate)
        let cleared = try await store.lookup(action.id, workspace: workspace)
        precondition(cleared == nil)
        try Data("invalid".utf8).write(to: file, options: .atomic)
        do {
            _ = try await store.reserve(extra)
            preconditionFailure("An unreadable store must block dispatch.")
        } catch DevMCPReceipts.StoreError.unavailable {}
        print("DevMCP receipt checks passed")
    }
}
