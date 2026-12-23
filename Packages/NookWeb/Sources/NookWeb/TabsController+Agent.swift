// Licensed under GPL-3.0. See LICENSE.
//
//  TabsController+Agent.swift
//  NookWeb
//
//  The Agent space: where DevMCP agents browse. Each connected agent (an MCP session) is a
//  caller with a folder of its own tabs and a website data store of its own, empty or holding a
//  one-way copy of one space's cookies. The site may still use the same server session.
//  Agent activity never changes the space a window shows; the person opens the space to watch,
//  and a window there stays with the agent whose tab the person picked.
//

import Foundation
import WebKit
import NookTabsCore

/// One connected agent: its folder of tabs in the Agent space, the tab its tools act on, and the
/// data store its pages use.
@MainActor
@Observable
public final class AgentCaller {
    /// The MCP session id, with the workspace after it for a connection's further workspaces
    /// (`TabsController.agentCallerID`). A detached caller takes the id of the one reattaching it.
    public internal(set) var id: String
    /// The workspace name the agent passed, or the client name, with the logins it borrowed,
    /// shown as its folder's title.
    public let label: String
    /// The `workspace` name the agent passed, if any.
    public let workspace: String?
    /// The name of the space whose cookies seed new browsing sessions, or nil for none.
    public let logins: String?
    let loginSpaceID: UUID?
    public let folderID: UUID
    /// The tab tools act on; `TabsController.agentCurrentTab(of:)` falls back when it is gone.
    public internal(set) var currentTab: UUID?
    /// Tabs opened with a `tab` name, so workers sharing one connection each keep their own
    /// tab without moving `currentTab` under the others.
    @ObservationIgnored public internal(set) var tabNames: [String: UUID] = [:]
    @ObservationIgnored public internal(set) var profile: Profile
    /// Tool calls of this caller running now.
    @ObservationIgnored public var callsInFlight = 0
    /// A script in one tab can reach same-origin tabs. Keep MCP evaluate and vault fills
    /// in separate workspaces, including when a connection reattaches.
    @ObservationIgnored public var evaluatedJavaScript = false
    @ObservationIgnored public var secretFillInProgress = false
    @ObservationIgnored public var attemptedSecretWrite = false
    /// Set while its pages are out of the window for being idle.
    @ObservationIgnored public var isParked = false
    /// The size its pages render at, in points; nil follows the window. A window showing the
    /// Agent space renders them at its own size.
    @ObservationIgnored public var viewport: CGSize?
    @ObservationIgnored public var idleTask: Task<Void, Never>?
    /// Set once its connection dropped with tabs open: it keeps its folder, store and tab names
    /// until a new connection reattaches it by workspace name or its tabs close.
    public internal(set) var isDetached = false
    /// Tabs handed to the person, with why. Idle closing leaves a caller with one alone.
    public internal(set) var interventions: [UUID: AgentIntervention] = [:]
    @ObservationIgnored var transferOffer: AgentTransferOffer?
    @ObservationIgnored var receivedTransfer = false

    /// The name a new connection passes as `workspace` to reattach it.
    public var workspaceName: String { workspace ?? label }

    init(id: String, label: String, workspace: String?, logins: String?, loginSpaceID: UUID?, folderID: UUID, profile: Profile) {
        self.id = id
        self.label = label
        self.workspace = workspace
        self.logins = logins
        self.loginSpaceID = loginSpaceID
        self.folderID = folderID
        self.profile = profile
    }
}

public struct AgentIntervention: Identifiable {
    public let id: UUID
    public let tabID: UUID
    public let workspace: String
    public let reason: String
    public internal(set) var completed: Bool
}

struct AgentTransferOffer {
    let code: UUID
    let tabID: UUID
    let expires: ContinuousClock.Instant
}

public enum AgentTransferError: LocalizedError, Equatable {
    case unsafeWorkspace, occupiedRecipient, unavailableOffer

    public var errorDescription: String? {
        switch self {
        case .unsafeWorkspace:
            return "Transfer requires one loaded tab, no handoffs, and an idle connection. It includes the workspace's entire website data store."
        case .occupiedRecipient:
            return "Accept from a different connection with no workspace."
        case .unavailableOffer:
            return "Transfer offer is invalid, expired, or no longer available."
        }
    }
}

public enum AgentCallerError: LocalizedError {
    case noSpace
    case unknownLogins(String, available: [String])
    case workspaceClosed
    case tabNameInUse(String)
    case workspaceInUse(String)
    case workspaceNeeded([String])
    case tooManyTabs(limit: Int, scope: String)
    case noLogins

    public var errorDescription: String? {
        switch self {
        case .workspaceInUse(let name):
            return "Workspace \(name) belongs to another live connection. Pick another workspace name."
        case .workspaceNeeded(let names):
            return "This connection has several workspaces open. Pass workspace with one of: \(names.joined(separator: ", "))."
        case .tooManyTabs(let limit, let scope):
            return "\(scope) already has \(limit) tabs open, the limit. Close finished ones with closeTabs, or reuse one with navigateToURL and its tab name."
        case .noLogins:
            return "This workspace has no logins to refresh. Close its tabs (closeTabs all: true) and open one with logins set to a space."
        case .noSpace: return "No space to make the Agent space next to"
        case .workspaceClosed: return "The agent workspace closed before the tab could open. Retry the request."
        case .tabNameInUse(let name): return "A tab named \(name) is already open."
        case .unknownLogins(let name, let available):
            return "No space named \(name). logins takes one of: \(available.joined(separator: ", ")), or none."
        }
    }
}

extension TabsController {
    public var agentSpaceID: UUID? { tree.agentSpace?.id }

    public func isInAgentSpace(_ itemID: UUID) -> Bool {
        guard let agent = agentSpaceID else { return false }
        return tree.spaceID(of: itemID) == agent
    }

    /// The Agent space, made on first use.
    @discardableResult
    public func ensureAgentSpace() -> UUID? {
        if let existing = agentSpaceID { return existing }
        var made: UUID?
        perform(.main, "agentSpace", undoable: false) { tree in
            guard let result = tree.ensureAgentSpace(loginsFrom: nil) else { throw TreeError.missingSpace }
            made = result.id
            return result.change
        }
        return made
    }

    // MARK: - Callers

    /// Names `logins` accepts: the person's spaces.
    public var agentLoginChoices: [String] {
        tree.orderedSpaces.filter { !$0.isAgent }.map(\.name)
    }

    /// Most tabs one caller may open itself, and the whole Agent space. Each is a live page with
    /// its own WebContent process, and past these agents mostly leak tabs rather than use them.
    public static let agentTabLimit = 10
    public static let agentSpaceTabLimit = 30

    /// Starts a caller's folder. A named space seeds the store when its first tab opens.
    /// Agent space tabs no live caller owns are left from an earlier run and close.
    public func startAgentCaller(id: String, name: String, logins: String?, workspace: String? = nil) throws -> AgentCaller {
        if let existing = agentCallers[id] { return existing }
        let source: SpaceRecord?
        if let logins {
            guard let space = tree.orderedSpaces.first(where: { !$0.isAgent && $0.name.caseInsensitiveCompare(logins) == .orderedSame })
            else { throw AgentCallerError.unknownLogins(logins, available: agentLoginChoices) }
            source = space
        } else {
            source = nil
        }
        guard let agent = ensureAgentSpace() else { throw AgentCallerError.noSpace }
        endEmptyDetachedAgentCallers()
        closeOrphanedAgentTabs(in: agent)

        let label = uniqueAgentLabel("\(workspace ?? name) · \(source?.name ?? "No logins")")
        let lastFolder = tree.children(of: .tabs(spaceID: agent)).last?.id
        let folderID = UUID()
        guard perform(.main, "agentCaller", undoable: false, {
            try $0.createFolder(id: folderID, title: label, in: .tabs(spaceID: agent), after: lastFolder)
        }) != nil else { throw AgentCallerError.noSpace }
        openFolder(folderID)
        let caller = AgentCaller(id: id, label: label, workspace: workspace, logins: source?.name, loginSpaceID: source?.id,
                                 folderID: folderID, profile: agentProfile(label: label))
        agentCallers[id] = caller
        return caller
    }

    // A connection's first workspace has the connection's own id. Subagents share their parent's
    // connection, so each further workspace is a caller of its own, with its own store and tabs.
    private static let agentWorkspaceSeparator: Character = "\n"

    /// The connection a caller id belongs to.
    public static func agentConnection(of id: String) -> String {
        String(id.prefix { $0 != agentWorkspaceSeparator })
    }

    public func agentCallers(ofConnection connection: String) -> [AgentCaller] {
        agentCallers.values.filter { Self.agentConnection(of: $0.id) == connection }.sorted { $0.label < $1.label }
    }

    /// The caller id a call on `connection` naming `workspace` uses, whether or not it exists yet.
    /// Throws when it names none and the connection has several open: the call could reach a page
    /// that belongs to another of its workers.
    public func agentCallerID(connection: String, workspace: String?) throws -> String {
        let open = agentCallers(ofConnection: connection).filter { isAgentCallerInUse($0) }
        guard let workspace else {
            if open.count > 1 { throw AgentCallerError.workspaceNeeded(open.map(\.workspaceName)) }
            return open.first?.id ?? connection
        }
        if let named = open.first(where: { $0.workspaceName.caseInsensitiveCompare(workspace) == .orderedSame }) {
            return named.id
        }
        // An unused first workspace makes room for the new one.
        guard open.contains(where: { $0.id == connection }) else { return connection }
        return connection + String(Self.agentWorkspaceSeparator) + workspace.lowercased()
    }

    /// Has tabs, or a call running that may be opening one.
    private func isAgentCallerInUse(_ caller: AgentCaller) -> Bool {
        tree.item(caller.folderID) != nil && (caller.callsInFlight > 0 || !agentTabs(of: caller).isEmpty)
    }

    /// Closes caller `id`'s folder and tabs and drops its data store.
    public func endAgentCaller(_ id: String) {
        guard let caller = agentCallers.removeValue(forKey: id) else { return }
        caller.idleTask?.cancel()
        remove(caller.folderID, promotingChildren: false, archiving: nil)
        caller.profile.destroyEphemeralDataStore()
    }

    /// Called when caller `id`'s connection is gone. With tabs open it detaches, keeping its folder,
    /// store and tab names for a connection that passes its workspace name; otherwise it ends.
    /// A client closes an idle connection after a couple of minutes, mid-task for the agent.
    public func detachAgentCaller(_ id: String) {
        guard let caller = agentCallers[id] else { return }
        guard tree.item(caller.folderID) != nil, !agentTabs(of: caller).isEmpty else {
            endAgentCaller(id)
            return
        }
        caller.transferOffer = nil
        caller.isDetached = true
    }

    private func reassignAgentCaller(_ caller: AgentCaller, to session: String) {
        agentCallers.removeValue(forKey: caller.id)
        caller.transferOffer = nil
        caller.receivedTransfer = false
        caller.id = session
        caller.isDetached = false
        agentCallers[session] = caller
    }

    /// Offers the whole single-tab workspace without copying its store or replacing the page.
    public func offerAgentTransfer(from session: String, now: ContinuousClock.Instant = .now) throws -> UUID {
        guard let caller = agentCallers[session], let tabID = transferableTab(of: caller) else {
            throw AgentTransferError.unsafeWorkspace
        }
        let code = UUID()
        caller.transferOffer = AgentTransferOffer(code: code, tabID: tabID, expires: now.advanced(by: .seconds(120)))
        return code
    }

    public func acceptAgentTransfer(_ code: UUID, to session: String, now: ContinuousClock.Instant = .now) throws -> AgentCaller {
        guard agentCallers[session] == nil else { throw AgentTransferError.occupiedRecipient }
        guard let caller = agentCallers.values.first(where: { $0.transferOffer?.code == code }),
              let offer = caller.transferOffer, now < offer.expires else {
            throw AgentTransferError.unavailableOffer
        }
        guard transferableTab(of: caller) == offer.tabID else { throw AgentTransferError.unsafeWorkspace }
        reassignAgentCaller(caller, to: session)
        caller.receivedTransfer = true
        return caller
    }

    private func transferableTab(of caller: AgentCaller) -> UUID? {
        let open = agentTabs(of: caller)
        guard !caller.isDetached, caller.callsInFlight == 0, open.count == 1,
              let tabID = open.first, session(for: tabID)?.webView != nil,
              agentHandoffs(of: caller).isEmpty else { return nil }
        return tabID
    }

    /// The caller whose workspace is `name`, moved to `session` when it is detached or its
    /// connection is gone (`isLive` false). Nil when there is none.
    public func adoptAgentCaller(workspace name: String, session: String, isLive: (String) -> Bool) throws -> AgentCaller? {
        guard let caller = agentCallers.values.first(where: { $0.workspaceName.caseInsensitiveCompare(name) == .orderedSame })
        else { return nil }
        if caller.id == session { return caller }
        if let offer = caller.transferOffer, offer.expires <= .now { caller.transferOffer = nil }
        // POST-only clients have no stream. An explicit transfer must still give the recipient
        // exclusive ownership until it detaches or transfers the workspace again.
        guard caller.callsInFlight == 0,
              caller.isDetached || (!caller.receivedTransfer && caller.transferOffer == nil && !isLive(caller.id)) else { throw AgentCallerError.workspaceInUse(caller.workspaceName) }
        guard tree.item(caller.folderID) != nil else {
            endAgentCaller(caller.id)
            return nil
        }
        reassignAgentCaller(caller, to: session)
        return caller
    }

    /// Detached callers, for an agent that lost its workspace name.
    public var detachedAgentCallers: [AgentCaller] {
        agentCallers.values.filter(\.isDetached).sorted { $0.label < $1.label }
    }

    /// Ends detached callers whose tabs all closed: no connection is left to use them.
    public func endEmptyDetachedAgentCallers() {
        for caller in agentCallers.values where caller.isDetached {
            if tree.item(caller.folderID) == nil || agentTabs(of: caller).isEmpty { endAgentCaller(caller.id) }
        }
    }

    /// `caller`'s tabs handed to the person and still open, with why.
    public func agentHandoffs(of caller: AgentCaller) -> [UUID: String] {
        agentInterventions(of: caller).reduce(into: [:]) { $0[$1.tabID] = $1.reason }
    }

    public func agentInterventions(of caller: AgentCaller) -> [AgentIntervention] {
        agentTabs(of: caller).compactMap { caller.interventions[$0] }
    }

    public var pendingAgentInterventions: [AgentIntervention] {
        agentCallers.values.sorted { $0.label < $1.label }
            .flatMap { agentInterventions(of: $0).filter { !$0.completed } }
    }

    /// Hands the tab to the person, or releases its protection with a nil reason.
    public func setAgentHandoff(_ itemID: UUID, of caller: AgentCaller, reason: String?) {
        guard agentCallers[caller.id] === caller, agentTabs(of: caller).contains(itemID) else { return }
        caller.transferOffer = nil
        session(for: itemID)?.handoffChanged(toPerson: reason != nil)
        caller.interventions = caller.interventions.filter { tree.item($0.key) != nil }
        caller.interventions[itemID] = reason.map {
            AgentIntervention(id: UUID(), tabID: itemID, workspace: caller.label, reason: $0, completed: false)
        }
    }

    public func completeAgentIntervention(_ entry: AgentIntervention) {
        guard let caller = agentCaller(owning: entry.tabID),
              caller.interventions[entry.tabID]?.id == entry.id,
              caller.interventions[entry.tabID]?.completed == false else { return }
        caller.interventions[entry.tabID]?.completed = true
        session(for: entry.tabID)?.agentObservation?.record(.interventionCompleted)
    }

    /// A link that shows `itemID` in a window, for an agent to give the person. It is served by
    /// the MCP server on `port` rather than nook://, which chat apps strip from Markdown links;
    /// Nook also catches it when another app opens it in the default browser.
    public static func agentTabLink(_ itemID: UUID, port: UInt16) -> String {
        "http://127.0.0.1:\(port)/agent-tab?id=\(itemID.uuidString)"
    }

    /// Copies the cookies of `caller`'s logins space into its store again, keeping its tabs open,
    /// so a sign-in the person made in that space reaches the agent. `domain` limits the copy to
    /// cookies for that host and its subdomains. Returns how many were copied.
    public func refreshAgentLogins(_ caller: AgentCaller, domain: String?) async throws -> Int {
        guard let sourceID = caller.loginSpaceID, let logins = caller.logins else { throw AgentCallerError.noLogins }
        guard let source = profile(forSpace: sourceID) else {
            throw AgentCallerError.unknownLogins(logins, available: agentLoginChoices)
        }
        let host = domain?.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        let store = caller.profile.dataStore.httpCookieStore
        var copied = 0
        for cookie in await source.dataStore.httpCookieStore.allCookies() {
            if let host, !host.isEmpty, !Self.agentCookieDomain(cookie.domain, relatesTo: host) { continue }
            await store.setCookie(cookie)
            copied += 1
        }
        return copied
    }

    /// Counts cookie-domain matches using the same scope as refreshAgentLogins.
    /// A nil source count means there is no accessible logins space.
    public func agentSiteCookieCounts(_ caller: AgentCaller, host: String) async -> (workspace: Int, source: Int?) {
        let workspace = await caller.profile.dataStore.httpCookieStore.allCookies()
        let workspaceCount = workspace.filter { Self.agentCookieDomain($0.domain, relatesTo: host) }.count
        guard let id = caller.loginSpaceID, let source = profile(forSpace: id) else { return (workspaceCount, nil) }
        let sourceCookies = await source.dataStore.httpCookieStore.allCookies()
        return (workspaceCount, sourceCookies.filter { Self.agentCookieDomain($0.domain, relatesTo: host) }.count)
    }

    private static func agentCookieDomain(_ domain: String, relatesTo host: String) -> Bool {
        let cookieDomain = domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return cookieDomain == host || cookieDomain.hasSuffix("." + host) || host.hasSuffix("." + cookieDomain)
    }

    /// Shows `itemID`, an Agent space tab, in `window`: the hand-off link's target.
    public func showAgentTab(_ itemID: UUID, in window: BrowserWindowState) -> Bool {
        guard let agent = agentSpaceID, tree.spaceID(of: itemID) == agent, tree.item(itemID)?.isFolder == false else { return false }
        if window.spaceID != agent { setSpace(agent, in: window) }
        select(itemID, in: window)
        return true
    }

    /// Agent cleanup must leave the person's handoffs open, including children of closing tabs.
    @discardableResult
    public func closeAgentTabs(of caller: AgentCaller, only requested: [UUID]? = nil) -> Int {
        let open = agentTabs(of: caller)
        let protected = agentHandoffs(of: caller)
        if requested == nil, protected.isEmpty {
            let roots = tree.children(of: .folder(itemID: caller.folderID)).map(\.id)
            grouped {
                for id in roots { remove(id, promotingChildren: false, archiving: nil) }
            }
            return open.count
        }
        let selected = Set(requested ?? open)
        let closing = open.filter { selected.contains($0) && protected[$0] == nil }
        if !closing.isEmpty { close(closing, archive: requested != nil) }
        return closing.count
    }

    /// The caller whose folder holds `itemID`, at any depth.
    public func agentCaller(owning itemID: UUID) -> AgentCaller? {
        guard !agentCallers.isEmpty else { return nil }
        var id = itemID
        for _ in 0..<64 {
            guard let item = tree.item(id) else { return nil }
            if item.isFolder, let caller = agentCallers.values.first(where: { $0.folderID == id }) { return caller }
            guard case .folder(let parent) = item.parent else { return nil }
            id = parent
        }
        return nil
    }

    /// `caller`'s tabs in sidebar order, a tab's trail right after it.
    public func agentTabs(of caller: AgentCaller) -> [UUID] {
        tree.subtree(of: caller.folderID).filter { tree.item($0)?.isFolder == false }
    }

    /// The tab `caller`'s tools act on: its last pick while it still has it, else its first tab.
    public func agentCurrentTab(of caller: AgentCaller) -> UUID? {
        let tabs = agentTabs(of: caller)
        if let current = caller.currentTab, tabs.contains(current) { return current }
        return tabs.first
    }

    /// `caller`'s tab opened under `name`, while it still has it.
    public func agentTab(named name: String, of caller: AgentCaller) -> UUID? {
        guard let id = caller.tabNames[name], agentTabs(of: caller).contains(id) else { return nil }
        return id
    }

    /// The name `itemID` was opened under, if any.
    public func agentTabName(_ itemID: UUID, of caller: AgentCaller) -> String? {
        caller.tabNames.first { $0.value == itemID }?.key
    }

    /// Whether `itemID` is the tab some caller's tools act on.
    public func isAgentCurrentTab(_ itemID: UUID) -> Bool {
        agentCallers.values.contains { $0.currentTab == itemID }
    }

    /// A new tab at the end of `caller`'s folder: its current tab, or, given a `name`, a tab
    /// addressed by that name that leaves the current tab alone.
    @discardableResult
    public func openAgentTab(_ url: URL, for caller: AgentCaller, name: String? = nil) async throws -> UUID? {
        try await refreshAgentLoginsIfEmpty(caller)
        try Task.checkCancellation()
        guard agentCallers[caller.id] === caller, tree.item(caller.folderID) != nil else {
            throw AgentCallerError.workspaceClosed
        }
        if let name, agentTab(named: name, of: caller) != nil {
            throw AgentCallerError.tabNameInUse(name)
        }
        if agentTabs(of: caller).count >= Self.agentTabLimit {
            throw AgentCallerError.tooManyTabs(limit: Self.agentTabLimit, scope: "This workspace")
        }
        if agentCallers.values.reduce(0, { $0 + agentTabs(of: $1).count }) >= Self.agentSpaceTabLimit {
            throw AgentCallerError.tooManyTabs(limit: Self.agentSpaceTabLimit, scope: "The Agent space")
        }
        let last = tree.children(of: .folder(itemID: caller.folderID)).last?.id
        let id = UUID()
        guard perform(.main, "open", {
            try $0.createTab(id: id, url: url, title: url.host ?? url.absoluteString, in: .folder(itemID: caller.folderID), after: last)
        }) != nil else { return nil }
        if let name { caller.tabNames[name] = id }
        selectForAgent(id, makeCurrent: name == nil)
        return id
    }

    /// Replace the store so removed source cookies and the agent's old cookies cannot survive.
    /// An opener that lost the race uses the winner's store, or retries if that batch already closed.
    private func refreshAgentLoginsIfEmpty(_ caller: AgentCaller) async throws {
        guard let sourceID = caller.loginSpaceID, let logins = caller.logins else { return }
        while agentTabs(of: caller).isEmpty {
            guard agentCallers[caller.id] === caller, tree.item(caller.folderID) != nil else {
                throw AgentCallerError.workspaceClosed
            }
            guard let source = profile(forSpace: sourceID) else {
                throw AgentCallerError.unknownLogins(logins, available: agentLoginChoices)
            }
            let previous = caller.profile
            let refreshed = agentProfile(label: caller.label)
            for cookie in await source.dataStore.httpCookieStore.allCookies() {
                try Task.checkCancellation()
                await refreshed.dataStore.httpCookieStore.setCookie(cookie)
            }
            try Task.checkCancellation()
            guard agentCallers[caller.id] === caller, tree.item(caller.folderID) != nil else {
                throw AgentCallerError.workspaceClosed
            }
            guard agentTabs(of: caller).isEmpty else { return }
            guard caller.profile === previous else { continue }
            caller.profile = refreshed
            previous.destroyEphemeralDataStore()
            return
        }
    }

    private func agentProfile(label: String) -> Profile {
        let profile = Profile(name: label, icon: "sparkles", dataStore: .nonPersistent())
        profile.isEphemeral = true
        return profile
    }

    /// Makes `itemID` its caller's current tab. A window showing the Agent space shows it unless
    /// the person is watching another agent's tab there; the others only remember it for when
    /// the person opens the space. The page loads either way; with `makeCurrent` false only
    /// that happens, for a tab addressed by name.
    public func selectForAgent(_ itemID: UUID, makeCurrent: Bool = true) {
        guard let agent = agentSpaceID, tree.spaceID(of: itemID) == agent else { return }
        let caller = agentCaller(owning: itemID)
        if makeCurrent { caller?.currentTab = itemID }
        for other in regularWindows where makeCurrent {
            if other.spaceID == agent {
                // Agents working side by side would otherwise pull the window back and forth.
                let watched = other.selectedItemID.flatMap { agentCaller(owning: $0) }
                if other.selectedItemID != itemID, watched == nil || watched === caller { select(itemID, in: other) }
            } else {
                other.selectedItemBySpace[agent] = itemID
                other.emptiedSpaces.remove(agent)
                mirror(other)
            }
        }
        guard let session = ensureSession(for: itemID) else { return }
        session.loadWebViewIfNeeded()
        onAgentPage?(session)
    }

    /// The data store of an Agent space page no caller owns: a throwaway one, so even a tab the
    /// person opens there never touches their logins.
    var agentLooseProfile: Profile {
        if let existing = agentLooseProfileStorage { return existing }
        let profile = agentProfile(label: "Agent")
        agentLooseProfileStorage = profile
        return profile
    }

    private func uniqueAgentLabel(_ base: String) -> String {
        let taken = Set(agentCallers.values.map(\.label))
        guard taken.contains(base) else { return base }
        var n = 2
        while taken.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// Top-level tabs and folders of the Agent space's tabs section that no live caller owns.
    private func closeOrphanedAgentTabs(in agent: UUID) {
        let owned = Set(agentCallers.values.map(\.folderID))
        let orphans = tree.children(of: .tabs(spaceID: agent)).map(\.id).filter { !owned.contains($0) }
        guard !orphans.isEmpty else { return }
        grouped {
            for id in orphans { remove(id, promotingChildren: false, archiving: nil) }
        }
    }
}

extension PageSession {
    /// A page in the Agent space, or a quiet reader page: it opens no window, sheet or panel and
    /// records no history.
    public var isAgentPage: Bool { isQuiet || controller?.isInAgentSpace(itemID) == true }
}
