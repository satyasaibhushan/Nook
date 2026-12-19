// Licensed under GPL-3.0. See LICENSE.
//
//  BrowserManager+NookURL.swift
//  Nook
//

import AppKit
import NookTabsCore
import NookWeb
import OSLog

private let nookURLLog = Logger(subsystem: "com.gstudios.nook", category: "NookURL")

extension BrowserManager {
    /// Shows an Agent space tab an agent handed to the person. False when no such tab is open.
    @discardableResult
    func showAgentTab(_ id: UUID) -> Bool {
        guard let window = openBrowserWindow(), !window.isIncognito, tabs.showAgentTab(id, in: window) else {
            nookURLLog.info("Ignored agent-tab link: no such Agent space tab")
            return false
        }
        if let session = tabs.session(for: id) {
            Task { await session.replayAgentGuide() }
        }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    /// Runs a nook:// link from another app. Dropped unless Settings > Links allows it, except an
    /// agent's hand-off link: it only shows a tab, and naming one takes that tab's random id.
    func handleNookURL(_ link: URL) {
        if let id = NookURLCommand.agentTabID(link) {
            _ = showAgentTab(id)
            return
        }
        guard nookSettings?.allowNookURLs == true else {
            nookURLLog.info("Dropped nook:// link: not allowed in Settings")
            return
        }
        guard let command = NookURLCommand.parse(link) else {
            nookURLLog.info("Ignored nook:// link: \(link.host ?? "", privacy: .public) is not a valid command")
            return
        }
        if !command.ignored.isEmpty {
            nookURLLog.info("Ignored nook:// parameters: \(command.ignored.joined(separator: ","), privacy: .public)")
        }
        switch command.action {
        case .recording(let state):
            activityRecorder.setPaused(state == .toggle ? !activityRecorder.recordingPaused : state == .pause)
            return
        case .focus(let name, let goal):
            // Like recording, a Focus command never brings Nook forward.
            if let name { focus.start(named: name, goal: goal) } else { focus.end() }
            return
        case .report(let days):
            openActivityReport(days: days)
            return
        case .attention(let section):
            openAttention(section: section)
            return
        case .agentTab:
            return
        case .open, .search, .switchSpace:
            break
        case .reopen(let id):
            if !tabs.reopenClosed(id) {
                nookURLLog.info("Ignored nook:// reopen: no restorable closed item")
            }
            return
        case .folder(let name, let spaceID, let parentID):
            guard tabs.orderedSpaces.contains(where: { $0.id == spaceID && !$0.isAgent }) else {
                nookURLLog.info("Ignored nook:// folder: no such space")
                return
            }
            let parent: Parent
            if let parentID {
                guard tabs.item(parentID)?.isFolder == true, tabs.spaceID(of: parentID) == spaceID else {
                    nookURLLog.info("Ignored nook:// folder: no such folder in the space")
                    return
                }
                parent = .folder(itemID: parentID)
            } else {
                parent = .pinned(spaceID: spaceID)
            }
            tabs.createFolder(title: name, in: parent, after: tabs.children(of: parent).last?.id)
            return
        case .close(let id), .pin(let id), .unpin(let id), .reload(let id), .move(let id, _), .select(let id),
             .rename(let id, _), .favorite(let id), .unfavorite(let id):
            runItemCommand(command.action, on: id)
            return
        }

        var spaceID: UUID?
        if let name = command.space {
            let choices = tabs.orderedSpaces.filter { !$0.isAgent }.map { (id: $0.id, name: $0.name) }
            guard let match = NookURLCommand.match(name, in: choices) else {
                nookURLLog.info("Ignored nook:// link: no such space")
                return
            }
            spaceID = match
        }
        if command.background {
            guard let target = spaceID ?? windowRegistry?.mostRecentRegularWindow?.spaceID,
                  tabs.orderedSpaces.contains(where: { $0.id == target && !$0.isAgent }) else {
                nookURLLog.info("Ignored nook:// background link: no regular space")
                return
            }
            switch command.action {
            case .open(let url, let reuse):
                if reuse, tabs.items(inSpace: target).contains(where: { $0.url.map { NookURLCommand.isSamePage($0, url) } == true }) { return }
                tabs.openInBackground(url: url, spaceID: target)
            case .search(let query):
                guard let template = nookSettings?.resolvedSearchEngineTemplate,
                      let url = NookURLCommand.searchURL(for: query, template: template) else { return }
                tabs.openInBackground(url: url, spaceID: target)
            default:
                break
            }
            return
        }
        guard let window = openBrowserWindow(), !window.isIncognito else { return }
        // A window showing the Agent space opens into the first ordinary one.
        if spaceID == nil, window.spaceID.flatMap({ tabs.space($0) })?.isAgent == true {
            spaceID = tabs.orderedSpaces.first { !$0.isAgent }?.id
        }

        switch command.action {
        case .switchSpace:
            if let spaceID { tabs.setSpace(spaceID, in: window) }
        case .open(let url, let reuse):
            openFromLauncher(url, reuse: reuse, space: spaceID, explicit: command.space != nil, in: window)
        case .search(let query):
            guard let template = nookSettings?.resolvedSearchEngineTemplate,
                  let url = NookURLCommand.searchURL(for: query, template: template) else { return }
            openFromLauncher(url, reuse: false, space: spaceID, explicit: command.space != nil, in: window)
        case .recording, .focus, .report, .attention, .close, .pin, .unpin, .reload, .move, .select, .reopen, .folder, .rename, .favorite, .unfavorite, .agentTab:
            break
        }
    }

    /// Acts on one sidebar item from a launcher. Only select brings a window forward (or makes
    /// one); the rest edit the tree or the page directly, so the launcher's app stays in front.
    private func runItemCommand(_ action: NookURLCommand.Action, on id: UUID) {
        // A private window's items resolve to its own temporary space, which is not in this list.
        guard let item = tabs.item(id), let spaceID = tabs.spaceID(of: id),
              tabs.orderedSpaces.contains(where: { $0.id == spaceID && !$0.isAgent }) else {
            nookURLLog.info("Ignored nook:// link: no such item")
            return
        }
        switch action {
        case .close:
            tabs.close(id)
        case .pin:
            guard !item.isFolder, case .tabs? = tabs.section(of: id) else {
                nookURLLog.info("Ignored nook:// pin: not a tab in the tabs section")
                return
            }
            tabs.pin(id, to: .pinned(spaceID: spaceID))
        case .unpin:
            guard !item.isFolder, case .pinned? = tabs.section(of: id) else {
                nookURLLog.info("Ignored nook:// unpin: not a pinned tab")
                return
            }
            tabs.unpin(id)
        case .reload:
            guard let page = tabs.session(for: id), !page.isUnloaded else {
                nookURLLog.info("Ignored nook:// reload: no live page")
                return
            }
            page.refresh()
        case .move(_, .folder(let folderID)):
            guard folderID != id, tabs.item(folderID)?.isFolder == true, tabs.spaceID(of: folderID) == spaceID else {
                nookURLLog.info("Ignored nook:// move: no such folder in the item's space")
                return
            }
            let folder = Parent.folder(itemID: folderID)
            tabs.move(id, to: folder, after: tabs.children(of: folder).last { $0.id != id }?.id)
        case .move(_, .space(let targetID)):
            guard targetID != spaceID, tabs.orderedSpaces.contains(where: { $0.id == targetID && !$0.isAgent }) else {
                nookURLLog.info("Ignored nook:// move: no other regular space")
                return
            }
            let parent: Parent
            switch tabs.section(of: id) {
            case .tabs?: parent = .tabs(spaceID: targetID)
            case .pinned?: parent = .pinned(spaceID: targetID)
            case .favorites?: parent = .favorites(spaceID: targetID)
            default:
                nookURLLog.info("Ignored nook:// move: no section")
                return
            }
            tabs.move(id, to: parent, after: tabs.children(of: parent).last?.id)
        case .rename(_, let title):
            tabs.rename(id, title)
        case .favorite:
            guard !item.isFolder, let section = tabs.section(of: id),
                  section == .tabs(spaceID: spaceID) || section == .pinned(spaceID: spaceID) else {
                nookURLLog.info("Ignored nook:// favorite: not a regular or pinned tab")
                return
            }
            tabs.pin(id, to: .favorites(spaceID: spaceID))
        case .unfavorite:
            guard !item.isFolder, case .favorites? = tabs.section(of: id) else {
                nookURLLog.info("Ignored nook:// unfavorite: not a favorite tab")
                return
            }
            tabs.pin(id, to: .pinned(spaceID: spaceID))
        case .select:
            guard !item.isFolder else {
                nookURLLog.info("Ignored nook:// select: a folder")
                return
            }
            guard let window = openBrowserWindow(), !window.isIncognito else { return }
            tabs.select(id, in: window)
        case .recording, .focus, .report, .attention, .open, .search, .switchSpace, .reopen, .folder, .agentTab:
            break
        }
    }

    private func openFromLauncher(_ url: URL, reuse: Bool, space: UUID?, explicit: Bool, in window: BrowserWindowState) {
        if reuse, let target = space ?? window.spaceID,
           let existing = tabs.items(inSpace: target).first(where: { $0.url.map { NookURLCommand.isSamePage($0, url) } == true }) {
            tabs.select(existing.id, in: window)
            return
        }
        // Air Traffic Control only decides when the link names no space.
        if !explicit, siteRoutingManager.applyRoute(url: url, from: nil) { return }
        tabs.open(url: url, in: window, placement: .newTab, parent: space.map { .tabs(spaceID: $0) })
    }
}
