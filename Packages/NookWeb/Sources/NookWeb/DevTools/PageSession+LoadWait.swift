// Licensed under GPL-3.0. See LICENSE.
//
//  PageSession+LoadWait.swift
//  NookWeb
//
//  Waiting for a page to finish loading, for agents: woken by `loadingState` changing, not by
//  polling the view.
//

import Foundation
import Observation
import WebKit

extension PageSession {
    public enum AgentLoadReadiness: Equatable {
        case finished
        case interactive
        case uncommitted
        case parsing
        case renderingUnavailable
        case interrupted
        case navigationFailed
    }

    enum AgentRenderState: Equatable {
        case interactive
        case parsing
        case unavailable
    }

    /// The load timeout covers navigation; two short, independently bounded render probes can
    /// follow it. A provisional load must never probe the previous document for readiness.
    public func agentLoadReadiness(
        timeout: Duration, startGrace: Duration, expectsNavigation: Bool, allowInteractive: Bool = false,
        recover: () -> Bool
    ) async -> AgentLoadReadiness {
        await agentLoadReadiness(timeout: timeout, startGrace: startGrace, expectsNavigation: expectsNavigation,
                                 allowInteractive: allowInteractive, probe: Self.probeAgentRendering, recover: recover)
    }

    func agentLoadReadiness(
        timeout: Duration, startGrace: Duration, expectsNavigation: Bool, allowInteractive: Bool = false,
        probe: (WKWebView) async -> AgentRenderState, recover: () -> Bool
    ) async -> AgentLoadReadiness {
        let startedLoading = isLoading
        let deadline = ContinuousClock.now + timeout
        if allowInteractive {
            if !startedLoading, startGrace > .zero {
                await loadingChange(within: min(startGrace, timeout))
            }
            while loadingState == .didStartProvisionalNavigation, !Task.isCancelled {
                let left = deadline - .now
                guard left > .zero else { break }
                await loadingChange(within: left)
            }
        } else {
            _ = await waitForLoad(timeout: timeout, startGrace: startGrace)
        }
        guard !Task.isCancelled else { return .interrupted }
        switch loadingState {
        case .didStartProvisionalNavigation:
            return .uncommitted
        case .idle where expectsNavigation || startedLoading:
            return .uncommitted
        case .didFail, .didFailProvisionalNavigation:
            return .navigationFailed
        case .idle, .didCommit, .didFinish:
            break
        }

        guard let view = webView else { return .interrupted }
        let navigation = loadingNavigationID
        func sameDocument() -> Bool {
            !Task.isCancelled && webView === view && loadingNavigationID == navigation
                && loadingState != .didStartProvisionalNavigation
        }

        var render = await probe(view)
        guard sameDocument() else { return .interrupted }
        if case .didFail = loadingState { return .navigationFailed }
        if case .didFailProvisionalNavigation = loadingState { return .navigationFailed }
        if loadingState == .idle, expectsNavigation || startedLoading { return .interrupted }
        while allowInteractive, render == .parsing, loadingState == .didCommit, deadline > .now {
            try? await ContinuousClock().sleep(until: min(deadline, .now + .milliseconds(100)))
            guard sameDocument() else { return .interrupted }
            render = await probe(view)
            guard sameDocument() else { return .interrupted }
        }
        if render == .unavailable, recover() {
            render = await probe(view)
            guard sameDocument() else { return .interrupted }
        }

        switch loadingState {
        case .didFail, .didFailProvisionalNavigation:
            return .navigationFailed
        case .idle where expectsNavigation || startedLoading:
            return .interrupted
        case .idle, .didFinish:
            return render == .interactive ? .finished : .renderingUnavailable
        case .didCommit:
            switch render {
            case .interactive: return .interactive
            case .parsing: return .parsing
            case .unavailable: return .renderingUnavailable
            }
        case .didStartProvisionalNavigation:
            return .interrupted
        }
    }

    // Two frame callbacks catch a suspended frame loop even if document.visibilityState
    // still reads visible. Use an isolated world so page script cannot override the probe.
    static let agentRenderProbe = """
        if (document.visibilityState !== 'visible') return 'unavailable';
        return await new Promise(resolve => {
            let frame;
            const timer = setTimeout(() => {
                cancelAnimationFrame(frame);
                resolve('unavailable');
            }, 500);
            frame = requestAnimationFrame(() => {
                frame = requestAnimationFrame(() => {
                    clearTimeout(timer);
                    if (document.visibilityState !== 'visible') resolve('unavailable');
                    else resolve(document.readyState === 'loading' ? 'parsing' : 'interactive');
                });
            });
        });
        """

    private static func probeAgentRendering(_ view: WKWebView) async -> AgentRenderState {
        let once = ResumeOnce<AgentRenderState>()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            once.timer = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(750))
                once.resume(.unavailable)
            }
            Task { @MainActor [weak once] in
                let result = try? await view.callAsyncJavaScript(agentRenderProbe, arguments: [:], in: nil,
                                                                contentWorld: .world(name: "NookAgentReadiness"))
                switch result as? String {
                case "interactive": once?.resume(.interactive)
                case "parsing": once?.resume(.parsing)
                default: once?.resume(.unavailable)
                }
            }
        }
    }

    /// Waits until the page stops loading; false when it is still loading after `timeout`.
    /// `startGrace`: how long to wait for a load to start when none is running, for a load a
    /// click or script asked for that WebKit has not started yet.
    public func waitForLoad(timeout: Duration, startGrace: Duration = .zero) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        if !isLoading, startGrace > .zero {
            await loadingChange(within: min(startGrace, timeout))
        }
        while isLoading {
            let left = deadline - clock.now
            guard left > .zero, !Task.isCancelled else { return false }
            await loadingChange(within: left)
        }
        return true
    }

    /// Returns at the next change of the loading state, or after `limit`.
    private func loadingChange(within limit: Duration) async {
        let once = ResumeOnce<Void>()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            once.continuation = continuation
            withObservationTracking {
                _ = loadingState
                _ = loadingNavigationID
            } onChange: {
                // Fires before the new value is stored; the waiter reads it after this hop.
                Task { @MainActor in once.resume(()) }
            }
            once.timer = Task { @MainActor in
                try? await Task.sleep(for: limit)
                once.resume(())
            }
        }
    }
}

@MainActor
private final class ResumeOnce<Value: Sendable> {
    var continuation: CheckedContinuation<Value, Never>?
    var timer: Task<Void, Never>?

    func resume(_ value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
        timer?.cancel()
        timer = nil
    }
}
