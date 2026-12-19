// Licensed under GPL-3.0. See LICENSE.

import WebKit

@MainActor
enum AgentObservationScript {
    static let world = WKContentWorld.world(name: "NookAgentObservation")
    static let handlerName = "nookAgentObservation"
    static let marker = "// Nook Agent Observation"

    static var userScript: WKUserScript {
        WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world)
    }

    // Send only bounded counters. No text, field values, identifiers or URL components cross
    // the bridge. Keep transitions within a batch, even when the final DOM matches its start.
    static let source = """
    \(marker)
    (() => {
      const handler = window.webkit?.messageHandlers?.\(handlerName);
      if (!handler || globalThis.__nookAgentObservation) return;
      globalThis.__nookAgentObservation = true;

      const limit = 128, interval = 100;
      const semanticAttributes = ['aria-busy', 'aria-live', 'role', 'hidden', 'aria-hidden'];
      const semanticOptions = {
        subtree: true, childList: true, characterData: true, attributeOldValue: true,
        attributeFilter: semanticAttributes
      };
      const stateOptions = {
        subtree: true, attributeFilter: ['disabled', 'aria-disabled', 'aria-checked',
          'aria-expanded', 'aria-selected', 'checked', 'open', 'class', 'style', 'inert']
      };
      let pending = Object.create(null), timer, last = -Infinity, roots = 0;
      const observed = new WeakSet();
      let timerIsSemantic = false;

      function bump(kind) {
        pending[kind] = Math.min(512, (pending[kind] || 0) + 1);
      }
      function flush() {
        clearTimeout(timer);
        timer = undefined;
        if (!Object.keys(pending).length) return;
        const batch = pending;
        pending = Object.create(null);
        last = performance.now();
        try { handler.postMessage(batch); } catch (_) {}
      }
      function schedule() {
        const semantic = Object.keys(pending).some(kind => kind !== 'domChanged');
        const delay = (semantic ? interval : 250) - (performance.now() - last);
        if (delay <= 0) flush();
        else if (timer === undefined || semantic && !timerIsSemantic) {
          clearTimeout(timer);
          timerIsSemantic = semantic;
          timer = setTimeout(flush, delay);
        }
      }
      function region(element, attribute, previous) {
        const get = name => name === attribute ? previous : element.getAttribute(name);
        if (get('hidden') !== null || get('aria-hidden') === 'true') return;
        const role = get('role')?.split(/\\s+/, 1)[0];
        const live = get('aria-live');
        if (role === 'alert' || live === 'assertive') return 'alert';
        if (role === 'status' || role === 'log' || live === 'polite') return 'status';
      }
      function containingRegion(node) {
        for (let depth = 0; node && depth < 12; depth++) {
          if (node.nodeType === 1) {
            if (node.hasAttribute('hidden') || node.getAttribute('aria-hidden') === 'true') return;
            const kind = region(node);
            if (kind) return kind;
          }
          node = node.parentNode || node.host;
        }
      }

      function collect(records) {
        if (!records.length) return;
        bump('domChanged');
        let budget = limit;
        const end = Math.min(records.length, limit);
        const updated = new Set();
        const nextValues = new Map();
        const after = new Map();
        // Reconstruct the next value from the following mutation when a property flipped
        // more than once in this microtask. The current DOM alone loses both edges.
        for (let i = end - 1; i >= 0; i--) {
          const record = records[i];
          const attr = record.attributeName;
          if (!semanticAttributes.includes(attr)) continue;
          const key = record.target;
          if (!nextValues.has(key)) nextValues.set(key, new Map());
          const values = nextValues.get(key);
          after.set(record, values.has(attr) ? values.get(attr) : key.getAttribute(attr));
          values.set(attr, record.oldValue);
        }
        function scan(nodes, adding) {
          // Bound the work across the entire delivery, even for a giant inserted subtree.
          const stack = [{ nodes, index: 0 }];
          while (stack.length && budget > 0) {
            const entry = stack[stack.length - 1];
            if (entry.index >= entry.nodes.length) { stack.pop(); continue; }
            const node = entry.nodes[entry.index++];
            budget--;
            if (node.nodeType !== 1) continue;
            const kind = region(node);
            if (kind) bump(kind + (adding ? 'Appeared' : 'Disappeared'));
            if (node.getAttribute('aria-busy') === 'true') bump(adding ? 'busyStarted' : 'busyEnded');
            if (node.children.length) stack.push({ nodes: node.children, index: 0 });
            const root = node.shadowRoot;
            if (root && (!adding || observeRoot(root))) stack.push({ nodes: root.children, index: 0 });
          }
        }
        for (let i = 0; i < end; i++) {
          const record = records[i], node = record.target, attr = record.attributeName;
          if (record.type === 'childList') {
            scan(record.addedNodes, true);
            scan(record.removedNodes, false);
          }
          if (after.has(record)) {
            const next = after.get(record), previous = record.oldValue;
            if (attr === 'aria-busy') {
              if ((previous === 'true') !== (next === 'true')) bump(next === 'true' ? 'busyStarted' : 'busyEnded');
            } else {
              const beforeKind = region(node, attr, previous), afterKind = region(node, attr, next);
              if (beforeKind && beforeKind !== afterKind) bump(beforeKind + 'Disappeared');
              if (afterKind && beforeKind !== afterKind) bump(afterKind + 'Appeared');
            }
          }
          if (record.type !== 'attributes') {
            const kind = containingRegion(node);
            if (kind) updated.add(kind);
          }
        }
        for (const kind of updated) bump(kind + 'Updated');
        schedule();
      }

      const observer = new MutationObserver(collect);
      const stateObserver = new MutationObserver(() => { bump('domChanged'); schedule(); });
      function observe(root) {
        observer.observe(root, semanticOptions);
        stateObserver.observe(root, stateOptions);
      }
      function observeRoot(root) {
        if (roots >= 32 || observed.has(root)) return false;
        observed.add(root);
        roots++;
        observe(root);
        return true;
      }
      observe(document);
      // Some controls change state without reflecting it to an attribute.
      for (const name of ['input', 'change', 'focusin', 'focusout']) {
        document.addEventListener(name, () => { bump('domChanged'); schedule(); }, true);
      }
      window.addEventListener('pagehide', () => {
        collect(observer.takeRecords());
        if (stateObserver.takeRecords().length) bump('domChanged');
        flush();
      }, true);
    })();
    """
}
