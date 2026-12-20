// Licensed under GPL-3.0. See LICENSE.
//
//  PageSession+AgentInput.swift
//  NookWeb
//
//  Clicks and typing for DevMCP agents. A click is a real mouse event handed to WebKit, so the
//  page sees a trusted click at the element's centre; text goes in through the view's text
//  input, as typing does. Neither goes through the window or the app's handling of the person's
//  mouse, so the person's focus and key window stay as they are. Finding elements runs in the
//  picker's isolated world, where snapshot refs live.
//
//  A hidden agent page still sits in the person's window, so a click never opens a native menu
//  either: the menu is a window of its own, shown on their screen and holding the keyboard.
//
//  Keys are the exception: a native key event WebKit leaves unhandled is resent to the app's
//  key window, which is the person's, so keys are synthetic events plus their default action.
//

import AppKit
import WebKit

/// State of work on a single tab. A completed input still needs a separate outcome check.
public enum AgentExecutionState: String {
    case idle, running, pausedByUser, waitingForUser, readyToResume, waitingForPage, completed, cancelled, failed
}

extension PageSession {
    public var agentExecutionState: AgentExecutionState {
        if let intervention = controller?.agentCaller(owning: itemID)?.interventions[itemID] {
            if intervention.completed { return .readyToResume }
            return personPausedInput ? .pausedByUser : .waitingForUser
        }
        if agentInputInProgress { return .running }
        if isLoading || agentWaitCount > 0 { return .waitingForPage }
        return lastAgentInput
    }

    /// Nook delivers agent clicks straight to WebKit, bypassing the person's event handlers.
    public func personTookControl() {
        guard isAgentPage, let controller, let caller = controller.agentCaller(owning: itemID),
              caller.interventions[itemID] == nil else { return }
        controller.setAgentHandoff(itemID, of: caller, reason: "The person took control of this tab.")
        personPausedInput = true
    }

    func handoffChanged(toPerson: Bool) {
        personPausedInput = false
        guard toPerson else { return }
        agentFileChooser = nil
        agentAcceptsDialogs = false
        if agentInputInProgress { interruptedAgentInput = true }
        cancelAgentScroll?()
    }

    public func requireAgentControl() throws {
        try Task.checkCancellation()
        guard !interruptedAgentInput, controller?.agentCaller(owning: itemID)?.interventions[itemID] == nil else {
            throw AgentInputError.page("Input paused for the person. Wait for them to finish, then inspect the tab again.")
        }
    }

    public func beginAgentInput() throws {
        try requireAgentControl()
        guard !agentInputInProgress else { throw AgentInputError.page("Another action is running in this tab.") }
        agentInputInProgress = true
    }

    public func endAgentInput(succeeded: Bool) {
        lastAgentInput = interruptedAgentInput || Task.isCancelled ? .cancelled : (succeeded ? .completed : .failed)
        agentInputInProgress = false
        interruptedAgentInput = false
    }

    public func agentInputScript(_ body: String, arguments: [String: Any] = [:]) async throws -> Any? {
        try requireAgentControl()
        return try await agentScript(body, arguments: arguments)
    }

    /// Runs `body` as an async function in the picker's world with `__nookAgent` installed.
    public func agentScript(_ body: String, arguments: [String: Any] = [:]) async throws -> Any? {
        guard let webView else { throw AgentInputError.noPage }
        do {
            return try await webView.callAsyncJavaScript(
                DevPickerScript.source + AgentInputScript.source + "\n" + AgentSequenceScript.source + "\n" + body,
                arguments: arguments, in: nil, contentWorld: DevPickerScript.world)
        } catch {
            // The script's own errors say what was wrong with the target; pass them on as they are.
            let info = (error as NSError).userInfo
            if let message = info["WKJavaScriptExceptionMessage"] as? String {
                throw AgentInputError.page(message.replacingOccurrences(of: "Error: ", with: ""))
            }
            throw error
        }
    }

    /// Clicks the element matching `spec` and reports where the event landed.
    public func agentClick(_ spec: [String: String], force: Bool) async throws -> String {
        guard !spec.isEmpty else { throw AgentInputError.page("Pass ref, selector or text.") }
        guard let webView else { throw AgentInputError.noPage }
        let contentController = webView.configuration.userContentController
        let world = DevPickerScript.world
        let receipt = AgentClickReceipt()
        let handler = force ? "" : "agentClick\(UUID().uuidString)"
        if !force { contentController.add(receipt, contentWorld: world, name: handler) }
        defer {
            if !force { contentController.removeScriptMessageHandler(forName: handler, contentWorld: world) }
        }

        guard let spot = try await agentInputScript("return __nookAgent.locate(spec, handler)",
                                              arguments: ["spec": spec, "handler": handler]) as? [String: Any],
              let element = spot["element"] as? String, let ref = spot["ref"] as? String else {
            throw AgentInputError.page("Could not find the element.")
        }
        try Task.checkCancellation()
        if force {
            _ = try await agentInputScript("__nookAgent.scriptClick(ref)", arguments: ["ref": ref])
            return "Clicked \(element) from script (force)."
        }
        if spot["disabled"] as? Bool == true {
            throw AgentInputError.page("\(element) is disabled.")
        }
        if spot["hidden"] as? Bool == true {
            throw AgentInputError.page("\(element) is hidden. Pass force: true to click it from script.")
        }
        if let cover = spot["covered"] as? String {
            if let recovery = spot["recoveryRef"] as? String {
                throw AgentInputError.page("\(element) is aria-hidden and covered by \(cover) at its centre. Retry with ref: \(recovery) to click the visible control with the same name. Use force: true only to click the hidden control from script.")
            }
            throw AgentInputError.page("\(element) is covered by \(cover) at its centre. Clear the obstruction or pass force: true to click it from script.")
        }
        if spot["outside"] as? Bool == true {
            throw AgentInputError.page("The centre of \(element) is outside the viewport after scrolling.")
        }
        if let menu = spot["menu"] as? String {
            let options = (spot["options"] as? [String] ?? []).joined(separator: ", ")
            return "Focused \(menu) without clicking: its menu is a native one agents cannot use. Choose an option with fill. Options: \(options)"
        }

        try agentClick(at: CGPoint(x: spot["x"] as? Double ?? 0, y: spot["y"] as? Double ?? 0),
                       cssWidth: spot["width"] as? Double ?? 0)
        // The isolated world sends the result during capture, before a page handler can navigate.
        let deadline = ContinuousClock.now + .milliseconds(500)
        while receipt.target == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        switch receipt.target {
        case .expected:
            return "Clicked \(element)."
        case .unexpected(let target):
            throw AgentInputError.page("The mouse click meant for \(element) landed on \(target). Take a new snapshot.")
        case nil:
            if receipt.sawUntrustedClick { return "Clicked \(element) (the page saw an untrusted click)." }
            throw AgentInputError.page("The page did not report a mouse click on \(element). Take a new snapshot or pass force: true to click it from script.")
        }
    }

    /// A left click at `point`, in CSS pixels of the viewport, sent straight to the page's view.
    /// `cssWidth` is the viewport's width in CSS pixels, which scales the point for zoom.
    public func agentClick(at point: CGPoint, cssWidth: Double) throws {
        try requireAgentControl()
        guard let view = webView, let window = view.window, cssWidth > 0 else { throw AgentInputError.noPage }
        let scale = view.bounds.width / cssWidth
        let local = CGPoint(x: point.x * scale, y: view.isFlipped ? point.y * scale : view.bounds.height - point.y * scale)
        let location = view.convert(local, to: nil)
        // Clicking a view does not make it first responder; keep it so if WebKit tries.
        let responder = window.firstResponder
        defer { if window.firstResponder !== responder { window.makeFirstResponder(responder) } }
        let handlers: [(NSEvent.EventType, Selector)] = [
            (.mouseMoved, #selector(NSResponder.mouseMoved(with:))),
            (.leftMouseDown, #selector(NSResponder.mouseDown(with:))),
            (.leftMouseUp, #selector(NSResponder.mouseUp(with:))),
        ]
        for (type, handler) in handlers {
            guard let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: type == .mouseMoved ? 0 : 1, pressure: type == .leftMouseDown ? 1 : 0)
            else { continue }
            Self.sendToWebKit(event, handler, of: view)
        }
    }

    /// Hands `event` to WebKit's own handler, past any override in the view's subclass. The app's
    /// overrides are for the person's mouse: they take the window's keyboard focus (ending
    /// whatever the person is typing), activate the tab and may wait on the person's next mouse
    /// event to drag the window. An agent's click must do none of that.
    private static func sendToWebKit(_ event: NSEvent, _ handler: Selector, of view: WKWebView) {
        typealias Handler = @convention(c) (AnyObject, Selector, NSEvent) -> Void
        guard let method = class_getInstanceMethod(WKWebView.self, handler) else { return }
        unsafeBitCast(method_getImplementation(method), to: Handler.self)(view, handler, event)
    }

    /// Types `text` at the page's focused element, as the keyboard's text input would.
    public func agentInsertText(_ text: String) throws {
        try requireAgentControl()
        guard let view = webView else { throw AgentInputError.noPage }
        view.insertText(text)
    }

    /// Runs an editing command such as `insertNewline:` or `deleteBackward:` on the focused element.
    public func agentEditCommand(_ selector: String) throws {
        try requireAgentControl()
        guard let view = webView else { throw AgentInputError.noPage }
        view.doCommand(by: NSSelectorFromString(selector))
    }
}

extension WKWebView {
    /// Whether the view may take its window's keyboard focus when its page focuses something.
    /// WebKit makes the view first responder itself then, a moment after the page asked and
    /// whatever `acceptsFirstResponder` says, so a field an agent fills, or one a page focuses
    /// as it loads, would take the typing of the person whose window hides the page. A WebKit
    /// without the switch is left as it is.
    public func setPageMayTakeKeyboardFocus(_ may: Bool) {
        let selector = NSSelectorFromString("_setShouldSuppressFirstResponderChanges:")
        guard responds(to: selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method(for: selector), to: Setter.self)(self, selector, !may)
    }
}

@MainActor
private final class AgentClickReceipt: NSObject, WKScriptMessageHandler {
    enum Target { case expected, unexpected(String) }
    var target: Target?
    var sawUntrustedClick = false

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard target == nil, message.frameInfo.isMainFrame, let result = message.body as? [String: Any] else { return }
        if let unexpected = result["unexpected"] as? String {
            target = .unexpected(unexpected)
        } else if result["trusted"] as? Bool == true {
            target = .expected
        } else {
            sawUntrustedClick = true
        }
    }
}

public enum AgentInputError: LocalizedError {
    case noPage
    case page(String)
    public var errorDescription: String? {
        switch self {
        case .noPage: return "The tab has no page in a window"
        case .page(let message): return message
        }
    }
}

enum AgentInputScript {
    static let source = """
    (() => {
      if (window.__nookAgent) return;
      const P = window.__nookDevPicker;
      const CLICKABLE = 'a, button, input[type="submit"], input[type="button"], input[type="checkbox"], input[type="radio"], [role="button"], [role="link"], [role="tab"], [role="menuitem"], [role="checkbox"], [onclick], summary, label';
      function visible(el) {
        for (let node = el; node; node = P.parentFrame(node.ownerDocument)) {
          const r = node.getBoundingClientRect();
          if (!r.width || !r.height || node.ownerDocument.defaultView.getComputedStyle(node).visibility !== 'visible') return false;
        }
        return true;
      }
      function within(el, doc) {
        for (let owner = el.ownerDocument; owner; owner = P.parentFrame(owner)?.ownerDocument) {
          if (owner === doc) return true;
        }
        return false;
      }
      // A replaced button can leave its form intact. Show the current choices without
      // guessing which one replaced it or returning any of the form's field values.
      function formButtons(form, doc) {
        if (!form || !P.reachable(form) || !within(form, doc)) return '';
        const choices = [];
        for (const button of form.querySelectorAll('button')) {
          if (button.form !== form || button.matches(':disabled, [aria-disabled="true"]') ||
              button.closest('[hidden], [aria-hidden="true"], [inert]') || !visible(button)) continue;
          if (choices.length === 3) return '';
          choices.push(describe(button));
        }
        return choices.length ? ' Current buttons in the same form: ' + choices.join(', ') + '.' : '';
      }
      function unique(matches, kind) {
        const candidates = [...matches];
        if (candidates.length > 1) {
          throw new Error('Ambiguous ' + kind + '. Candidate refs: ' + candidates.slice(0, 8).map(P.ref).join(', '));
        }
        return candidates[0];
      }
      function inside(el, scope) {
        for (let node = el; node;) {
          if (node === scope) return true;
          node = composedParent(node) || P.parentFrame(node.ownerDocument);
        }
        return false;
      }
      function scopeFor(spec, doc) {
        if (!spec.within) return null;
        return find(/^e[0-9]+-[0-9]+-[0-9]+$/.test(spec.within)
          ? { ref: spec.within } : { selector: spec.within }, doc);
      }
      function find(spec, doc = document) {
        const scope = scopeFor(spec, doc);
        if (spec.ref) {
          const form = spec.clickable && P.formForRef(spec.ref);
          const el = P.resolve(spec.ref);
          if (!el || !within(el, doc) || (scope && !inside(el, scope))) {
            const choices = !scope && !el && form && formButtons(form, doc);
            throw new Error('The ref is stale or outside the requested scope.' + (choices || ' Take a new snapshot.'));
          }
          return el;
        }
        if (spec.selector) {
          const el = unique(P.matches(spec.selector, scope || doc), 'CSS selector');
          if (!el) throw new Error('No element matches the selector. ' + P.boundaryHelp);
          return el;
        }
        if (spec.label) {
          const query = spec.label.trim().toLowerCase();
          const exact = [], partial = [];
          for (const field of P.matches('input,textarea,select', scope || doc)) {
            if (!visible(field) || !(editable(field) || field.matches('select'))) continue;
            const names = [P.nameOf(field), field.placeholder, field.name].filter(Boolean)
              .map(s => s.trim().toLowerCase());
            if (names.includes(query)) exact.push(field);
            else if (names.some(s => s.includes(query))) partial.push(field);
          }
          const el = unique(exact.length ? exact : partial, 'field label');
          if (!el) throw new Error('No visible field matches the label.');
          return el;
        }
        if (spec.text) {
          const query = spec.text.trim().toLowerCase();
          if (!query) throw new Error('Pass non-empty target text.');
          const exact = [], partial = [];
          for (const el of P.matches(spec.clickable ? CLICKABLE : '*', scope || doc)) {
            if (!visible(el) || P.sensitive(el)) continue;
            const label = P.nameOf(el).toLowerCase();
            if (label === query) exact.push(el);
            else if (label.includes(query)) partial.push(el);
          }
          const el = unique(exact.length ? exact : partial, 'target text');
          if (!el) throw new Error('No visible element matches the text. ' + P.boundaryHelp);
          return el;
        }
        throw new Error('Pass ref, selector or text');
      }
      function describe(el) {
        const role = P.roleOf(el) || el.tagName.toLowerCase();
        const name = P.sensitive(el) || el.isContentEditable ? '' : P.nameOf(el).slice(0, 60);
        return role + (name ? ' "' + name + '"' : '') + ' [ref=' + P.ref(el) + ']';
      }

      // Where to click `spec`: its centre after scrolling it into view, and what covers it there.
      function composedParent(el) { return el.assignedSlot || el.parentElement || el.getRootNode().host; }
      function matchesClickTarget(el, hit) {
        for (let node = hit; node; node = composedParent(node)) {
          if (node === el || el.control === node || node.control === el) return true;
        }
        return false;
      }
      function hitAt(doc, x, y) {
        let hit = doc.elementFromPoint(x, y);
        while (hit?.shadowRoot) {
          const inner = hit.shadowRoot.elementFromPoint(x, y);
          if (!inner || inner === hit) break;
          hit = inner;
        }
        return hit;
      }
      function scrollTo(el) {
        el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
        for (let frame = P.parentFrame(el.ownerDocument); frame; frame = P.parentFrame(frame.ownerDocument)) {
          // WebKit normally propagates scrollIntoView into parent documents. Keep the inner
          // target's alignment when it is already visible, even in a viewport-sized frame.
          frame.scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: 'instant' });
        }
      }
      // Map viewport points through the iframe content box, including borders and scaling.
      function framePoint(frame, x, y) {
        const view = frame.ownerDocument.defaultView;
        for (let node = frame; node; node = composedParent(node)) {
          const style = view.getComputedStyle(node);
          const m = new DOMMatrix(style.transform === 'none' ? undefined : style.transform);
          const scale = (style.scale || 'none').split(' ');
          if (!m.is2D || m.b || m.c || m.a <= 0 || m.d <= 0 ||
              (style.rotate && style.rotate !== 'none') || style.perspective !== 'none' ||
              scale.some(part => parseFloat(part) <= 0)) {
            throw new Error('The frame has a transform that prevents a reliable mouse click. Use handoff or force: true for a scripted click.');
          }
        }
        const r = frame.getBoundingClientRect(), style = view.getComputedStyle(frame);
        return [
          r.left + (frame.clientLeft + (parseFloat(style.paddingLeft) || 0) + x) * r.width / frame.offsetWidth,
          r.top + (frame.clientTop + (parseFloat(style.paddingTop) || 0) + y) * r.height / frame.offsetHeight,
        ];
      }
      // Click events do not bubble across document boundaries. Listen in the target window
      // and in its ancestors so a late overlay is reported as a miss.
      function watchClick(el, handler, ref, scope) {
        const controller = new AbortController();
        const bridge = window.webkit.messageHandlers[handler];
        const receive = e => {
          const hit = e.composedPath()[0];
          if (hit?.nodeType !== 1) return;
          const intended = matchesClickTarget(el, hit);
          const matches = P.resolve(ref) === el && (!scope || inside(el, scope)) && intended;
          if (intended && !matches && e.isTrusted) {
            e.preventDefault();
            e.stopImmediatePropagation();
          }
          if (e.isTrusted) controller.abort();
          if (matches || e.isTrusted) {
            bridge?.postMessage(matches ? { trusted: e.isTrusted } : { unexpected: describe(hit) });
          }
        };
        for (let doc = el.ownerDocument; doc; doc = P.parentFrame(doc)?.ownerDocument) {
          doc.defaultView.addEventListener('click', receive, { capture: true, signal: controller.signal });
        }
        setTimeout(() => controller.abort(), 2000);
      }
      function locate(spec, handler) {
        const el = spec.choiceText != null ? P.resolve(choiceTarget(spec, spec.choiceText, spec.choiceRef)) :
          find(Object.assign({ clickable: true }, spec));
        const scope = scopeFor(spec, document);
        const control = el.closest('label')?.control;
        if (scope && control && !inside(control, scope)) throw new Error('The label control is outside the requested scope.');
        const out = { element: describe(el), ref: P.ref(el), width: window.innerWidth };
        if (P.frameElement(el)) {
          throw new Error('Target a control inside the frame instead of its outer element. ' + P.boundaryHelp);
        }
        if (!handler) return out;
        if (!visible(el)) { out.hidden = true; return out; }
        if (el.matches(':disabled, [aria-disabled="true"]') || el.control?.matches(':disabled')) {
          out.disabled = true;
          return out;
        }
        scrollTo(el);
        if (P.resolve(out.ref) !== el || (scope && !inside(el, scope)) || (spec.choiceText != null && choiceTarget(spec, '', out.ref) !== out.ref)) {
          throw new Error('The target changed after scrolling. Take a new snapshot.');
        }
        const r = el.getBoundingClientRect();
        let x = r.left + r.width / 2, y = r.top + r.height / 2;
        let doc = el.ownerDocument, expected = el;
        const hit = hitAt(doc, x, y);
        for (;;) {
          const actual = hitAt(doc, x, y);
          if (!actual) { out.outside = true; return out; }
          if (expected === el ? !matchesClickTarget(el, actual) : actual !== expected) {
            const control = actual.closest(CLICKABLE);
            const name = P.nameOf(el);
            if (el.closest('[aria-hidden="true"]') && name && control && visible(control) &&
                !control.closest('[aria-hidden="true"]') && P.nameOf(control) === name) {
              out.covered = describe(control);
              out.recoveryRef = P.ref(control);
            } else {
              out.covered = describe(actual);
            }
            return out;
          }
          const frame = P.parentFrame(doc);
          if (!frame) break;
          [x, y] = framePoint(frame, x, y);
          doc = frame.ownerDocument;
          expected = frame;
        }
        const select = hit.closest('select') || (el.control?.matches('select') ? el.control : null);
        if (select && !select.multiple && select.size <= 1) {
          select.focus();
          out.menu = describe(select);
          out.options = [...select.options].map(o => o.text.trim()).filter(Boolean).slice(0, 100);
          return out;
        }
        out.x = x;
        out.y = y;
        watchClick(el, handler, out.ref, scope);
        return out;
      }
      function scriptClick(ref) {
        const el = P.resolve(ref);
        if (!el) throw new Error('The element left the page');
        if (el.matches(':disabled, [aria-disabled="true"]') || el.control?.matches(':disabled')) throw new Error(describe(el) + ' is disabled.');
        if (typeof el.click !== 'function') throw new Error(describe(el) + ' cannot be clicked from script.');
        el.click();
      }

      // Focuses `spec` for typing; its contents selected unless `append`.
      function activeTarget() {
        let target = document.activeElement || document.body;
        while (target) {
          const next = target.shadowRoot?.activeElement;
          if (next) { target = next; continue; }
          if (!P.frameElement(target)) return target;
          const doc = P.frameDocument(target);
          if (!doc) throw new Error('Focus is inside an inaccessible frame. ' + P.boundaryHelp);
          target = doc.activeElement || doc.body;
        }
        return document.documentElement;
      }
      function selectContents(el, append) {
        const doc = el.ownerDocument, range = doc.createRange();
        range.selectNodeContents(el);
        if (append) range.collapse(false);
        const selection = doc.getSelection();
        selection.removeAllRanges();
        selection.addRange(range);
      }
      let fill = null;
      function focusField(spec, append, value = '', sequenceID = null) {
        fill?.observed.controller.abort();
        fill = null;
        const el = find(spec);
        if (sequenceID) window.__nookSequence.requireLocal(el, 'fill', sequenceID);
        if (!visible(el)) throw new Error('The field is hidden.');
        const ref = P.ref(el);
        if (!sequenceID) scrollTo(el);
        if (P.resolve(ref) !== el) throw new Error('The field changed. Take a new snapshot.');
        if (!editable(el) && !el.matches('select')) throw new Error('The target is not a text field or select.');
        if (el.matches(':disabled, [aria-disabled="true"]') || el.readOnly) throw new Error('The field is disabled or read-only.');
        const info = { element: describe(el), ref, select: el.tagName === 'SELECT' };
        if (info.select) return info;
        if (!sequenceID) el.focus();
        if (P.resolve(ref) !== el) throw new Error('The field changed on focus.');
        const before = valueOf(el);
        const observed = { attempted: false, controller: new AbortController() };
        const pending = { el, before, expected: (append ? before : '') + value, observed };
        fill = pending;
        if (!sequenceID) {
          for (const type of ['beforeinput', 'input']) {
            el.addEventListener(type, () => { observed.attempted = true; }, { once: true, signal: observed.controller.signal });
          }
        }
        if (sequenceID) return info;
        if (el.isContentEditable) {
          selectContents(el, append);
        } else if (append) {
          try { el.setSelectionRange(el.value.length, el.value.length); } catch (_) {}
        } else {
          el.select?.();
        }
        return { element: describe(el), ref: P.ref(el), focused: isFocused(el) };
      }
      function valueOf(el) { return el.isContentEditable ? el.innerText : el.value; }
      const settle = () => new Promise(resolve => setTimeout(resolve, 0));
      function retains(el, actual, expected) {
        if (actual === expected) return true;
        if (P.sensitive(el)) return false;
        const type = el.getAttribute('type');
        if (type === 'number' && actual.trim() && expected.trim()) {
          return Number.isFinite(Number(expected)) && Number(actual) === Number(expected);
        }
        if (type === 'tel') {
          const digits = value => value.replace(/[ ().-]/g, '');
          return /^[+0-9]+$/.test(digits(expected)) && digits(actual) === digits(expected);
        }
        return false;
      }
      async function finishFill(ref, sequenceID = null) {
        const pending = fill;
        fill = null;
        await settle();
        pending?.observed.controller.abort();
        const el = P.resolve(ref);
        if (!el || el !== pending?.el) throw new Error('The field changed before verification.');
        if (sequenceID) window.__nookSequence.requireLocal(el, 'fill', sequenceID);
        const actual = valueOf(el);
        if (retains(el, actual, pending.expected)) return true;
        if (pending.observed.attempted || actual !== pending.before) throw new Error('The field did not retain the requested edit.');
        if (el.matches(':disabled, [aria-disabled="true"]') || el.readOnly) throw new Error('The field became disabled or read-only.');
        const doc = el.ownerDocument;
        if (el.isContentEditable) {
          if (!isFocused(el)) throw new Error('The editable field lost focus.');
          selectContents(el, false);
          doc.execCommand(pending.expected ? 'insertText' : 'delete', false, pending.expected);
        } else {
          const { HTMLTextAreaElement, HTMLInputElement, Event } = doc.defaultView;
          const proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
          Object.getOwnPropertyDescriptor(proto, 'value').set.call(el, pending.expected);
          el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
          if (P.resolve(ref) !== el) throw new Error('The field changed during input.');
          el.dispatchEvent(new Event('change', { bubbles: true }));
        }
        await settle();
        if (P.resolve(ref) !== el || !retains(el, valueOf(el), pending.expected)) {
          throw new Error('The field did not retain the requested edit.');
        }
        return false;
      }
      async function selectOption(ref, value, sequenceID = null) {
        const el = P.resolve(ref);
        if (sequenceID && el) window.__nookSequence.requireLocal(el, 'fill', sequenceID);
        if (!el?.matches('select')) throw new Error('The select changed. Take a new snapshot.');
        const option = unique([...el.options].filter(o => o.value === value || o.label.trim() === value || o.text.trim() === value), 'select option');
        if (!option) throw new Error('No matching option.');
        if (option.matches(':disabled, [aria-disabled="true"]') || el.matches(':disabled, [aria-disabled="true"]')) {
          throw new Error('The select or option is disabled.');
        }
        const optionRef = P.ref(option);
        const { Event } = el.ownerDocument.defaultView;
        el.selectedIndex = option.index;
        el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
        if (P.resolve(ref) !== el) throw new Error('The select changed during input.');
        el.dispatchEvent(new Event('change', { bubbles: true }));
        await settle();
        if (P.resolve(ref) !== el || P.resolve(optionRef) !== option || el.selectedOptions[0] !== option || el.selectedOptions.length !== 1) {
          throw new Error('The select did not retain the requested option.');
        }
        return true;
      }

      function choiceTarget(spec, text, optionRef) {
        const widget = find(spec);
        if (!widget.matches('[role="combobox"], [role="listbox"]') || !visible(widget) ||
            widget.matches(':disabled, [aria-disabled="true"], [aria-expanded="false"]')) {
          throw new Error('Target an enabled, open combobox or visible listbox.');
        }
        const root = widget.getRootNode();
        const ids = [widget.getAttribute('aria-controls'), widget.getAttribute('aria-owns')]
          .filter(Boolean).join(' ').trim().split(/\\s+/).filter(Boolean);
        const lists = widget.matches('[role="listbox"]') ? [widget] :
          [...new Set([...ids.map(id => root.getElementById(id)), ...P.matches('[role="listbox"]', widget)])]
            .filter(el => el?.matches('[role="listbox"]') && visible(el));
        const options = [...new Set(lists.flatMap(list => [...P.matches('[role="option"]', list)]))]
          .filter(el => visible(el) && !el.closest('[aria-hidden="true"], [inert]'));
        const candidate = optionRef ? P.resolve(optionRef) :
          unique(options.filter(el => P.nameOf(el) === text.trim()), 'listbox option');
        if (!candidate || !options.includes(candidate)) throw new Error('No matching option in the target listbox.');
        if (candidate.closest(':disabled, [aria-disabled="true"]')) throw new Error('The listbox option is disabled.');
        return P.ref(candidate);
      }

      // uploadFile: the file input `spec` names, itself or through its label, watched for the
      // change its files cause. Uploaders often empty or replace the input in that handler, so
      // the files are read as the event passes.
      const listed = input => [...input.files].map(f => ({ name: f.name, size: f.size, type: f.type }));
      let upload = null;
      function fileInput(spec, frameSelector) {
        upload = null;
        const frame = frameSelector ? unique(P.matches(frameSelector), 'frame selector') : null;
        if (frameSelector && (!frame || !P.frameElement(frame))) throw new Error('No iframe matches ' + frameSelector + '. ' + P.boundaryHelp);
        const doc = frame ? P.frameDocument(frame) : document;
        if (!doc) throw new Error('The iframe is not accessible from this page. Pick a same-origin iframe or use handoff.');
        const el = find(spec, doc);
        const isFile = e => e?.matches('input[type=file]');
        // The input, its label (or text inside the label), or an element around exactly one input.
        let label = el;
        while (label && !label.matches('label')) label = composedParent(label);
        function* containedFiles(node) {
          for (const child of P.composedChildren(node)) {
            if (child.nodeType !== 1) continue;
            if (isFile(child)) yield child;
            else yield* containedFiles(child);
          }
        }
        const labelled = label?.control;
        const inside = containedFiles(el);
        const first = isFile(el) || isFile(labelled) ? null : inside.next().value;
        const input = isFile(el) ? el : isFile(labelled) ? labelled : first && inside.next().done ? first : null;
        if (!input) return { element: describe(el) };
        const scope = scopeFor(spec, doc);
        if (scope && !inside(input, scope)) throw new Error('The file input is outside the requested scope.');
        if (input.matches(':disabled')) throw new Error(describe(input) + ' is disabled.');
        const watch = upload = { input, changed: false, files: [], before: JSON.stringify(listed(input)) };
        input.addEventListener('change', () => { watch.changed = true; watch.files = listed(input); }, { capture: true, once: true });
        return { element: describe(input), ref: P.ref(input), multiple: input.multiple };
      }
      function uploadTarget(ref) {
        const el = P.resolve(ref);
        if (el && el === upload?.input) return el;
        throw new Error('The file input left the page.');
      }
      function clickFileInput(ref) {
        uploadTarget(ref);
        scriptClick(ref);
      }
      function attachedFiles() {
        if (!upload) return null;
        if (!upload.changed && !P.reachable(upload.input)) return { stale: true };
        const files = upload.changed ? upload.files : listed(upload.input);
        // Picking the files an input already holds changes nothing, so WebKit sends no event.
        return { changed: upload.changed, files, same: !upload.changed && JSON.stringify(files) === upload.before };
      }
      // When the input opened no chooser: set its files as a drop does, with the events a pick fires.
      function setFiles(ref, files) {
        const el = uploadTarget(ref);
        const { DataTransfer, File, HTMLInputElement, Event } = el.ownerDocument.defaultView;
        const data = new DataTransfer();
        for (const f of files) {
          const bytes = Uint8Array.from(atob(f.base64), c => c.charCodeAt(0));
          data.items.add(new File([bytes], f.name, { type: f.type, lastModified: f.modified }));
        }
        Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'files').set.call(el, data.files);
        el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
        el.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
      }

      // Keys: the page gets keydown, keypress and keyup events; when it does not prevent the
      // keydown, Nook performs what the key does. Native work comes back as { command } or { text }.
      const CODES = { Enter: 13, Tab: 9, Escape: 27, Backspace: 8, Delete: 46, ' ': 32, ArrowLeft: 37, ArrowUp: 38,
        ArrowRight: 39, ArrowDown: 40, Home: 36, End: 35, PageUp: 33, PageDown: 34 };
      const EDIT = { Backspace: 'deleteBackward:', Delete: 'deleteForward:', ArrowLeft: 'moveLeft:', ArrowRight: 'moveRight:',
        ArrowUp: 'moveUp:', ArrowDown: 'moveDown:', Home: 'moveToBeginningOfLine:', End: 'moveToEndOfLine:' };
      const SCROLL = { ArrowDown: [0, 40], ArrowUp: [0, -40], ArrowRight: [40, 0], ArrowLeft: [-40, 0], PageDown: [0, 0.9],
        PageUp: [0, -0.9], ' ': [0, 0.9], Home: [0, -1e9], End: [0, 1e9] };
      function keyEvent(type, target, key, mods) {
        const code = CODES[key] || (key.length === 1 ? key.toUpperCase().charCodeAt(0) : 0);
        const e = new target.ownerDocument.defaultView.KeyboardEvent(type, { key, code: key.length === 1 ? (/[a-z]/i.test(key) ? 'Key' + key.toUpperCase() : '') : key,
          keyCode: code, which: code, charCode: type === 'keypress' ? key.charCodeAt(0) : 0,
          shiftKey: mods.shift, ctrlKey: mods.control, altKey: mods.alt, metaKey: mods.meta, bubbles: true, cancelable: true, composed: true });
        return target.dispatchEvent(e);
      }
      function tabbables() {
        const all = [];
        const selector = 'a[href], button, input, select, textarea, [tabindex], [contenteditable=""], [contenteditable="true"]';
        function walk(el) {
          if (el.nodeType !== 1) return;
          if (P.frameElement(el)) {
            const body = P.frameDocument(el)?.body;
            if (body && visible(el)) walk(body);
            return;
          }
          if (el.matches(selector) && el.tabIndex >= 0 && !el.matches(':disabled') && visible(el)) all.push(el);
          for (const child of P.composedChildren(el)) walk(child);
        }
        walk(document.body || document.documentElement);
        return all;
      }
      function editable(el) {
        return el && (el.isContentEditable || el.tagName === 'TEXTAREA' ||
          (el.tagName === 'INPUT' && !['checkbox', 'radio', 'submit', 'button', 'reset', 'file', 'image', 'range', 'color'].includes(el.type)));
      }
      function keyDown(spec, key, mods) {
        const named = spec.ref || spec.selector || spec.text ? find(spec) : null;
        const ref = named && P.ref(named);
        if (named) {
          if (P.frameElement(named)) throw new Error('Target a control inside the frame. ' + P.boundaryHelp);
          scrollTo(named);
          if (!P.reachable(named)) throw new Error('The element left the page. Take a new snapshot.');
          named.focus();
        }
        const target = named || activeTarget();
        const scope = scopeFor(spec, document);
        if ((named && (P.resolve(ref) !== named || !isFocused(named))) || (scope && !inside(target, scope))) {
          throw new Error('The key target changed, could not be focused, or is outside the requested scope.');
        }
        if (target.matches(':disabled, [aria-disabled="true"]')) throw new Error('The key target is disabled.');
        const view = target.ownerDocument.defaultView;
        const proceed = keyEvent('keydown', target, key, mods);
        const printable = key.length === 1 && !mods.meta && !mods.control;
        if (proceed && (printable || key === 'Enter')) keyEvent('keypress', target, printable ? key : '\\r', mods);
        if (named && P.resolve(ref) !== named) throw new Error('The key target changed during dispatch.');
        const out = { target: describe(target), prevented: !proceed };
        if (!proceed) return out;
        const tag = target.tagName;
        if (mods.meta || mods.control) {
          if (key.toLowerCase() === 'a' && isFocused(target)) out.command = 'selectAll:';
          return out;
        }
        if (printable) {
          if (key === ' ' && (tag === 'BUTTON' || (tag === 'INPUT' && ['checkbox', 'radio', 'button', 'submit'].includes(target.type)))) target.click();
          else if (editable(target) && isFocused(target)) out.text = key;
          else if (key === ' ') view.scrollBy(0, (mods.shift ? -1 : 1) * view.innerHeight * 0.9);
          return out;
        }
        if (key === 'Enter') {
          if (tag === 'TEXTAREA' || target.isContentEditable) {
            if (isFocused(target)) out.command = 'insertNewline:';
          }
          else if (tag === 'INPUT' && target.form && editable(target)) target.form.requestSubmit();
          else if (tag === 'A' || tag === 'BUTTON' || tag === 'SUMMARY' || (tag === 'INPUT' && ['submit', 'button', 'checkbox', 'radio'].includes(target.type))) target.click();
          return out;
        }
        if (key === 'Tab') {
          const all = tabbables();
          const at = all.indexOf(target);
          const next = all[(at + (mods.shift ? -1 : 1) + all.length + (at < 0 && mods.shift ? 1 : 0)) % all.length];
          if (next) { next.focus(); out.focused = describe(next); }
          return out;
        }
        if (editable(target) && EDIT[key]) { if (isFocused(target)) out.command = EDIT[key]; return out; }
        const scroll = SCROLL[key];
        if (scroll) {
          const [dx, dy] = scroll;
          view.scrollBy(Math.abs(dx) < 1 ? dx * view.innerWidth : dx, Math.abs(dy) < 1 ? dy * view.innerHeight : dy);
        }
        return out;
      }
      function keyUp(key, mods) { keyEvent('keyup', activeTarget(), key, mods); }

      function isFocused(el) {
        const root = el.getRootNode();
        if (root.activeElement !== el) return false;
        const outer = root.host || P.parentFrame(root);
        return !outer || isFocused(outer);
      }

      // What expect checks on the first element matching `spec` (the body when it names none).
      function probe(spec) {
        let all;
        if (spec.ref) { const el = P.resolve(spec.ref); all = el ? [el] : []; }
        else if (spec.selector) all = [...P.matches(spec.selector)];
        else all = document.body ? [document.body] : [];
        const el = all[0];
        if (!el) return { count: 0, visible: false, boundaryHelp: P.boundaryHelp };
        const sensitive = P.sensitive(el);
        const value = valueOf(el);
        return {
          count: all.length,
          element: describe(el),
          visible: visible(el),
          enabled: !el.matches(':disabled') && el.getAttribute('aria-disabled') !== 'true',
          checked: el.checked === true || el.getAttribute('aria-checked') === 'true',
          focused: isFocused(el),
          text: sensitive ? null : (el.innerText || el.textContent || '').replace(/\\s+/g, ' ').trim().slice(0, 5000),
          sensitive, filled: typeof value === 'string' && value.length > 0,
          value: !sensitive && typeof value === 'string' ? value : null,
        };
      }

      window.__nookAgent = { find, describe, locate, scriptClick, focusField, finishFill, selectOption, choiceTarget,
        fileInput, clickFileInput, attachedFiles, setFiles, keyDown, keyUp, probe };
    })();
    """
}
