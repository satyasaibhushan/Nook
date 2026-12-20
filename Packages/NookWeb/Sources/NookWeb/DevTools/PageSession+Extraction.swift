// Licensed under GPL-3.0. See LICENSE.
import Foundation
import WebKit

extension PageSession {
    public func agentExtract(_ name: String, arguments: [String: Any]) async throws -> [String: Any] {
        try Task.checkCancellation()
        guard let webView else { throw AgentInputError.noPage }
        let navigation = loadingNavigationID
        let url = webView.url
        let token = UUID().uuidString
        let scrolling = arguments["scroll"] != nil
        var completed = false
        if scrolling {
            try beginAgentInput()
            cancelAgentScroll = { [weak webView] in
                webView?.callAsyncJavaScript("globalThis.__nookExtractions?.get(token)?.(true)",
                    arguments: ["token": token], in: nil, in: DevPickerScript.world, completionHandler: nil)
            }
        }
        defer {
            if scrolling {
                cancelAgentScroll = nil
                endAgentInput(succeeded: completed)
            }
        }
        let result = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await agentScript(AgentExtractionScript.source, arguments: [
                "request": arguments, "operation": name, "token": token,
            ]) as? [String: Any]
        } onCancel: {
            Task { @MainActor in
                _ = try? await webView.callAsyncJavaScript(
                    "globalThis.__nookExtractions?.get(token)?.()",
                    arguments: ["token": token], in: nil, contentWorld: DevPickerScript.world
                )
            }
        }
        try Task.checkCancellation()
        guard self.webView === webView, loadingNavigationID == navigation, webView.url == url else {
            throw AgentInputError.page("The page changed during extraction.")
        }
        guard let result else { throw AgentInputError.page("Extraction returned no result.") }
        if scrolling { try requireAgentControl() }
        completed = true
        return result
    }
}

enum AgentExtractionScript {
    static let source = #"""
    const picker = __nookDevPicker;
    const pageURL = location.href;
    const controlSelector = 'input:not([type=hidden]), select, textarea, [contenteditable]:not([contenteditable=false]), [role=textbox], [role=checkbox], [role=radio], [role=combobox], [role=switch]';
    const submitSelector = 'button, input[type=submit], input[type=image]';
    const matches = picker.matches;
    function query(selector, root) {
      try { return matches(selector, root).next().value; }
      catch (_) { throw new Error('Invalid CSS selector.'); }
    }
    const scope = request.ref ? picker.resolve(request.ref) :
      request.selector ? query(request.selector, document) : document;
    if (!scope) throw new Error('Extraction scope was not found.');
    const clean = text => text.replace(/\s+/g, ' ').trim().slice(0, 500);
    const parent = el => el.assignedSlot || el.parentElement || el.getRootNode().host ||
      picker.parentFrame(el.ownerDocument);
    function visible(el) {
      for (let node = el; node; node = parent(node)) {
        const style = node.ownerDocument.defaultView.getComputedStyle(node);
        if (node.hidden || node.inert || node.getAttribute('aria-hidden') === 'true' ||
            style.display === 'none' || style.visibility !== 'visible' ||
            style.contentVisibility === 'hidden') return false;
      }
      return true;
    }
    function sensitive(el) {
      const hint = [el.id, el.getAttribute('name'), el.getAttribute('aria-label'),
        ...Array.from(el.labels || [], label => label.textContent)].join(' ');
      return picker.sensitive(el) || el.type === 'file' ||
        /password|passcode|\botp\b|one[-_ ]time|secret|token|api[-_ ]?key|credit[-_ ]?card|\bcvv\b|\bcvc\b|\bssn\b/i.test(hint);
    }
    function privateText(el) {
      return sensitive(el) || (el.control && sensitive(el.control)) ||
        el.matches('input, select, textarea, [contenteditable], [role=textbox], script, style, template');
    }
    function safeText(el) {
      if (!el || !visible(el)) return '';
      let text = '';
      let visited = 0;
      function walk(node) {
        if (text.length >= 500 || ++visited > 2000) return;
        if (node.nodeType === 3) {
          text += node.data.slice(0, 500 - text.length);
          return;
        }
        if (node.nodeType !== 1 || privateText(node) || !visible(node)) return;
        for (const child of picker.composedChildren(node)) {
          walk(child);
          if (text.length >= 500 || visited > 2000) break;
        }
      }
      walk(el);
      return clean(text);
    }
    function label(el) {
      const root = el.getRootNode();
      const ids = (el.getAttribute('aria-labelledby') || '').trim().split(/\s+/);
      const labelled = ids.map(id => safeText(root.getElementById?.(id))).filter(Boolean);
      const labels = Array.from(el.labels || [], safeText).filter(Boolean);
      return clean(labelled.join(' ') || el.getAttribute('aria-label') ||
        labels.join(' ') || (el.localName === 'button' ? safeText(el) : '') ||
        el.getAttribute('title') || '');
    }
    const disabled = el => el.matches(':disabled') || el.getAttribute('aria-disabled') === 'true';
    function within(selector, root) {
      return root.matches?.(selector) ? root : query(selector, root);
    }
    function* controls(selector, root) {
      if (root.localName === 'form') {
        for (const el of root.elements) if (el.matches(selector)) yield el;
        return;
      }
      if (root.matches?.(selector)) yield root;
      yield* matches(selector, root);
    }
    function inspect(root) {
      const fields = [];
      let blocked = false;
      let unknown = false;
      let truncated = false;
      let scanned = 0;
      for (const el of controls(controlSelector, root)) {
        if (++scanned > 2000) { truncated = true; break; }
        if (el.matches(submitSelector + ', input[type=button], input[type=reset]')) continue;
        const inactive = disabled(el);
        const required = !!el.required || el.getAttribute('aria-required') === 'true';
        const missing = el.willValidate ? el.validity.valueMissing :
          (required && !inactive && !el.readOnly ? null : false);
        const invalid = !inactive && ((el.willValidate && !el.validity.valid) ||
          el.getAttribute('aria-invalid') === 'true');
        blocked ||= missing === true || invalid;
        unknown ||= missing === null;
        if (!visible(el)) continue;
        if (fields.length >= 100) { truncated = true; break; }
        const redacted = sensitive(el);
        const errors = invalid && !redacted ? ['valueMissing', 'typeMismatch', 'patternMismatch', 'tooLong',
          'tooShort', 'rangeUnderflow', 'rangeOverflow', 'stepMismatch', 'badInput', 'customError']
          .filter(flag => el.validity?.[flag]) : [];
        if (invalid && !redacted && el.getAttribute('aria-invalid') === 'true') errors.push('ariaInvalid');
        fields.push({errors, ref: picker.ref(el), label: redacted ? null : label(el),
          type: el.type || picker.roleOf(el) || el.localName, required, missing, invalid,
          disabled: inactive, redacted,
          options: el.localName === 'select' && !redacted ? Array.from(el.options).slice(0, 50)
            .map(option => ({label: clean(option.label),
              disabled: option.disabled || !!option.closest('optgroup:disabled')})) : null});
      }
      // Image inputs are excluded by HTMLFormElement.elements.
      const submitters = root.localName === 'form'
        ? picker.matches(submitSelector, root.getRootNode()) : controls(submitSelector, root);
      const submits = [];
      for (const el of submitters) {
        if (!['submit', 'image'].includes(el.type) ||
            (root.localName === 'form' && el.form !== root) || !visible(el)) continue;
        const inactive = disabled(el);
        const redacted = sensitive(el);
        const ready = inactive ? false : (el.formNoValidate || el.form?.noValidate ? true :
          blocked ? false : (unknown || truncated ? null : true));
        submits.push({ref: picker.ref(el), label: redacted ? null : label(el), disabled: inactive, ready});
        if (submits.length === 25) { truncated = true; break; }
      }
      return {ref: root.nodeType === 1 ? picker.ref(root) : null, fields, submits, truncated,
        ready: submits.some(submit => submit.ready === true) ? true :
          (truncated || submits.some(submit => submit.ready === null) ? null : false)};
    }
    if (operation === 'inspect_form') {
      const direct = scope.form || (scope.matches?.('form, [role=form]') ? scope : null);
      if (direct) return {forms: [inspect(direct)], truncated: false};
      const forms = [];
      for (const form of matches('form, [role=form]', scope)) {
        if (!visible(form)) continue;
        if (forms.length === 10) return {forms, truncated: true};
        forms.push(inspect(form));
      }
      return {forms: forms.length ? forms : [inspect(scope)], truncated: false};
    }

    function safeHref(el) {
      const link = el && within('a[href]', el);
      if (!link || privateText(link) || !visible(link)) return null;
      try {
        const url = new URL(link.getAttribute('href'), link.baseURI);
        if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) return null;
        url.search = '';
        url.hash = '';
        return url.href.length <= 1000 ? url.href : null;
      } catch (_) { return null; }
    }
    const rows = [];
    const seen = new Set();
    const scroll = request.scroll;
    const scroller = scroll ? (scroll.selector ? within(scroll.selector, scope) :
      scope.nodeType === 9 ? scope.scrollingElement : scope) : null;
    if (scroll && !scroller) throw new Error('Scroll container was not found.');
    const running = globalThis.__nookExtractions ??= new Map();
    if (running.size) throw new Error('An extraction is already scrolling this page.');
    let cancelled = false, handedOff = false;
    const checkPage = () => {
      if (cancelled || location.href !== pageURL ||
          (scope.nodeType === 1 && !picker.reachable(scope)) ||
          (scroller && !picker.reachable(scroller))) throw new Error('Extraction was interrupted.');
    };
    const top = scroller?.scrollTop;
    const left = scroller?.scrollLeft;
    let moved = false;
    let steps = 0;
    let reachedBottom = false;
    if (scroller) running.set(token, person => { cancelled = true; handedOff ||= !!person; });
    try {
      for (;;) {
        checkPage();
        let scanned = 0;
        for (const row of matches(request.rowSelector, scope)) {
          if (++scanned > 2000) return {rows, scrollSteps: steps, truncated: true};
          if (!visible(row) || privateText(row)) continue;
          const fields = Object.fromEntries(request.fields.map(field => {
            const el = within(field.selector, row);
            if (!el || privateText(el) || !visible(el)) return [field.name, null];
            const text = safeText(el) || null;
            return [field.name, field.href ? {text, href: safeHref(el)} : text];
          }));
          if (scroller) {
            const identity = request.keyField ? fields[request.keyField] : null;
            const key = JSON.stringify(identity ?? fields);
            if (seen.has(key)) continue;
            seen.add(key);
          }
          if (rows.length === request.limit) return {rows, scrollSteps: steps, truncated: true};
          rows.push(fields);
        }
        if (!scroller) return {rows, scrollSteps: steps, truncated: false};
        if (reachedBottom || steps === scroll.steps) return {rows, scrollSteps: steps, truncated: !reachedBottom};
        const before = scroller.scrollTop;
        scroller.scrollTo({top: before + Math.max(1, scroller.clientHeight * 0.8), left, behavior: 'instant'});
        moved ||= scroller.scrollTop !== before;
        steps++;
        await new Promise(resolve => setTimeout(resolve, scroll.waitMs));
        checkPage();
        // Scan once more at the bottom in case the scroll triggered an append.
        if (scroller.scrollTop === before && scroller.scrollHeight <= before + scroller.clientHeight + 1) {
          reachedBottom = true;
        }
      }
    } finally {
      running.delete(token);
      if (!handedOff && moved && picker.reachable(scroller)) scroller.scrollTo({top, left, behavior: 'instant'});
    }
    """#
}
