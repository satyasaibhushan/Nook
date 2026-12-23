// Licensed under GPL-3.0. See LICENSE.
import AppKit
import Combine
import Foundation
import NookBlocker
import NookSettings
import NookTweaks
import Testing
import WebKit
@testable import NookWeb

@MainActor
struct AgentWorkspaceTests {
    private let blank = URL(string: "about:blank")!

    enum WindowMode: CaseIterable {
        case noWindow, otherSpace, agentSpace, collapsedAgentSpace
    }

    @Test func verifiesOnlyNewVisibleResultsAndIgnoresUnrelatedRequests() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let tabs = fixture.tabs
        let caller = try tabs.startAgentCaller(id: "outcome", name: "Outcome", logins: nil)
        let id = try #require(await tabs.openAgentTab(blank, for: caller))
        let page = try #require(tabs.session(for: id))
        let view = try #require(page.webView)
        #expect(await page.waitForLoad(timeout: .seconds(3), startGrace: .milliseconds(100)))
        let outcome = try AgentOutcome(["selector": ".status", "text": "Application received"])
        #expect(throws: AgentOutcome.Failure.invalid) { try AgentOutcome(["text": ""]) }
        _ = try await view.evaluateJavaScript("document.body.innerHTML = '<div class=status>Pending</div>'")
        try await outcome.preflight(page)
        #expect(await outcome.wait(on: page, timeout: .milliseconds(50)) == false)
        _ = try await view.evaluateJavaScript("setTimeout(() => document.querySelector('.status').innerText='Application received', 70)")
        #expect(await outcome.wait(on: page, timeout: .seconds(2)))
        await #expect(throws: AgentOutcome.Failure.alreadyPresent) { try await outcome.preflight(page) }
        _ = try await view.evaluateJavaScript("document.body.insertAdjacentHTML('beforeend','<div class=status>Duplicate</div>')")
        await #expect(throws: AgentOutcome.Failure.ambiguous) { try await outcome.preflight(page) }
        _ = try await view.evaluateJavaScript("document.body.innerHTML = '<div class=status hidden>Application received</div>'")
        #expect(await outcome.wait(on: page, timeout: .milliseconds(20)) == false)
        var log = DevLog<DevNetworkEntry>(capacity: 20)
        log.append(.init(key: "old", kind: "fetch", method: "GET", url: "https://example.org"))
        let cursor = log.lastSeq
        log.update(key: "old") { $0.status = 200 }
        log.append(.init(key: "new", kind: "xhr", method: "POST", url: "https://example.org/?secret"))
        log.update(key: "new") { $0.status = 422 }
        #expect(log.actionStatuses(after: cursor) == ["POST 422"])
    }

    @Test func snapshotReportsStateAndFollowsOnlyUniqueReadReplacements() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML = '<button>Apply</button><input type=checkbox><input type=password value=private-test>';
            """)
        func outline(_ ref: String = "") async throws -> AgentOutline? {
            let raw = try await page.agentScript("return __nookDevPicker.snapshot('', 12, 300, true, readRef)",
                                                 arguments: ["readRef": ref])
            return AgentOutline(raw)
        }
        let before = try #require(await outline())
        let ref = try #require(before.controls.first(where: { $0.value["name"] == "Apply" })?.key)
        #expect(!before.text.contains("private-test"))
        #expect(!String(describing: before.controls).contains("private-test"))
        _ = try await view.evaluateJavaScript("document.querySelector('input').checked=true")
        let after = try #require(await outline())
        #expect(after.changes(since: before).contains("checked=true"))
        _ = try await view.evaluateJavaScript("document.querySelector('button').outerHTML='<button>Apply</button>'")
        let replacement = try #require(await outline(ref))
        #expect(replacement.text.contains("Replacement found"))
        #expect(!replacement.text.contains(ref))
        let stillBound = try await page.agentScript("return !!__nookDevPicker.resolve(old)", arguments: ["old": ref])
        #expect(stillBound as? Bool == false)
        _ = try await view.evaluateJavaScript("document.body.insertAdjacentHTML('beforeend','<button>Apply</button>')")
        #expect(try await outline(ref) == nil)
    }

    @Test func agentAudioStartsMutedBeforeLoadingAndUnmuteIsPerTab() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let tabs = fixture.tabs
        let caller = try tabs.startAgentCaller(id: "audio", name: "Audio", logins: nil)
        let id = try #require(await tabs.openAgentTab(blank, for: caller))
        let page = try #require(tabs.session(for: id))
        let view = try #require(page.webView as? RecordingWebView)
        #expect(view.mutedAtFirstLoad == true)
        #expect(page.isAudioMuted && view.isMuted)
        #expect(await page.waitForLoad(timeout: .seconds(3), startGrace: .milliseconds(100)))
        page.unload()
        let replacement = page.activeWebView
        #expect(replacement !== view && replacement.isMuted)
        page.toggleMute()
        #expect(!page.isAudioMuted && !replacement.isMuted)
        let nextID = try #require(await tabs.openAgentTab(blank, for: caller))
        #expect(tabs.session(for: nextID)?.webView?.isMuted == true)

        defer { fixture.removeSourceStore() }
        let personalID = try #require(tabs.openInBackground(url: blank, spaceID: fixture.sourceID))
        let personal = try #require(tabs.ensureSession(for: personalID))
        #expect(!personal.isAudioMuted && !personal.activeWebView.isMuted)
        tabs.close(personalID, archive: false)
    }

    @Test(arguments: WindowMode.allCases)
    func popupKeepsItsOpenerAndWebKitsInitialNavigation(mode: WindowMode) async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let tabs = fixture.tabs
        let window = BrowserWindowState()
        if mode != .noWindow {
            tabs.attach(window: window)
            tabs.windowRegistry.register(window)
            tabs.windowRegistry.setActive(window)
        }
        let caller = try tabs.startAgentCaller(id: "test", name: "Test", logins: nil)
        let agentSpace = try #require(tabs.agentSpaceID)
        if mode == .agentSpace || mode == .collapsedAgentSpace {
            tabs.setSpace(agentSpace, in: window)
        }
        let visibleSpace = window.spaceID
        let firstID = try #require(await tabs.openAgentTab(blank, for: caller))
        let openerID = try #require(await tabs.openAgentTab(blank, for: caller))
        let opener = try #require(tabs.session(for: openerID))
        let openerView = try #require(opener.webView)
        #expect(await opener.waitForLoad(timeout: .seconds(3), startGrace: .milliseconds(100)))

        let hasPopup = try await openerView.evaluateJavaScript("""
            window.addEventListener('message', event => {
                window.reply = event.source === window.popup && event.data;
            });
            window.popup = window.open('about:blank#oauth', 'oauth', 'width=480,height=600');
            window.popup !== null;
            """) as? Bool
        #expect(hasPopup == true)

        let popupID = try #require(tabs.agentCurrentTab(of: caller))
        #expect(tabs.agentTabs(of: caller) == [firstID, openerID, popupID])
        let popup = try #require(tabs.session(for: popupID))
        let popupView = try #require(popup.webView as? RecordingWebView)
        #expect(popup.isAudioMuted && popupView.isMuted)
        #expect(popupView.requests.isEmpty)
        #expect(popupView.configuration.websiteDataStore === openerView.configuration.websiteDataStore)
        #expect(popupView.configuration.userContentController !== openerView.configuration.userContentController)
        #expect(window.spaceID == visibleSpace)
        #expect(await popup.waitForLoad(timeout: .seconds(3), startGrace: .milliseconds(100)))
        #expect(popupView.url?.absoluteString == "about:blank#oauth")
        _ = try await popupView.evaluateJavaScript("window.opener.postMessage('signed-in', '*');")
        let reply = try await openerView.callAsyncJavaScript("""
            for (let i = 0; i < 50 && !window.reply; ++i) {
                await new Promise(resolve => setTimeout(resolve, 20));
            }
            return window.reply;
            """, arguments: [:], in: nil, contentWorld: .page) as? String
        #expect(reply == "signed-in")

        if mode == .collapsedAgentSpace {
            tabs.toggleFolder(caller.folderID)
            #expect(tabs.displayOrder(in: window).isEmpty)
            #expect(window.selectedItemID == popupID)
        }
        _ = try? await popupView.evaluateJavaScript("window.close();")
        let deadline = ContinuousClock.now + .seconds(2)
        while tabs.session(for: popupID) != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(tabs.agentTabs(of: caller) == [firstID, openerID])
        #expect(tabs.agentCurrentTab(of: caller) == openerID)
        if mode == .otherSpace { tabs.setSpace(agentSpace, in: window) }
        if mode != .noWindow { #expect(window.selectedItemID == openerID) }
    }

    @Test func provisionalLoadCannotUseAnInteractiveOldDocument() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let caller = try fixture.tabs.startAgentCaller(id: "test", name: "Test", logins: nil)
        let id = try #require(await fixture.tabs.openAgentTab(blank, for: caller))
        let page = try #require(fixture.tabs.session(for: id))
        #expect(await page.waitForLoad(timeout: .seconds(3), startGrace: .milliseconds(100)))

        // The new request has no response yet. The old blank document has already finished.
        page.loadingState = .didStartProvisionalNavigation
        let result = await page.agentLoadReadiness(
            timeout: .milliseconds(20), startGrace: .zero, expectsNavigation: true,
            probe: { _ in Issue.record("Must not probe the old document"); return .interactive },
            recover: { Issue.record("Must not recover the old document"); return true }
        )
        #expect(result == .uncommitted)
    }

    @Test func failedLoadsSkipTheRenderProbe() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let caller = try fixture.tabs.startAgentCaller(id: "test", name: "Test", logins: nil)
        let id = try #require(await fixture.tabs.openAgentTab(blank, for: caller))
        let page = try #require(fixture.tabs.session(for: id))
        #expect(await page.waitForLoad(timeout: .seconds(3), startGrace: .milliseconds(100)))

        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        for state in [PageSession.LoadingState.didFailProvisionalNavigation(error), .didFail(error)] {
            page.loadingState = state
            let result = await page.agentLoadReadiness(
                timeout: .zero, startGrace: .zero, expectsNavigation: true,
                probe: { _ in Issue.record("Must not probe a failed navigation"); return .interactive },
                recover: { Issue.record("Must not recover a failed navigation"); return true }
            )
            #expect(result == .navigationFailed)
        }
    }

    @Test func committedDocumentCanRenderWhileWaitingForResources() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let caller = try fixture.tabs.startAgentCaller(id: "test", name: "Test", logins: nil)
        let id = try #require(await fixture.tabs.openAgentTab(blank, for: caller))
        let page = try #require(fixture.tabs.session(for: id))
        #expect(await page.waitForLoad(timeout: .seconds(3), startGrace: .milliseconds(100)))

        page.loadingState = .didCommit
        let interactive = await page.agentLoadReadiness(
            timeout: .milliseconds(20), startGrace: .zero, expectsNavigation: true,
            probe: { _ in .interactive }, recover: { false }
        )
        #expect(interactive == .interactive)

        var probes = 0
        let early = await page.agentLoadReadiness(
            timeout: .seconds(1), startGrace: .zero, expectsNavigation: true, allowInteractive: true,
            probe: { _ in probes += 1; return probes == 1 ? .parsing : .interactive }, recover: { false }
        )
        #expect(early == .interactive && probes == 2)

        let parsing = await page.agentLoadReadiness(
            timeout: .zero, startGrace: .zero, expectsNavigation: true,
            probe: { _ in .parsing }, recover: { false }
        )
        #expect(parsing == .parsing)

        page.loadingState = .didFinish
        let finished = await page.agentLoadReadiness(
            timeout: .zero, startGrace: .zero, expectsNavigation: true,
            probe: { _ in .interactive }, recover: { false }
        )
        #expect(finished == .finished)
    }

    @Test(arguments: [true, false])
    func stalledRenderingRetriesTheSameViewOnlyOnce(recovers: Bool) async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let caller = try fixture.tabs.startAgentCaller(id: "test", name: "Test", logins: nil)
        let id = try #require(await fixture.tabs.openAgentTab(blank, for: caller))
        let page = try #require(fixture.tabs.session(for: id))
        let view = try #require(page.webView)
        #expect(await page.waitForLoad(timeout: .seconds(3), startGrace: .milliseconds(100)))
        let navigation = page.loadingNavigationID

        var probes = 0
        var recoveries = 0
        let result = await page.agentLoadReadiness(
            timeout: .zero, startGrace: .zero, expectsNavigation: true,
            probe: { candidate in
                #expect(candidate === view)
                probes += 1
                return probes == 2 && recovers ? .interactive : .unavailable
            },
            recover: {
                recoveries += 1
                return true
            }
        )
        #expect(result == (recovers ? .finished : .renderingUnavailable))
        #expect(probes == 2)
        #expect(recoveries == 1)
        #expect(page.loadingNavigationID == navigation)
    }

    @Test func oneConnectionKeepsSeveralWorkspacesApart() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let tabs = fixture.tabs
        #expect(try tabs.agentCallerID(connection: "shared", workspace: "one") == "shared")
        let one = try tabs.startAgentCaller(id: "shared", name: "Agent", logins: nil, workspace: "one")

        // Unused, its place goes to the next workspace; while a call may be opening its tab, not.
        #expect(try tabs.agentCallerID(connection: "shared", workspace: "two") == "shared")
        one.callsInFlight = 1
        let second = try tabs.agentCallerID(connection: "shared", workspace: "two")
        #expect(second != "shared" && TabsController.agentConnection(of: second) == "shared")
        let firstTab = try #require(await tabs.openAgentTab(blank, for: one))
        one.callsInFlight = 0

        let two = try tabs.startAgentCaller(id: second, name: "Agent", logins: nil, workspace: "two")
        let secondTab = try #require(await tabs.openAgentTab(blank, for: two))
        #expect(try tabs.agentCallerID(connection: "shared", workspace: "ONE") == "shared")
        #expect(try tabs.agentCallerID(connection: "shared", workspace: "Two") == second)
        #expect(tabs.agentTabs(of: one) == [firstTab] && tabs.agentTabs(of: two) == [secondTab])
        #expect(one.profile !== two.profile)
        #expect(throws: AgentCallerError.self) { try tabs.agentCallerID(connection: "shared", workspace: nil) }
        #expect(try tabs.agentCallerID(connection: "other", workspace: nil) == "other")

        // With one left, a call need not name it, and the connection ends with all it holds.
        tabs.endAgentCaller("shared")
        #expect(try tabs.agentCallerID(connection: "shared", workspace: nil) == second)
        #expect(tabs.agentCallers(ofConnection: "shared").map(\.id) == [second])
    }

    @Test func newNavigationDuringProbeDiscardsTheSample() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let caller = try fixture.tabs.startAgentCaller(id: "test", name: "Test", logins: nil)
        let id = try #require(await fixture.tabs.openAgentTab(blank, for: caller))
        let page = try #require(fixture.tabs.session(for: id))
        #expect(await page.waitForLoad(timeout: .seconds(3), startGrace: .milliseconds(100)))

        let result = await page.agentLoadReadiness(
            timeout: .zero, startGrace: .zero, expectsNavigation: true,
            probe: { _ in
                page.loadingNavigationID = UUID()
                return .unavailable
            },
            recover: { Issue.record("Must not recover a superseded sample"); return true }
        )
        #expect(result == .interrupted)
    }

    @Test func windowStaysWithTheWatchedAgentAndWatchingLeavesCurrentTabsAlone() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let tabs = fixture.tabs
        let window = BrowserWindowState()
        tabs.attach(window: window)
        tabs.windowRegistry.register(window)
        tabs.windowRegistry.setActive(window)
        let first = try tabs.startAgentCaller(id: "first", name: "First", logins: nil)
        let second = try tabs.startAgentCaller(id: "second", name: "Second", logins: nil)
        tabs.setSpace(try #require(tabs.agentSpaceID), in: window)

        let firstA = try #require(await tabs.openAgentTab(blank, for: first))
        #expect(window.selectedItemID == firstA)
        let secondA = try #require(await tabs.openAgentTab(blank, for: second))
        let secondB = try #require(await tabs.openAgentTab(blank, for: second))
        #expect(window.selectedItemID == firstA)
        #expect(tabs.agentCurrentTab(of: second) == secondB)
        let firstB = try #require(await tabs.openAgentTab(blank, for: first))
        #expect(window.selectedItemID == firstB)

        tabs.select(secondA, in: window)
        #expect(window.selectedItemID == secondA)
        #expect(tabs.agentCurrentTab(of: second) == secondB)
        tabs.selectForAgent(firstA)
        #expect(window.selectedItemID == secondA)
        #expect(tabs.agentCurrentTab(of: first) == firstA)
        tabs.selectForAgent(secondB)
        #expect(window.selectedItemID == secondB)
    }

    @Test func emptyWorkspaceRecopiesTheSourceCookiesOnNextOpen() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let tabs = fixture.tabs
        let space = try #require(tabs.tree.orderedSpaces.first)
        let source = try #require(tabs.profile(forSpace: space.id))
        defer { fixture.removeSourceStore() }
        let sourceCookies = source.dataStore.httpCookieStore
        await sourceCookies.setCookie(cookie("session", "first"))
        await sourceCookies.setCookie(cookie("removed", "first"))

        let caller = try tabs.startAgentCaller(id: "test", name: "Test", logins: space.name)
        _ = try #require(await tabs.openAgentTab(blank, for: caller))
        let firstStore = caller.profile.dataStore
        let firstCookies = firstStore.httpCookieStore
        #expect(await values(firstCookies) == ["session": "first", "removed": "first"])

        await sourceCookies.setCookie(cookie("session", "second"))
        await sourceCookies.deleteCookie(cookie("removed", "first"))
        await firstCookies.setCookie(cookie("session", "agent"))
        await firstCookies.setCookie(cookie("agent-only", "agent"))
        let sameWorkspaceID = try #require(await tabs.openAgentTab(blank, for: caller, name: "second"))
        let sameWorkspaceView = try #require(tabs.session(for: sameWorkspaceID)?.webView)
        #expect(caller.profile.dataStore === firstStore)
        #expect(sameWorkspaceView.configuration.websiteDataStore === firstStore)
        #expect(await values(sameWorkspaceView.configuration.websiteDataStore.httpCookieStore) == [
            "session": "agent", "removed": "first", "agent-only": "agent",
        ])
        #expect(await values(sourceCookies) == ["session": "second"])

        tabs.closeAgentTabs(of: caller)
        async let firstOpen = tabs.openAgentTab(blank, for: caller, name: "reopened")
        async let secondOpen = tabs.openAgentTab(blank, for: caller, name: "parallel")
        let (firstID, secondID) = try await (firstOpen, secondOpen)
        let refreshedStore = caller.profile.dataStore
        #expect(refreshedStore !== firstStore)
        #expect(await values(refreshedStore.httpCookieStore) == ["session": "second"])
        for id in [try #require(firstID), try #require(secondID)] {
            let view = try #require(tabs.session(for: id)?.webView)
            #expect(view.configuration.websiteDataStore === refreshedStore)
        }
    }

    @Test func droppedConnectionKeepsItsTabsForTheNextConnectionThatNamesTheWorkspace() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let tabs = fixture.tabs
        let caller = try tabs.startAgentCaller(id: "old", name: "Agent", logins: nil, workspace: "jobs")
        let worker = try #require(await tabs.openAgentTab(blank, for: caller, name: "worker"))
        let store = caller.profile.dataStore
        await store.httpCookieStore.setCookie(cookie("session", "kept"))

        tabs.detachAgentCaller("old")
        #expect(caller.isDetached)
        #expect(tabs.detachedAgentCallers.map(\.workspaceName) == ["jobs"])
        // Another agent starting must not sweep the detached folder as an orphan.
        let other = try tabs.startAgentCaller(id: "other", name: "Other", logins: nil)
        _ = try #require(await tabs.openAgentTab(blank, for: other))
        #expect(tabs.item(caller.folderID) != nil)

        #expect(throws: AgentCallerError.self) {
            _ = try tabs.adoptAgentCaller(workspace: "Other · No logins", session: "thief") { _ in true }
        }
        let adopted = try #require(try tabs.adoptAgentCaller(workspace: "JOBS", session: "new") { _ in true })
        #expect(adopted === caller)
        #expect(tabs.agentCallers["new"] === caller && tabs.agentCallers["old"] == nil)
        #expect(!caller.isDetached)
        #expect(tabs.agentTab(named: "worker", of: caller) == worker)
        #expect(caller.profile.dataStore === store)
        #expect(await values(store.httpCookieStore)["session"] == "kept")
    }

    @Test func droppedConnectionWithoutTabsEndsAndAnEmptiedDetachedWorkspaceEnds() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let tabs = fixture.tabs
        let empty = try tabs.startAgentCaller(id: "empty", name: "Empty", logins: nil)
        tabs.detachAgentCaller("empty")
        #expect(tabs.agentCallers["empty"] == nil)
        #expect(tabs.item(empty.folderID) == nil)

        let caller = try tabs.startAgentCaller(id: "old", name: "Agent", logins: nil, workspace: "jobs")
        _ = try #require(await tabs.openAgentTab(blank, for: caller))
        tabs.detachAgentCaller("old")
        tabs.closeAgentTabs(of: caller)
        _ = try tabs.startAgentCaller(id: "next", name: "Next", logins: nil)
        #expect(tabs.agentCallers["old"] == nil)
        #expect(tabs.item(caller.folderID) == nil)
    }

    @Test func agentCleanupPreservesHandoffsUntilReleased() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let tabs = fixture.tabs
        let caller = try tabs.startAgentCaller(id: "test", name: "Test", logins: nil)
        let login = try #require(await tabs.openAgentTab(blank, for: caller, name: "login"))
        let work = try #require(await tabs.openAgentTab(blank, for: caller))
        let other = try tabs.startAgentCaller(id: "other", name: "Other", logins: nil)
        let unrelated = try #require(await tabs.openAgentTab(blank, for: other))
        tabs.setAgentHandoff(login, of: caller, reason: "Sign in")
        #expect(tabs.closeAgentTabs(of: caller, only: [login]) == 0)
        #expect(tabs.closeAgentTabs(of: caller, only: [login, work, work, unrelated]) == 1)
        #expect(tabs.agentTabs(of: other) == [unrelated])
        _ = try #require(await tabs.openAgentTab(blank, for: caller))
        #expect(tabs.closeAgentTabs(of: caller) == 1)
        #expect(tabs.agentTabs(of: caller) == [login])
        #expect(tabs.agentTab(named: "login", of: caller) == login)
        #expect(tabs.agentHandoffs(of: caller)[login] == "Sign in")
        tabs.setAgentHandoff(login, of: caller, reason: nil)
        #expect(tabs.closeAgentTabs(of: caller) == 1)
        #expect(tabs.agentTabs(of: caller).isEmpty)
    }

    @Test func interventionsStayProtectedAfterCompletion() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let tabs = fixture.tabs
        let source = try tabs.startAgentCaller(id: "source", name: "Source", logins: nil)
        let other = try tabs.startAgentCaller(id: "other", name: "Other", logins: nil)
        let tab = try #require(await tabs.openAgentTab(blank, for: source, name: "task"))
        let otherTab = try #require(await tabs.openAgentTab(blank, for: other))
        tabs.setAgentHandoff(tab, of: source, reason: "Make a choice")
        tabs.setAgentHandoff(otherTab, of: other, reason: "Review a form")
        let entry = try #require(tabs.agentInterventions(of: source).first)
        #expect(Set(tabs.pendingAgentInterventions.map(\.tabID)) == [tab, otherTab])
        let page = try #require(tabs.session(for: tab))
        let log = try #require(page.agentObservation)
        let cursor = log.cursor
        tabs.detachAgentCaller(source.id)
        tabs.completeAgentIntervention(entry)
        tabs.completeAgentIntervention(entry)
        let events = await log.wait(after: cursor, until: .now + .seconds(1), kinds: [.interventionCompleted])
        #expect(events.events.count == 1)
        #expect(page.agentExecutionState == .readyToResume)
        #expect(throws: AgentInputError.self) { try page.requireAgentControl() }
        #expect(tabs.agentInterventions(of: source).first?.completed == true)
        #expect(tabs.agentInterventions(of: other).first?.completed == false)
        #expect(tabs.pendingAgentInterventions.map(\.tabID) == [otherTab])
        #expect(tabs.closeAgentTabs(of: source) == 0)
        tabs.setAgentHandoff(tab, of: source, reason: "Review again")
        tabs.completeAgentIntervention(entry)
        #expect(tabs.agentInterventions(of: source).first?.completed == false)
        tabs.setAgentHandoff(tab, of: source, reason: nil)
        #expect(tabs.closeAgentTabs(of: source) == 1)
    }

    @Test func transferKeepsThePageAndStoreWithOneOwner() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let tabs = fixture.tabs
        let source = try tabs.startAgentCaller(id: "source", name: "Source", logins: nil, workspace: "task")
        let other = try tabs.startAgentCaller(id: "other", name: "Other", logins: nil)
        let tab = try #require(await tabs.openAgentTab(blank, for: source, name: "work"))
        let page = try #require(tabs.session(for: tab))
        let view = try #require(page.webView)
        let store = source.profile.dataStore
        let now = ContinuousClock.now
        let expired = try tabs.offerAgentTransfer(from: "source", now: now)
        #expect(throws: AgentTransferError.unavailableOffer) {
            try tabs.acceptAgentTransfer(expired, to: "recipient", now: now.advanced(by: .seconds(120)))
        }
        let extra = try #require(await tabs.openAgentTab(blank, for: source))
        #expect(throws: AgentTransferError.unsafeWorkspace) { try tabs.offerAgentTransfer(from: "source") }
        #expect(tabs.closeAgentTabs(of: source, only: [extra]) == 1)
        let code = try tabs.offerAgentTransfer(from: "source")
        #expect(throws: AgentTransferError.occupiedRecipient) { try tabs.acceptAgentTransfer(code, to: other.id) }
        source.callsInFlight = 1
        #expect(throws: AgentTransferError.unsafeWorkspace) { try tabs.acceptAgentTransfer(code, to: "recipient") }
        source.callsInFlight = 0
        let recipient = try tabs.acceptAgentTransfer(code, to: "recipient")
        #expect(tabs.agentCallers["source"] == nil)
        #expect(tabs.agentCaller(owning: tab) === recipient)
        #expect(tabs.agentTab(named: "work", of: recipient) == tab)
        #expect(tabs.session(for: tab)?.webView === view)
        #expect(recipient.profile.dataStore === store)
        #expect(other.profile.dataStore !== store)
        #expect(throws: AgentTransferError.unavailableOffer) { try tabs.acceptAgentTransfer(code, to: "third") }
        #expect(throws: AgentCallerError.self) {
            try tabs.adoptAgentCaller(workspace: "task", session: "source") { _ in false }
        }
    }

    @Test func handedOffTabOpensFromItsLinkInTheAgentSpace() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let tabs = fixture.tabs
        let window = BrowserWindowState()
        tabs.attach(window: window)
        tabs.windowRegistry.register(window)
        tabs.windowRegistry.setActive(window)
        let personal = window.spaceID
        let caller = try tabs.startAgentCaller(id: "test", name: "Test", logins: nil)
        let id = try #require(await tabs.openAgentTab(blank, for: caller, name: "login"))
        #expect(window.spaceID == personal)

        tabs.setAgentHandoff(id, of: caller, reason: "Sign in")
        #expect(tabs.agentHandoffs(of: caller) == [id: "Sign in"])
        let link = try #require(URL(string: TabsController.agentTabLink(id, port: 47823)))
        #expect(NookURLCommand.agentTabID(link) == id)
        #expect(tabs.showAgentTab(id, in: window))
        #expect(window.spaceID == tabs.agentSpaceID)
        #expect(window.selectedItemID == id)
        #expect(!tabs.showAgentTab(caller.folderID, in: window))

        tabs.close([id])
        #expect(tabs.agentHandoffs(of: caller).isEmpty)
    }

    @Test func workspaceStopsOpeningTabsAtItsLimit() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let tabs = fixture.tabs
        let caller = try tabs.startAgentCaller(id: "test", name: "Test", logins: nil)
        for n in 0..<TabsController.agentTabLimit {
            _ = try #require(await tabs.openAgentTab(blank, for: caller, name: "t\(n)"))
        }
        await #expect(throws: AgentCallerError.self) {
            _ = try await tabs.openAgentTab(blank, for: caller, name: "one more")
        }
    }

    @Test func refreshLoginsCopiesNewSourceCookiesWithoutClosingTabs() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let tabs = fixture.tabs
        let space = try #require(tabs.tree.orderedSpaces.first)
        let source = try #require(tabs.profile(forSpace: space.id))
        defer { fixture.removeSourceStore() }
        let caller = try tabs.startAgentCaller(id: "test", name: "Test", logins: space.name)
        let id = try #require(await tabs.openAgentTab(blank, for: caller))
        let store = caller.profile.dataStore
        await source.dataStore.httpCookieStore.setCookie(cookie("session", "signed-in"))
        await source.dataStore.httpCookieStore.setCookie(HTTPCookie(properties: [
            .name: "other", .value: "x", .domain: "other.test", .path: "/"])!)

        let before = await tabs.agentSiteCookieCounts(caller, host: "workspace.example")
        #expect(before.workspace == 0 && before.source == 1)
        #expect(try await tabs.refreshAgentLogins(caller, domain: "workspace.example") == 1)
        let after = await tabs.agentSiteCookieCounts(caller, host: "workspace.example")
        #expect(after.workspace == 1 && after.source == 1)
        let differentSite = await tabs.agentSiteCookieCounts(caller, host: "notworkspace.example")
        #expect(differentSite.workspace == 0 && differentSite.source == 0)
        #expect(caller.profile.dataStore === store)
        #expect(tabs.agentTabs(of: caller) == [id])
        let copied = await values(store.httpCookieStore)
        #expect(copied["session"] == "signed-in" && copied["other"] == nil)
    }

    @Test func clickPreflightExplainsObstructionsAndForceClicksTheCoveredTarget() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let tabs = fixture.tabs
        let caller = try tabs.startAgentCaller(id: "test", name: "Test", logins: nil)
        let id = try #require(await tabs.openAgentTab(blank, for: caller))
        let page = try #require(tabs.session(for: id))
        let view = try #require(page.webView)
        #expect(await page.waitForLoad(timeout: .seconds(3), startGrace: .milliseconds(100)))
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML =
              '<button id="covered" onclick="window.targetClicked = true">Continue</button>' +
              '<div style="position:fixed;inset:0;z-index:1" aria-label="Overlay"></div>' +
              '<fieldset disabled><button id="disabled">Submit</button></fieldset>';
            """)

        let covered = await #expect(throws: AgentInputError.self) {
            try await page.agentClick(["selector": "#covered"], force: false)
        }
        #expect(covered?.localizedDescription.contains("is covered by") == true)
        #expect(covered?.localizedDescription.contains("Overlay") == true)
        #expect(try await view.evaluateJavaScript("window.targetClicked === true") as? Bool == false)

        let forced = try await page.agentClick(["selector": "#covered"], force: true)
        #expect(forced.hasSuffix("from script (force)."))
        #expect(try await view.evaluateJavaScript("window.targetClicked === true") as? Bool == true)

        for force in [false, true] {
            let disabled = await #expect(throws: AgentInputError.self) {
                try await page.agentClick(["selector": "#disabled"], force: force)
            }
            #expect(disabled?.localizedDescription.contains("is disabled") == true)
        }
    }

    @Test func coveredAriaHiddenControlSuggestsTheVisibleControlsRefFirst() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML =
              '<input id="submit" type="submit" value="Continue" aria-hidden="true" style="position:absolute;top:40px;left:40px;width:100px;height:40px">' +
              '<div id="overlay" role="button" aria-label="Continue" style="position:absolute;top:40px;left:40px;width:100px;height:40px;z-index:1;display:grid;place-items:center">' +
              '<span>Continue</span></div>';
            document.querySelector('#overlay').onclick = () => { window.overlayClicked = true; };
            void 0;
            """)
        let ref = try #require(await page.agentScript("return __nookDevPicker.ref(document.querySelector('#overlay'))") as? String)
        let error = await #expect(throws: AgentInputError.self) {
            try await page.agentClick(["selector": "#submit"], force: false)
        }
        let message = try #require(error?.localizedDescription)
        let retry = try #require(message.range(of: "Retry with ref: \(ref)"))
        let force = try #require(message.range(of: "force: true"))
        #expect(retry.lowerBound < force.lowerBound)
        #expect(try await view.evaluateJavaScript("window.overlayClicked === true") as? Bool == false)
        #expect(try await page.agentClick(["ref": ref], force: false).hasPrefix("Clicked button \"Continue\""))
        #expect(try await view.evaluateJavaScript("window.overlayClicked === true") as? Bool == true)
    }

    @Test func takeoverStopsPendingInputUntilThePersonIsDone() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        let tabs = fixture.tabs
        let caller = try #require(tabs.agentCaller(owning: page.itemID))
        let sibling = try #require(await tabs.openAgentTab(blank, for: caller))
        let other = try #require(tabs.session(for: sibling))
        _ = try await view.evaluateJavaScript("document.body.innerHTML = '<button>Apply</button>'; window.clicked = false; document.onclick = () => window.clicked = true; void 0")
        try page.beginAgentInput()
        #expect(page.agentExecutionState == .running)
        #expect(throws: AgentInputError.self) { try page.beginAgentInput() }
        page.agentFileChooser = { _ in [] }
        page.agentAcceptsDialogs = true
        page.personTookControl()
        #expect(page.agentExecutionState == .pausedByUser)
        #expect(page.agentFileChooser == nil && !page.agentAcceptsDialogs)
        try other.requireAgentControl()
        #expect(throws: AgentInputError.self) { try page.agentInsertText("unwanted") }
        await #expect(throws: AgentInputError.self) {
            try await page.agentClick(["selector": "button"], force: true)
        }
        tabs.setAgentHandoff(page.itemID, of: caller, reason: nil)
        // An old action cannot resume after an intervening handoff, even a very short one.
        #expect(throws: AgentInputError.self) { try page.agentEditCommand("insertNewline:") }
        page.endAgentInput(succeeded: false)
        #expect(page.agentExecutionState == .cancelled)
        #expect(try await view.evaluateJavaScript("window.clicked") as? Bool == false)
        tabs.setAgentHandoff(page.itemID, of: caller, reason: "Review this")
        page.personTookControl()
        #expect(caller.interventions[page.itemID]?.reason == "Review this")
        #expect(page.agentExecutionState == .waitingForUser)
        tabs.setAgentHandoff(page.itemID, of: caller, reason: nil)
        try page.beginAgentInput()
        _ = try await page.agentClick(["selector": "button"], force: true)
        page.endAgentInput(succeeded: true)
        #expect(page.agentExecutionState == .completed)
        #expect(try await view.evaluateJavaScript("window.clicked") as? Bool == true)
    }

    @Test func staleButtonReportsOnlyCurrentChoicesInTheOriginalForm() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        let result = try #require(await page.agentScript("""
            document.body.innerHTML = '<form><button>Old</button></form><button>Unrelated</button>';
            const form = document.querySelector('form');
            const old = __nookDevPicker.ref(form.querySelector('button'));
            form.innerHTML = '<input value="private"><button hidden>Hidden</button><button disabled>Disabled</button>' +
                '<button>Review</button><button>Review</button>';
            return {old, refs: [...form.querySelectorAll('button')].slice(-2).map(__nookDevPicker.ref)};
            """) as? [String: Any])
        let old = try #require(result["old"] as? String)
        let refs = try #require(result["refs"] as? [String])
        try #require(refs.count == 2)
        _ = try await view.evaluateJavaScript("window.clicks = 0; document.onclick = () => window.clicks++; void 0;")
        let error = await #expect(throws: AgentInputError.self) {
            try await page.agentClick(["ref": old], force: false)
        }
        let message = try #require(error?.localizedDescription)
        for ref in refs { #expect(message.contains("Review") && message.contains("[ref=\(ref)]")) }
        for excluded in ["private", "Hidden", "Disabled", "Unrelated"] { #expect(!message.contains(excluded)) }
        #expect(try await view.evaluateJavaScript("window.clicks") as? Int == 0)

        _ = try await view.evaluateJavaScript("""
            document.querySelector('form').innerHTML = '<button>One</button>'.repeat(4); void 0;
            """)
        let crowded = await #expect(throws: AgentInputError.self) {
            try await page.agentClick(["ref": refs[0]], force: true)
        }
        #expect(crowded?.localizedDescription.contains("Take a new snapshot") == true)
        _ = try await view.evaluateJavaScript("document.querySelector('form').remove()")
        let removed = await #expect(throws: AgentInputError.self) {
            try await page.agentClick(["ref": refs[1]], force: false)
        }
        #expect(removed?.localizedDescription.contains("Take a new snapshot") == true)
    }

    @Test func agentUsesStableRefsAcrossNestedFramesAndOpenShadows() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        _ = try await view.callAsyncJavaScript("""
            const attachFrame = (root, frame, html) => new Promise(resolve => {
              frame.onload = resolve;
              frame.srcdoc = html;
              root.append(frame);
            });
            document.body.innerHTML = '<div style="height:1100px"></div><div id="outer-host"></div>';
            const outer = document.createElement('iframe');
            outer.style.cssText = 'width:350px;height:280px;border:7px solid red;transform:scale(.9);transform-origin:top left';
            const outerRoot = document.querySelector('#outer-host').attachShadow({mode: 'open'});
            await attachFrame(outerRoot, outer, '<div style="height:400px"></div><div id="inner-host"></div>');
            const inner = outer.contentDocument.createElement('iframe');
            inner.style.cssText = 'width:280px;height:180px;border:5px solid blue';
            await attachFrame(outer.contentDocument.body, inner, '<div id="component"></div>');
            const host = inner.contentDocument.querySelector('#component');
            const root = host.attachShadow({mode: 'open'});
            root.innerHTML = '<button id="run"><span>Nested action</span></button><label id="label" for="secret">Nested secret</label>' +
              '<input id="secret" aria-labelledby="label" type="password">';
            root.querySelector('#secret').value = 'old-secret';
            window.clicks = 0;
            root.querySelector('#run').onclick = event => { if (event.isTrusted) window.clicks++; };
            root.querySelector('#secret').onkeydown = event => {
              window.lastKey = event.key;
              if (event.key === 'Escape') event.preventDefault();
            };
            root.querySelector('#secret').onkeyup = event => { window.releasedKey = event.key; };
            window.innerFixtureFrame = inner;
            """, arguments: [:], in: nil, contentWorld: .page)

        let outlineScript = "return __nookDevPicker.snapshot('', 12, 300)"
        let outline = try #require(await page.agentScript(outlineScript) as? String)
        #expect(outline.contains("open shadow root"))
        #expect(outline.contains("button \"Nested action\""))
        #expect(outline.contains("textbox \"Nested secret\" [value hidden]"))
        #expect(!outline.contains("old-secret"))
        #expect(try await page.agentScript(outlineScript) as? String == outline)

        let target = try #require(outline.split(separator: "\n").first { $0.contains("Nested action") })
        let ref = try #require(target.split(separator: "=").last?.dropLast()).description
        #expect(try await page.agentClick(["ref": ref], force: false).hasPrefix("Clicked button"))
        #expect(try await view.evaluateJavaScript("window.clicks") as? Int == 1)

        _ = try await view.evaluateJavaScript("""
            document.body.insertAdjacentHTML('beforeend', '<div id="obstruction" aria-label="Outer overlay" style="position:fixed;inset:0;z-index:10"></div>');
            """)
        let covered = await #expect(throws: AgentInputError.self) {
            try await page.agentClick(["ref": ref], force: false)
        }
        #expect(covered?.localizedDescription.contains("covered by div \"Outer overlay\"") == true)
        _ = try await view.evaluateJavaScript("document.querySelector('#obstruction').remove()")

        let field = try #require(await page.agentScript("""
            return __nookAgent.focusField({selector: '#secret'}, true, '-new');
            """) as? [String: Any])
        let secretRef = try #require(field["ref"] as? String)
        #expect(field["focused"] as? Bool == true)
        #expect(field["before"] == nil)
        try page.agentInsertText("-new")
        _ = try await page.agentScript("return await __nookAgent.finishFill(ref)", arguments: ["ref": secretRef])
        #expect(try await view.evaluateJavaScript("""
            window.innerFixtureFrame.contentDocument.querySelector('#component').shadowRoot.querySelector('#secret').value === 'old-secret-new'
            """) as? Bool == true)
        let probe = try #require(await page.agentScript("""
            return __nookAgent.probe({ref});
            """, arguments: ["ref": secretRef]) as? [String: Any])
        #expect(probe["filled"] as? Bool == true)
        #expect(probe["focused"] as? Bool == true)
        #expect(probe["value"] as? String == nil)

        let key = try #require(await page.agentScript("""
            return __nookAgent.keyDown({}, 'Escape', {});
            """) as? [String: Any])
        #expect(key["prevented"] as? Bool == true)
        #expect(try await view.evaluateJavaScript("window.lastKey") as? String == "Escape")
        _ = try await page.agentScript("__nookAgent.keyUp('Escape', {})")
        #expect(try await view.evaluateJavaScript("window.releasedKey") as? String == "Escape")
        let tab = try #require(await page.agentScript("return __nookAgent.keyDown({}, 'Tab', {shift: true})") as? [String: Any])
        #expect((tab["focused"] as? String)?.contains("Nested action") == true)

        _ = try await view.callAsyncJavaScript("""
            const frame = window.innerFixtureFrame;
            window.oldButton = frame.contentDocument.querySelector('#component').shadowRoot.querySelector('#run');
            await new Promise(resolve => {
              frame.onload = resolve;
              frame.srcdoc = '<button id="run">Replacement</button>';
            });
            """, arguments: [:], in: nil, contentWorld: .page)
        let stale = await #expect(throws: AgentInputError.self) {
            try await page.agentClick(["ref": ref], force: true)
        }
        #expect(stale?.localizedDescription.contains("Take a new snapshot") == true)
        #expect(try await page.agentScript("return __nookAgent.probe({selector: '#run'}).count") as? Int == 1)
    }

    @Test func inaccessibleFrameAndClosedShadowKeepTheirContentsPrivate() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        _ = try await view.callAsyncJavaScript("""
            const root = document.body.appendChild(document.createElement('div')).attachShadow({mode: 'closed'});
            root.innerHTML = '<button id="private-control">Closed shadow content</button>';
            const frame = document.createElement('iframe');
            frame.title = 'External sign-in';
            frame.setAttribute('sandbox', '');
            frame.srcdoc = '<button id="private-control">Sandboxed content</button>';
            await new Promise(resolve => {
              frame.onload = resolve;
              document.body.append(frame);
            });
            """, arguments: [:], in: nil, contentWorld: .page)

        let outline = try #require(await page.agentScript("return __nookDevPicker.snapshot('', 12, 300)") as? String)
        #expect(outline.contains("External sign-in"))
        #expect(outline.contains("use handoff"))
        #expect(!outline.contains("Closed shadow content"))
        #expect(!outline.contains("Sandboxed content"))
        let error = await #expect(throws: AgentInputError.self) {
            try await page.agentClick(["selector": "#private-control"], force: false)
        }
        #expect(error?.localizedDescription.contains("use handoff") == true)
    }

    @Test(arguments: [true, false], [true, false])
    func fileInputInSameOriginIframeReceivesFilesAndEvents(useChooser: Bool, nested: Bool) async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        let file = fixture.directory.appendingPathComponent("upload.txt")
        let payload = Data("hello".utf8)
        try payload.write(to: file)
        _ = try await view.callAsyncJavaScript("""
            document.body.innerHTML = '<input id="upload" type="file">';
            const frame = document.createElement('iframe');
            frame.id = 'upload-frame';
            frame.srcdoc = '<label for="upload">Frame attachment</label><input id="upload" type="file" hidden multiple>';
            await new Promise(resolve => {
              frame.onload = resolve;
              document.body.append(frame);
            });
            let root = frame.contentDocument;
            if (nested) {
              const inner = root.createElement('iframe');
              inner.id = 'nested-upload';
              inner.srcdoc = '<div id="uploader"></div>';
              await new Promise(resolve => {
                inner.onload = resolve;
                root.body.replaceChildren(inner);
              });
              root = inner.contentDocument.querySelector('#uploader').attachShadow({mode: 'open'});
              root.innerHTML = frame.srcdoc.replace(' hidden', '');
            }
            const input = root.querySelector('input');
            window.uploadEvents = [];
            for (const type of ['input', 'change']) {
              input.addEventListener(type, event => window.uploadEvents.push(event.type));
            }
            """, arguments: ["nested": nested], in: nil, contentWorld: .page)

        let target = try #require(await page.agentScript("""
            const spec = {selector: 'label'};
            if (nested) spec.ref = __nookDevPicker.ref(__nookAgent.find(spec));
            return __nookAgent.fileInput(spec, nested ? '#nested-upload' : '#upload-frame');
            """, arguments: ["nested": nested]) as? [String: Any])
        let ref = try #require(target["ref"] as? String)
        #expect(target["multiple"] as? Bool == true)
        #expect((target["element"] as? String)?.contains("Frame attachment") == true)

        if useChooser {
            page.agentFileChooser = { _ in [file] }
            defer { page.agentFileChooser = nil }
            _ = try await page.agentScript("__nookAgent.clickFileInput(ref)", arguments: ["ref": ref])
            let deadline = ContinuousClock.now + .seconds(2)
            while ContinuousClock.now < deadline {
                let attached = try await page.agentScript("return __nookAgent.attachedFiles()") as? [String: Any]
                if attached?["changed"] as? Bool == true { break }
                try await Task.sleep(for: .milliseconds(25))
            }
        } else {
            _ = try await page.agentScript("__nookAgent.setFiles(ref, files)", arguments: [
                "ref": ref,
                "files": [["name": "upload.txt", "type": "text/plain", "base64": payload.base64EncodedString(), "modified": 0]],
            ])
        }
        let attached = try #require(await page.agentScript("return __nookAgent.attachedFiles()") as? [String: Any])
        #expect(attached["changed"] as? Bool == true)
        #expect((attached["files"] as? [[String: Any]])?.first?["name"] as? String == "upload.txt")
        #expect(try await view.evaluateJavaScript("window.uploadEvents") as? [String] == ["input", "change"])
        #expect(try await view.evaluateJavaScript("document.querySelector('#upload').files.length") as? Int == 0)
    }

    @Test func fileInputRejectsAnIframeWithAnOpaqueOrigin() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        _ = try await view.callAsyncJavaScript("""
            const frame = document.createElement('iframe');
            frame.id = 'sandboxed';
            frame.setAttribute('sandbox', '');
            frame.srcdoc = '<input type="file">';
            await new Promise(resolve => {
              frame.onload = resolve;
              document.body.append(frame);
            });
            """, arguments: [:], in: nil, contentWorld: .page)

        let error = await #expect(throws: AgentInputError.self) {
            try await page.agentScript("return __nookAgent.fileInput({ selector: 'input' }, '#sandboxed')")
        }
        #expect(error?.localizedDescription.contains("Pick a same-origin iframe") == true)
    }

    @Test func probesReportFilledWithoutReturningSensitiveValues() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML = '<input type="password"><input autocomplete="section-pay CC-Number">' +
              '<input autocomplete="one-time-code"><input type="password" id="empty"><input id="ordinary">';
            for (const el of document.querySelectorAll('input:not(#empty)')) el.value = 'sample';
            void 0;
            """)
        let probes = try #require(await page.agentScript("""
            return [...document.querySelectorAll('input')].map(el =>
                __nookAgent.probe({ref: __nookDevPicker.ref(el)}));
            """) as? [[String: Any]])
        try #require(probes.count == 5)
        for (i, probe) in probes.prefix(4).enumerated() {
            #expect(probe["sensitive"] as? Bool == true)
            #expect(probe["filled"] as? Bool == (i != 3))
            #expect(probe["value"] as? String == nil)
        }
        #expect(probes[4]["value"] as? String == "sample")
    }

    @Test func passwordValuesStayOutOfSnapshotsAndTheirDiffs() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        let snapshot = "return __nookDevPicker.snapshot('', 12, 300)"
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML = '<input id="password" type="password"><input id="ordinary">';
            document.querySelector('#password').value = 'old-secret';
            document.querySelector('#ordinary').value = 'old-visible';
            void 0;
            """)
        let before = try #require(await page.agentScript(snapshot) as? String)
        _ = try await view.evaluateJavaScript("""
            document.querySelector('#password').value = 'new-secret';
            document.querySelector('#ordinary').value = 'new-visible';
            void 0;
            """)
        let after = try #require(await page.agentScript(snapshot) as? String)
        #expect(before.contains("value hidden"))
        #expect(after.contains("value hidden"))
        #expect(!before.contains("old-secret"))
        #expect(!after.contains("new-secret"))
        let diff = DevHandoff.snapshotDiff(old: before, new: after)
        #expect(diff.contains("old-visible") && diff.contains("new-visible"))
        #expect(!diff.contains("old-secret") && !diff.contains("new-secret"))
    }

    @Test(arguments: [true, false])
    func nativeClickReportsAnUnexpectedTarget(navigates: Bool) async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML =
              '<button id="target" style="position:absolute;top:30px;left:30px;width:100px">Continue</button>' +
              '<button id="other" style="position:absolute;top:30px;left:180px;width:100px">Other</button>';
            document.querySelector('#other').onclick = () => {
              if (\(navigates)) location.href = 'about:blank?navigated';
              else window.otherClicked = true;
            };
            void 0;
            """)
        // Simulate the page's hit target changing between preflight and event delivery.
        view.clickXOffset = 150
        let start = page.loadingNavigationID
        let error = await #expect(throws: AgentInputError.self) {
            try await page.agentClick(["selector": "#target"], force: false)
        }
        #expect(error?.localizedDescription.contains("landed on button \"Other\"") == true)
        if navigates {
            #expect(await page.waitForLoad(timeout: .seconds(3), startGrace: .milliseconds(100)))
            #expect(page.loadingNavigationID != start)
            #expect(view.url?.absoluteString == "about:blank?navigated")
        } else {
            #expect(try await view.evaluateJavaScript("window.otherClicked === true") as? Bool == true)
        }
    }

    @Test func nativeClickConfirmsTheIntendedTargetDuringNavigation() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML = '<a id="target" href="about:blank?navigated">Continue</a>';
            """)
        let result = try await page.agentClick(["selector": "#target"], force: false)
        #expect(result.hasPrefix("Clicked link \"Continue\""))
        #expect(await page.waitForLoad(timeout: .seconds(3), startGrace: .milliseconds(100)))
        #expect(view.url?.absoluteString == "about:blank?navigated")
    }

    @Test func nativeClickTimesOutWithoutAnEvent() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        // The page's listener is there first, so it can keep the click from the agent's.
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML = '<button id="target">Continue</button>';
            window.addEventListener('click', e => { if (window.swallow) e.stopImmediatePropagation(); }, true);
            window.swallow = true;
            """)
        let error = await #expect(throws: AgentInputError.self) {
            try await page.agentClick(["selector": "#target"], force: false)
        }
        #expect(error?.localizedDescription.contains("The page did not report a mouse click") == true)

        _ = try await view.evaluateJavaScript("window.swallow = false")
        let next = try await page.agentClick(["selector": "#target"], force: false)
        #expect(next.hasPrefix("Clicked button \"Continue\""))
    }

    @Test func clickLeavesThePersonsFocusAndTheViewsOwnMouseHandlingAlone() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        // As in the app: the agent's page shares a window with the field the person types in.
        let content = NSView(frame: view.frame)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        content.addSubview(view)
        content.addSubview(field)
        window.contentView = content
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor())
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML = '<button id="target" style="position:absolute;top:100px;left:100px">Continue</button>';
            """)

        let result = try await page.agentClick(["selector": "#target"], force: false)

        #expect(result.hasPrefix("Clicked button \"Continue\""))
        #expect(view.personMouseEvents == 0)
        #expect(window.firstResponder === editor)
        #expect(field.currentEditor() === editor)
    }

    @Test func hiddenPageFocusingAFieldLeavesThePersonsFocusAndStillTakesTheAgentsText() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        let content = NSView(frame: view.frame)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        content.addSubview(view)
        content.addSubview(field)
        window.contentView = content
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML = '<input id="first" style="position:absolute;top:100px;left:100px">'
              + '<input id="second" style="position:absolute;top:200px;left:100px">';
            """)
        // What the switch is for: without it the page's own focus takes the window's.
        #expect(window.makeFirstResponder(field))
        _ = try await view.evaluateJavaScript("document.querySelector('#first').focus(); 1")
        try await Task.sleep(for: .milliseconds(200))
        #expect(window.firstResponder === view)

        view.setPageMayTakeKeyboardFocus(false)
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor())
        _ = try await view.evaluateJavaScript("document.querySelector('#second').focus(); 1")
        try await Task.sleep(for: .milliseconds(200))
        #expect(window.firstResponder === editor)

        #expect(try await page.agentClick(["selector": "#first"], force: false).hasPrefix("Clicked"))
        try page.agentInsertText("typed")
        try await Task.sleep(for: .milliseconds(200))
        #expect(window.firstResponder === editor)
        #expect(field.currentEditor() === editor)
        #expect(try await view.evaluateJavaScript("document.querySelector('#first').value") as? String == "typed")
    }

    @Test func inputRejectsRenamedTargetsAndAmbiguousOptions() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML =
              '<section id="scope"><button>Next</button></section><button>Next</button>' +
              '<div role="listbox" id="cities"><div role="option">Paris</div><div role="option">Paris</div></div>';
            """)
        let ref = try #require(await page.agentScript("""
            return __nookDevPicker.ref(__nookAgent.find({selector: 'button', within: '#scope'}));
            """) as? String)
        _ = try await view.evaluateJavaScript("document.querySelector('button').textContent = 'Submit'")
        await #expect(throws: AgentInputError.self) {
            _ = try await page.agentScript("__nookAgent.find({ref})", arguments: ["ref": ref])
        }
        await #expect(throws: AgentInputError.self) {
            _ = try await page.agentScript("__nookAgent.find({selector: 'button'})")
        }
        await #expect(throws: AgentInputError.self) {
            _ = try await page.agentScript("__nookAgent.choiceTarget({selector: '#cities'}, 'Paris', '')")
        }
        let selected = try await page.agentScript("""
            const ref = __nookDevPicker.ref(document.querySelector('[role=option]:last-child'));
            return __nookAgent.choiceTarget({selector: '#cities'}, '', ref) === ref;
            """)
        #expect(selected as? Bool == true)
    }

    @Test func inputRejectsSelectReversionOutsideASequence() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML = '<select><option>A</option><option>B</option></select>';
            document.querySelector('select').onchange = event => {
              const select = event.target;
              queueMicrotask(() => { select.selectedIndex = 0; });
            };
            void 0;
            """)
        await #expect(throws: AgentInputError.self) {
            _ = try await page.agentScript("""
                const field = __nookAgent.focusField({selector: 'select'}, false);
                return await __nookAgent.selectOption(field.ref, 'B');
                """)
        }
    }

    @Test func labelTargetingRequiresOneMatchingFieldInScope() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML = '<form><label>Email<input></label></form>' +
              '<form id="second"><input id="match" placeholder="Email"></form>';
            """)
        await #expect(throws: AgentInputError.self) {
            _ = try await page.agentScript("__nookAgent.find({label:'Email'})")
        }
        let id = try await page.agentScript("return __nookAgent.find({label:'Email',within:'#second'}).id")
        #expect(id as? String == "match")
    }

    @Test func inputVerifiesFormattedTextAndRejectsSilentReversion() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML = '<input type="tel" id="phone"><input type="password" id="secret">';
            document.querySelector('#phone').oninput = event => { event.target.value = '123-456'; };
            document.querySelector('#secret').oninput = event => { event.target.value = ''; };
            void 0;
            """)
        let result = try await page.agentScript("""
            const field = __nookAgent.focusField({selector: '#phone'}, false, '123456');
            return await __nookAgent.finishFill(field.ref);
            """)
        #expect(result as? Bool == false)
        #expect(try await view.evaluateJavaScript("document.querySelector('#phone').value") as? String == "123-456")
        let error = await #expect(throws: AgentInputError.self) {
            _ = try await page.agentScript("""
                const field = __nookAgent.focusField({selector: '#secret'}, false, 'private-test-value');
                return await __nookAgent.finishFill(field.ref);
                """)
        }
        let message = try #require(error?.localizedDescription)
        #expect(message.contains("did not retain"))
        #expect(!message.contains("private-test-value"))
    }

    @Test func clickFocusesAMenuSelectWithoutOpeningItsMenu() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML =
              '<select id="menu" aria-label="Relocate"><option value="">Please Select</option><option value="y">Yes</option><option value="n">No</option></select>' +
              '<select id="list" aria-label="Shift" size="3" style="position:absolute;top:100px;left:100px"><option>Day</option><option>Night</option></select>';
            window.presses = 0;
            addEventListener('mousedown', () => window.presses++, true);
            """)

        let result = try await page.agentClick(["selector": "#menu"], force: false)
        #expect(result.contains("without clicking"))
        #expect(result.hasSuffix("Options: Please Select, Yes, No"))
        #expect(try await view.evaluateJavaScript("document.activeElement.id") as? String == "menu")
        #expect(try await view.evaluateJavaScript("window.presses") as? Int == 0)

        // What the answer points to: fill's script path finds the select and sets it.
        let field = try #require(await page.agentScript("return __nookAgent.focusField({ selector: '#menu' }, false)") as? [String: Any])
        let ref = try #require(field["ref"] as? String)
        #expect(field["select"] as? Bool == true)
        #expect(try await page.agentScript("return await __nookAgent.selectOption(ref, 'Yes')", arguments: ["ref": ref]) as? Bool == true)
        #expect(try await view.evaluateJavaScript("document.querySelector('#menu').value") as? String == "y")

        // A list box shows no menu, so it takes the click.
        #expect(try await page.agentClick(["selector": "#list"], force: false).hasPrefix("Clicked"))
        #expect(try await view.evaluateJavaScript("window.presses") as? Int == 1)
    }

    @Test func clickCannotRaiseThePasteMenuToReadTheClipboard() async throws {
        let fixture = Workspace()
        defer { fixture.cleanUp() }
        let (page, view, window) = try await clickPage(in: fixture)
        defer { window.contentView = nil }
        // Checked first: with requests on, the click below would open the menu and never return.
        let asks = try pasteRequestsEnabled(in: view.configuration.preferences)
        try #require(!asks)
        _ = try await view.evaluateJavaScript("""
            document.body.innerHTML = '<button id="target">Paste</button><input id="field">';
            document.querySelector('#target').addEventListener('click', () => {
              document.querySelector('#field').focus();
              window.pasted = document.execCommand('paste');
            });
            """)

        #expect(try await page.agentClick(["selector": "#target"], force: false).hasPrefix("Clicked"))
        #expect(try await view.evaluateJavaScript("window.pasted") as? Bool == false)
    }

    /// Whether a page with these preferences may ask the person for their clipboard.
    private func pasteRequestsEnabled(in preferences: WKPreferences) throws -> Bool {
        let list = NSSelectorFromString("_features")
        let isEnabled = NSSelectorFromString("_isEnabledForFeature:")
        typealias Features = @convention(c) (AnyClass, Selector) -> NSArray
        let features = unsafeBitCast((WKPreferences.self as AnyObject).method(for: list), to: Features.self)(WKPreferences.self, list)
        let feature = try #require(features.first { ($0 as AnyObject).value(forKey: "key") as? String == "DOMPasteAccessRequestsEnabled" })
        typealias Getter = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
        return unsafeBitCast(preferences.method(for: isEnabled), to: Getter.self)(preferences, isEnabled, feature as AnyObject)
    }

    private func clickPage(in fixture: Workspace) async throws -> (PageSession, RecordingWebView, NSWindow) {
        let tabs = fixture.tabs
        let caller = try tabs.startAgentCaller(id: "test", name: "Test", logins: nil)
        let id = try #require(await tabs.openAgentTab(blank, for: caller))
        let page = try #require(tabs.session(for: id))
        let view = try #require(page.webView as? RecordingWebView)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        #expect(await page.waitForLoad(timeout: .seconds(3), startGrace: .milliseconds(100)))
        return (page, view, window)
    }

    private func cookie(_ name: String, _ value: String) -> HTTPCookie {
        HTTPCookie(properties: [.name: name, .value: value, .domain: "workspace.example", .path: "/"])!
    }

    private func values(_ store: WKHTTPCookieStore) async -> [String: String] {
        Dictionary(uniqueKeysWithValues: await store.allCookies().map { ($0.name, $0.value) })
    }
}

@MainActor
final class Workspace: WebViewProvider, PageSessionDelegate {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let sourceID = UUID()
    let tabs: TabsController

    init() {
        let settings = NookSettingsService()
        tabs = TabsController(settings: settings, windowRegistry: WindowRegistry(),
                              blocker: ContentBlockerManager(settings: settings),
                              sponsorBlock: SponsorBlockManager(settings: settings),
                              siteRouting: SiteRoutingManager(settings: settings),
                              legacyProfiles: [(sourceID, "Source")], directory: directory)
        tabs.webViews = self
        tabs.sessionDelegate = self
    }

    func cleanUp() {
        for id in Array(tabs.agentCallers.keys) { tabs.endAgentCaller(id) }
        try? FileManager.default.removeItem(at: directory)
    }

    func removeSourceStore() {
        tabs.forgetProfile(sourceID)
        WKWebsiteDataStore.remove(forIdentifier: sourceID) { _ in }
    }

    func makeWebView(configuration: WKWebViewConfiguration) -> WKWebView {
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        return RecordingWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
    }
    func webView(for itemID: UUID, in windowID: UUID) -> WKWebView? { nil }
    func allWebViews(for itemID: UUID) -> [WKWebView] { [] }
    func releaseWebViews(for session: PageSession) {}
    func removeFromContainers(_ webView: WKWebView) {}

    var currentProfile: Profile? { nil }
    var currentProfilePublisher: AnyPublisher<Profile?, Never> { Empty().eraseToAnyPublisher() }
    func navigateAcrossWindows(_ itemID: UUID, to url: URL) {}
    func windowSpaceChanged(_ window: BrowserWindowState) {}
    func addDownload(_ download: WKDownload, originalURL: URL, suggestedFilename: String) {}
    func saveFile(_ data: Data, suggestedFilename: String, originalURL: URL, from webView: WKWebView) {}
    func toggleFullScreen(for webView: WKWebView) -> Bool { false }
    func presentPeek(url: URL, from session: PageSession) {}
    func lookupAction(card: Int, from session: PageSession) {}
    func presentPopupWindow(_ session: PageSession) { Issue.record("Agent popups stay in the workspace") }
    func handleAuthenticationChallenge(
        _ challenge: URLAuthenticationChallenge, for session: PageSession,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) -> Bool { false }
    func loadZoom(for itemID: UUID) {}
    func setMuteState(_ muted: Bool, for itemID: UUID) {}
    func requestPictureInPicture(for session: PageSession, webView: WKWebView?) {}
    func configureShortcutDetection(in webView: WKWebView) {}
    func shortcutDetectorDidNavigate(to url: URL) {}
    func updateDetectedShortcuts(for url: String, shortcuts: Set<String>) {}
    func installWebStoreScript(in webView: WKWebView) -> AnyObject? { nil }
    func removeWebStoreHandler(from controller: WKUserContentController) {}
}

private final class RecordingWebView: WKWebView {
    private(set) var requests: [URLRequest] = []
    private(set) var mutedAtFirstLoad: Bool?
    /// Moves where an agent's click lands, as a page that shifted after the click was aimed.
    var clickXOffset: CGFloat = 0
    /// Presses that came through the view, as the person's do.
    private(set) var personMouseEvents = 0

    override func load(_ request: URLRequest) -> WKNavigation? {
        if requests.isEmpty { mutedAtFirstLoad = isMuted }
        requests.append(request)
        return super.load(request)
    }

    // The app's view takes the keyboard focus on the person's press.
    override func mouseDown(with event: NSEvent) {
        personMouseEvents += 1
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    // An agent's click maps its point to the window through this.
    override func convert(_ point: NSPoint, to view: NSView?) -> NSPoint {
        var converted = super.convert(point, to: view)
        if view == nil { converted.x += clickXOffset }
        return converted
    }
}
