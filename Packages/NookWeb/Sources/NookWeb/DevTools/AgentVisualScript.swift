// Licensed under GPL-3.0. See LICENSE.

enum AgentVisualScript {
    static let source = #"""
    const visual = (() => {
      const picker = window.__nookDevPicker;
      function contains(el, hit) {
        for (let node = hit; node; node = node.assignedSlot || node.parentElement || node.getRootNode().host) {
          if (node === el) return true;
        }
        return false;
      }
      function target(ref) {
        const el = picker.resolve(ref);
        if (el?.nodeType !== 1 || el.ownerDocument !== document || picker.frameElement(el))
          throw new Error('Use a current element ref in the main document.');
        return el;
      }
      function bounds(el) {
        if (!picker.reachable(el) || getComputedStyle(el).visibility !== 'visible') return null;
        const rect = el.getBoundingClientRect();
        const left = Math.max(0, rect.left), top = Math.max(0, rect.top);
        const right = Math.min(innerWidth, rect.right), bottom = Math.min(innerHeight, rect.bottom);
        if (right <= left || bottom <= top) return null;
        let hit = document.elementFromPoint((left + right) / 2, (top + bottom) / 2);
        while (hit?.shadowRoot) {
          const inner = hit.shadowRoot.elementFromPoint((left + right) / 2, (top + bottom) / 2);
          if (!inner || inner === hit) break;
          hit = inner;
        }
        if (!contains(el, hit) || picker.frameElement(hit)) return null;
        return { x: left, y: top, width: right - left, height: bottom - top, hit };
      }
      function distinct(source, destination) {
        const from = target(source), to = target(destination);
        const a = bounds(from), b = bounds(to);
        if (!a || !b || contains(from, b.hit) || contains(to, a.hit))
          throw new Error('Drag endpoints must be visible and distinguishable by hit testing.');
      }
      function prepare(ref, event, handler, scroll) {
        const el = target(ref);
        if (scroll) el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
        const spot = bounds(el);
        if (!spot) throw new Error('The target is stale, covered, or outside the viewport.');
        if (event !== 'mousemove' &&
            (spot.hit.closest('select, input[type=file], [draggable=true], :disabled, [aria-disabled=true]') ||
             el.matches('select, input[type=file], :disabled, [aria-disabled=true]') || el.control?.matches('select, input[type=file], :disabled')))
          throw new Error('This control cannot receive the native gesture safely.');
        if (event === 'mousedown') {
          for (let node = spot.hit; node; node = node.assignedSlot || node.parentElement || node.getRootNode().host) {
            if (node.draggable) throw new Error('Use handoff for native drag-and-drop controls.');
            if (node === el) break;
          }
        }
        if (event) {
          window.__nookVisualWatches ??= new Map();
          const key = handler + event;
          window.__nookVisualWatches.get(key)?.abort();
          const watch = new AbortController();
          window.__nookVisualWatches.set(key, watch);
          const remove = () => {
            watch.abort();
            if (window.__nookVisualWatches.get(key) === watch) window.__nookVisualWatches.delete(key);
          };
          window.addEventListener(event, e => {
            if (!e.isTrusted) return;
            remove();
            window.webkit.messageHandlers[handler]?.postMessage({
              event, matches: (event !== 'mousemove' || e.buttons === 0) && picker.reachable(el) && contains(el, e.composedPath()[0]) &&
                Math.abs(e.clientX - (spot.x + spot.width / 2)) <= 2 &&
                Math.abs(e.clientY - (spot.y + spot.height / 2)) <= 2
            });
          }, { capture: true, signal: watch.signal });
          setTimeout(remove, 1000);
        }
        return { x: spot.x + spot.width / 2, y: spot.y + spot.height / 2, width: innerWidth, height: innerHeight };
      }
      function geometry(crop) {
        // A frame or a sensitive control can contribute pixels even when the target is elsewhere.
        for (const el of picker.matches('iframe, frame, input, textarea, [autocomplete]')) {
          if (picker.frameElement(el) || picker.sensitive(el))
            throw new Error('Visual capture is unavailable on pages with frames or sensitive fields.');
        }
        const labels = [];
        function add(el) {
          const spot = bounds(el);
          if (!spot) return false;
          const { hit, ...rect } = spot;
          labels.push({ ref: picker.ref(el), ...rect });
          return true;
        }
        if (crop) {
          if (!add(target(crop))) throw new Error('The crop target is covered or outside the viewport.');
        } else {
          for (const el of picker.matches('a[href], button, input, textarea, select, summary, [role], [tabindex], [contenteditable]')) {
            if (el.ownerDocument === document && !picker.frameElement(el) && picker.roleOf(el)) add(el);
            if (labels.length >= 40) break;
          }
        }
        return { width: innerWidth, height: innerHeight, labels };
      }
      return { distinct, prepare, geometry };
    })();
    """#
}
