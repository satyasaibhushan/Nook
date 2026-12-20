// Licensed under GPL-3.0. See LICENSE.
//
//  DevPickerScript.swift
//  Nook
//
//  The element picker. Isolated world, so the page cannot call it or forge a pick; dormant until
//  Swift calls start(). React and Vue expandos are invisible from here, so PageSession reads them
//  from the page world afterwards.
//

import WebKit

enum DevPickerScript {
    static let handlerName = "nookDevPicker"
    static let marker = "// Nook Dev Picker"
    static let world = WKContentWorld.world(name: "NookDevPicker")

    // The picker UI runs in the main frame. Agent queries traverse accessible DOM boundaries.
    static var userScript: WKUserScript {
        WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world)
    }

    /// Reads what only the page world sees on the picked element.
    static let hintsSource = """
    const el = document.querySelector(selector);
    if (!el) return null;
    const out = {};
    const fk = Object.keys(el).find(k => k.startsWith('__reactFiber$') || k.startsWith('__reactInternalInstance$'));
    if (fk) {
      const names = [];
      for (let f = el[fk]; f && names.length < 8; f = f.return) {
        const t = f.type;
        if (t && typeof t !== 'string') {
          const n = t.displayName || t.name || (t.render && (t.render.displayName || t.render.name));
          if (n && !names.includes(n)) names.push(n);
        }
        if (!out.source && f._debugSource) out.source = f._debugSource.fileName + ':' + f._debugSource.lineNumber;
      }
      if (names.length) out.react = names;
    }
    if (el.__vueParentComponent) {
      const names = [];
      for (let v = el.__vueParentComponent; v && names.length < 8; v = v.parent) {
        const t = v.type || {};
        const n = t.name || t.__name || (t.__file && t.__file.split('/').pop());
        if (n) names.push(n);
        if (!out.source && t.__file) out.source = t.__file;
      }
      if (names.length) out.vue = names;
    }
    if (!out.source && el.__svelte_meta && el.__svelte_meta.loc) {
      out.source = el.__svelte_meta.loc.file + ':' + (el.__svelte_meta.loc.line + 1);
    }
    return out;
    """

    static let source = """
    \(marker)
    (function () {
      if (window.__nookDevPicker) return;
      const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handlerName);
      let host = null, margin = null, box = null, label = null, current = null;

      const STYLE_ORDER = ['display', 'position', 'top', 'right', 'bottom', 'left', 'z-index', 'width', 'height',
        'min-width', 'max-width', 'min-height', 'max-height', 'margin-top', 'margin-right', 'margin-bottom', 'margin-left',
        'padding-top', 'padding-right', 'padding-bottom', 'padding-left', 'flex-direction', 'flex-wrap', 'flex-grow',
        'flex-shrink', 'flex-basis', 'justify-content', 'align-items', 'align-self', 'gap', 'grid-template-columns',
        'grid-template-rows', 'overflow-x', 'overflow-y', 'box-sizing', 'color', 'background-color', 'background-image',
        'font-family', 'font-size', 'font-weight', 'line-height', 'text-align', 'opacity', 'visibility', 'transform',
        'border-top-width', 'border-top-style', 'border-top-color', 'border-top-left-radius', 'box-shadow', 'cursor'];

      function unique(sel) { try { return document.querySelectorAll(sel).length === 1; } catch (_) { return false; } }

      function selectorFor(el) {
        if (el.id && unique('#' + CSS.escape(el.id))) return '#' + CSS.escape(el.id);
        const parts = [];
        for (let node = el; node && node.nodeType === 1 && node !== document.documentElement; node = node.parentElement) {
          const test = node.getAttribute('data-testid');
          if (test && unique('[data-testid="' + CSS.escape(test) + '"]')) {
            parts.unshift('[data-testid="' + CSS.escape(test) + '"]');
            break;
          }
          if (node !== el && node.id && unique('#' + CSS.escape(node.id))) { parts.unshift('#' + CSS.escape(node.id)); break; }
          let part = node.tagName.toLowerCase();
          // Readable class names first; hashed ones (css-1x2y3z, sc-abc123) change on every build.
          const classes = typeof node.className === 'string'
            ? node.className.trim().split(/\\s+/).filter(c => c && !/\\d{2}|^(css|sc|jsx)-/.test(c)).slice(0, 2) : [];
          if (classes.length) part += '.' + classes.map(c => CSS.escape(c)).join('.');
          const same = node.parentElement ? Array.from(node.parentElement.children).filter(c => c.matches(part)) : [];
          if (same.length > 1) part += ':nth-of-type(' + (Array.from(node.parentElement.children)
            .filter(c => c.tagName === node.tagName).indexOf(node) + 1) + ')';
          parts.unshift(part);
          if (unique(parts.join(' > '))) break;
        }
        return parts.join(' > ');
      }

      const IMPLICIT = { button: 'button', nav: 'navigation', main: 'main', header: 'banner', footer: 'contentinfo',
        aside: 'complementary', section: 'region', article: 'article', ul: 'list', ol: 'list', li: 'listitem', select: 'combobox', textarea: 'textbox',
        form: 'form', table: 'table', dialog: 'dialog', img: 'img', h1: 'heading', h2: 'heading', h3: 'heading',
        h4: 'heading', h5: 'heading', h6: 'heading', option: 'option', progress: 'progressbar' };
      function roleOf(el) {
        const explicit = el.getAttribute('role');
        if (explicit) return explicit.split(/\\s+/)[0];
        const tag = el.tagName.toLowerCase();
        if (tag === 'a') return el.hasAttribute('href') ? 'link' : '';
        if (tag === 'input') {
          const t = (el.getAttribute('type') || 'text').toLowerCase();
          return { checkbox: 'checkbox', radio: 'radio', range: 'slider', button: 'button', submit: 'button',
                   reset: 'button', search: 'searchbox' }[t] || 'textbox';
        }
        return IMPLICIT[tag] || '';
      }
      function sensitive(el) {
        return el.type === 'password' || /cc-|password|one-time-code/i.test(el.getAttribute('autocomplete') || '');
      }
      function nameOf(el) {
        const root = el.getRootNode();
        const by = el.getAttribute('aria-labelledby');
        const labelled = by && by.split(/\\s+/).map(id => root.getElementById?.(id)).filter(Boolean)
          .map(n => n.textContent).join(' ');
        const forLabel = (el.id && root.querySelector?.('label[for="' + CSS.escape(el.id) + '"]')) ||
          (el.matches('input, select, textarea') && el.closest('label'));
        const buttonValue = el.matches('input[type=submit], input[type=button], input[type=reset]') ? el.value : '';
        const name = el.getAttribute('aria-label') || labelled || el.getAttribute('alt') || el.getAttribute('title') ||
          (forLabel && forLabel.textContent) || buttonValue || el.getAttribute('placeholder') || el.textContent || '';
        return name.replace(/\\s+/g, ' ').trim().slice(0, 200);
      }

      function stylesOf(el) {
        const tag = el.tagName.toLowerCase();
        const holder = document.createElement('div');
        // Off screen rather than hidden: visibility and pointer-events would be inherited and show as diffs.
        holder.style.cssText = 'all: initial; position: fixed; left: -10000px; top: 0';
        const root = holder.attachShadow({ mode: 'closed' });
        // A custom element's constructor would run on createElement, so compare those against a div.
        const ref = document.createElement(tag.includes('-') ? 'div' : tag);
        root.appendChild(ref);
        document.documentElement.appendChild(holder);
        const mine = getComputedStyle(el), base = getComputedStyle(ref);
        const color = mine.getPropertyValue('color');
        const diffs = [];
        for (let i = 0; i < mine.length; i++) {
          const p = mine[i];
          if (p.startsWith('-webkit-') || p.startsWith('--') || p.includes('inline') || p.includes('block-') ||
              p.includes('-start-') || p.includes('-end-') || p.endsWith('-origin')) continue;
          const v = mine.getPropertyValue(p);
          if (v === base.getPropertyValue(p)) continue;
          // Colors that only follow currentColor say nothing color does not.
          if (p.endsWith('-color') && p !== 'background-color' && p !== 'border-top-color' && v === color) continue;
          // One border side stands for all four when they match.
          const side = p.match(/^border-(right|bottom|left)-(width|style|color)$/);
          if (side && v === mine.getPropertyValue('border-top-' + side[2])) continue;
          const corner = p.match(/^border-(top-right|bottom-right|bottom-left)-radius$/);
          if (corner && v === mine.getPropertyValue('border-top-left-radius')) continue;
          diffs.push([p, v]);
        }
        holder.remove();
        const rank = p => { const i = STYLE_ORDER.indexOf(p); return i < 0 ? STYLE_ORDER.length : i; };
        diffs.sort((a, b) => rank(a[0]) - rank(b[0]));
        return diffs.slice(0, 40);
      }

      function sourceOf(el) {
        for (let n = el; n && n.nodeType === 1; n = n.parentElement) {
          const path = n.getAttribute('data-inspector-relative-path');
          if (path) return path + (n.getAttribute('data-inspector-line') ? ':' + n.getAttribute('data-inspector-line') : '');
          const src = n.getAttribute('data-source') || n.getAttribute('data-source-loc');
          if (src) return src;
        }
        return '';
      }

      function bundle(el) {
        const r = el.getBoundingClientRect();
        let html = el.outerHTML;
        if (html.length > 2048) html = html.slice(0, 2048) + '\\n<!-- cut at 2 KB -->';
        return { url: location.href, selector: selectorFor(el), tag: el.tagName.toLowerCase(), role: roleOf(el),
                 name: nameOf(el), rect: { x: r.left, y: r.top, w: r.width, h: r.height }, html,
                 styles: stylesOf(el), source: sourceOf(el) };
      }

      function place(el) {
        const r = el.getBoundingClientRect();
        const cs = getComputedStyle(el);
        const mt = parseFloat(cs.marginTop) || 0, mr = parseFloat(cs.marginRight) || 0;
        const mb = parseFloat(cs.marginBottom) || 0, ml = parseFloat(cs.marginLeft) || 0;
        Object.assign(margin.style, { left: (r.left - ml) + 'px', top: (r.top - mt) + 'px',
          width: (r.width + ml + mr) + 'px', height: (r.height + mt + mb) + 'px' });
        Object.assign(box.style, { left: r.left + 'px', top: r.top + 'px', width: r.width + 'px', height: r.height + 'px' });
        let text = el.tagName.toLowerCase();
        if (el.id) text += '#' + el.id;
        else if (typeof el.className === 'string' && el.className.trim()) text += '.' + el.className.trim().split(/\\s+/).slice(0, 2).join('.');
        label.textContent = text + '  ' + Math.round(r.width) + '×' + Math.round(r.height);
        label.style.left = Math.max(0, r.left) + 'px';
        label.style.top = (r.top > 24 ? r.top - 22 : r.bottom + 4) + 'px';
      }

      function move(ev) {
        const el = document.elementFromPoint(ev.clientX, ev.clientY);
        if (!el || el === current || el === host) return;
        current = el;
        place(el);
      }
      function swallow(ev) { ev.preventDefault(); ev.stopPropagation(); ev.stopImmediatePropagation(); }
      function click(ev) {
        swallow(ev);
        const el = current || document.elementFromPoint(ev.clientX, ev.clientY);
        stop();
        if (el && handler) { try { handler.postMessage(bundle(el)); } catch (_) {} }
      }
      function key(ev) { if (ev.key === 'Escape') { swallow(ev); stop(); } }

      const events = [['mousemove', move], ['click', click], ['mousedown', swallow], ['mouseup', swallow],
                      ['pointerdown', swallow], ['pointerup', swallow], ['keydown', key]];
      function start() {
        if (host) return;
        host = document.createElement('div');
        host.style.cssText = 'all: initial; position: fixed; inset: 0; pointer-events: none; z-index: 2147483647';
        const root = host.attachShadow({ mode: 'closed' });
        root.innerHTML = '<style>div{position:fixed;pointer-events:none;box-sizing:border-box}' +
          '.m{background:rgba(255,159,10,.18)}.b{background:rgba(10,132,255,.22);outline:1px solid rgba(10,132,255,.9)}' +
          '.l{font:500 11px -apple-system,system-ui,sans-serif;background:#1c1c1e;color:#fff;padding:2px 6px;' +
          'border-radius:4px;white-space:nowrap}</style><div class="m"></div><div class="b"></div><div class="l"></div>';
        [margin, box, label] = root.querySelectorAll('div');
        document.documentElement.appendChild(host);
        for (const [type, fn] of events) addEventListener(type, fn, true);
        document.documentElement.style.setProperty('cursor', 'crosshair', 'important');
      }
      function stop() {
        if (!host) return;
        for (const [type, fn] of events) removeEventListener(type, fn, true);
        host.remove();
        host = current = null;
        document.documentElement.style.removeProperty('cursor');
      }
      // Outlines an element for 1.5 s and scrolls it into view: the Perf tab's LCP and INP targets.
      function flash(selector) {
        let el = null;
        try { el = document.querySelector(selector); } catch (_) {}
        if (!el) return false;
        el.scrollIntoView({ block: 'center', inline: 'nearest' });
        const r = el.getBoundingClientRect();
        const ring = document.createElement('div');
        ring.style.cssText = 'all: initial; position: fixed; pointer-events: none; z-index: 2147483647; box-sizing: border-box;' +
          'border: 2px solid rgba(10,132,255,.95); background: rgba(10,132,255,.15); border-radius: 4px;' +
          'left:' + r.left + 'px; top:' + r.top + 'px; width:' + r.width + 'px; height:' + r.height + 'px';
        document.documentElement.appendChild(ring);
        setTimeout(() => ring.remove(), 1500);
        return true;
      }
      // Accessibility outline for agents: one line per role, generic wrappers flattened, hidden content skipped.
      const LEAF = new Set(['link', 'button', 'heading', 'img', 'textbox', 'searchbox', 'checkbox', 'radio',
        'slider', 'combobox', 'option', 'progressbar', 'switch', 'tab', 'menuitem']);
      const SKIP = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'HEAD', 'META', 'LINK']);
      const frameElement = el => el.matches('iframe, frame');
      const boundaryHelp = 'If the control is inside a cross-origin or sandboxed frame or a closed shadow root, use handoff to interact with it manually.';
      function frameDocument(frame) {
        try { return frame.contentDocument; } catch (_) { return null; }
      }
      function parentFrame(doc) {
        try {
          const frame = doc.defaultView?.frameElement;
          return frame && frame.contentDocument === doc ? frame : null;
        } catch (_) { return null; }
      }
      function reachable(el) {
        for (let node = el; node;) {
          if (!node.isConnected) return false;
          const root = node.getRootNode();
          if (root.host) {
            if (root.host.shadowRoot !== root) return false;
            node = root.host;
          } else {
            if (root === document) return true;
            node = parentFrame(root);
          }
        }
        return false;
      }
      function composedChildren(el) {
        if (el.shadowRoot) return el.shadowRoot.childNodes;
        const assigned = el.localName === 'slot' ? el.assignedNodes({ flatten: true }) : [];
        return assigned.length ? assigned : el.childNodes;
      }
      function* roots(root) {
        yield root;
        if (root.shadowRoot) yield* roots(root.shadowRoot);
        if (root.nodeType === 1 && frameElement(root) && frameDocument(root)) yield* roots(frameDocument(root));
        for (const el of root.querySelectorAll('*')) {
          if (el.shadowRoot) yield* roots(el.shadowRoot);
          const doc = frameElement(el) && frameDocument(el);
          if (doc) yield* roots(doc);
        }
      }
      function* matches(selector, root = document) {
        for (const context of roots(root)) yield* context.querySelectorAll(selector);
      }
      // Refs survive snapshots, but never alias an element after a document is replaced.
      const refOf = new WeakMap(), byRef = new Map();
      const documentID = crypto.getRandomValues(new Uint32Array(2)).join('-');
      let lastRef = 0;
      function identity(el) {
        const dynamic = el.isContentEditable || el.matches('select, textarea, [role="combobox"], [role="listbox"]');
        return JSON.stringify([el.localName, roleOf(el), el.id, el.getAttribute('type'),
          el.getAttribute('href'), el.getAttribute('name'), el.getAttribute('aria-label'),
          el.matches('option') ? el.value : null,
          el.getAttribute('aria-labelledby'), dynamic ? null : nameOf(el)]);
      }
      function ref(el) {
        let r = refOf.get(el);
        const signature = identity(el);
        if (!r || byRef.get(r)?.signature !== signature) {
          r = 'e' + (++lastRef) + '-' + documentID;
          refOf.set(el, r);
          const form = el.localName === 'button' && el.form;
          byRef.set(r, { signature, element: new WeakRef(el), form: form ? new WeakRef(form) : null });
        }
        return r;
      }
      function resolve(r) {
        const el = byRef.get(r)?.element.deref();
        if (!el) byRef.delete(r);
        return el && reachable(el) && byRef.get(r).signature === identity(el) ? el : null;
      }
      function formForRef(r) { return byRef.get(r)?.form?.deref(); }
      // A read may follow a single replaced sibling. Input always requires a live ref.
      const readAnchors = new Map();
      function identity(node) {
        return JSON.stringify([node.localName, roleOf(node), nameOf(node), node.id,
          node.getAttribute('name'), node.getAttribute('href'), node.getAttribute('type')]);
      }
      function remember(node, r, siblings) {
        if (!node.parentNode || !nameOf(node) || sensitive(node)) return;
        let seen = siblings.get(node.parentNode);
        if (!seen) siblings.set(node.parentNode, seen = new Map());
        const key = identity(node);
        readAnchors.delete(r);
        if (seen.has(key)) {
          readAnchors.delete(seen.get(key));
          return;
        }
        seen.set(key, r);
        readAnchors.set(r, { parent: new WeakRef(node.parentNode), key });
        if (readAnchors.size > 2000) readAnchors.delete(readAnchors.keys().next().value);
      }
      function readTarget(r) {
        const existing = resolve(r), anchor = readAnchors.get(r);
        if (existing) return !anchor || identity(existing) === anchor.key ? existing : null;
        const parent = anchor?.parent.deref();
        if (!parent || !parent.isConnected || parent.children.length > 500) return null;
        let found = null;
        for (const node of parent.children) {
          if (!sensitive(node) && identity(node) === anchor.key) {
            if (found) return null;
            found = node;
          }
        }
        return found && reachable(found) ? found : null;
      }
      function snapshot(selector, maxDepth, maxNodes, structured = false, readRef = '') {
        const controls = {}, siblings = new WeakMap();
        const root = readRef ? readTarget(readRef) : selector ? matches(selector).next().value : document.body;
        if (!root) return null;
        const lines = [];
        let omitted = 0;
        function emit(depth, text) {
          if (lines.length >= maxNodes) { omitted++; return false; }
          lines.push('  '.repeat(depth) + '- ' + text);
          return true;
        }
        function hidden(el) {
          if (el.hidden || el.getAttribute('aria-hidden') === 'true') return true;
          const cs = el.ownerDocument.defaultView.getComputedStyle(el);
          return cs.display === 'none' || cs.visibility === 'hidden';
        }
        function states(el, role) {
          const s = [];
          if (el.disabled || el.getAttribute('aria-disabled') === 'true') s.push('disabled');
          if (role === 'checkbox' || role === 'radio' || role === 'switch') s.push(el.checked || el.getAttribute('aria-checked') === 'true' ? 'checked' : 'unchecked');
          const exp = el.getAttribute('aria-expanded'); if (exp) s.push(exp === 'true' ? 'expanded' : 'collapsed');
          if (el.getAttribute('aria-selected') === 'true') s.push('selected');
          if (role === 'heading') s.push('level ' + (el.getAttribute('aria-level') || el.tagName.slice(1)));
          // A filled password, card or one-time code stays out of the outline and the agent's transcript.
          if ((role === 'textbox' || role === 'searchbox' || role === 'combobox') && el.value) {
            s.push(sensitive(el) ? 'value hidden' : 'value "' + String(el.value).slice(0, 60) + '"');
          }
          if (role === 'link' && el.getAttribute('href')) s.push('href ' + el.getAttribute('href').slice(0, 80));
          return s.length ? ' [' + s.join(', ') + ']' : '';
        }
        function walk(node, depth) {
          if (depth > maxDepth) { omitted++; return; }
          if (node.nodeType === 3) {
            const t = node.textContent.replace(/\\s+/g, ' ').trim();
            if (t) emit(depth, 'text "' + t.slice(0, 100) + '"');
            return;
          }
          if (node.nodeType !== 1 || SKIP.has(node.tagName) || hidden(node)) return;
          if (lines.length >= maxNodes) { omitted++; return; }
          if (frameElement(node)) {
            const doc = frameDocument(node);
            const name = nameOf(node).slice(0, 80);
            const label = 'iframe' + (name ? ' "' + name + '"' : '') + ' [ref=' + ref(node) + ']';
            if (emit(depth, label + (doc ? '' : ' (inaccessible frame). ' + boundaryHelp)) && doc?.body) {
              walk(doc.body, depth + 1);
            }
            return;
          }
          const role = roleOf(node);
          if (!role) { children(node, depth); return; }
          const name = LEAF.has(role) || node.hasAttribute('aria-label') ? nameOf(node).slice(0, 80) : '';
          if (structured) {
            const id = ref(node);
            if (LEAF.has(role) || name) remember(node, id, siblings);
            const state = { name };
            if (node.matches(':disabled,[aria-disabled=true]')) state.disabled = 'true';
            if (node.matches(':focus')) state.focused = 'true';
            if (node.matches('input[type=checkbox],input[type=radio]')) state.checked = String(node.checked);
            for (const key of ['checked','expanded','selected','invalid','pressed']) {
              const flag = node.getAttribute('aria-' + key);
              if (['true', 'false', 'mixed'].includes(flag)) state[key] = flag;
            }
            if (node.matches('input,textarea,select') && !sensitive(node)) state.value = node.value.slice(0,60);
            controls[id] = state;
          }
          if (!emit(depth, role + (name ? ' "' + name + '"' : '') + states(node, role) + ' [ref=' + ref(node) + ']')) return;
          if (!LEAF.has(role) || node.shadowRoot) children(node, depth + 1);
        }
        function children(node, depth) {
          if (node.shadowRoot) {
            if (depth > maxDepth) { omitted++; return; }
            if (emit(depth, 'open shadow root [ref=' + ref(node) + ']')) {
              for (const child of composedChildren(node)) walk(child, depth + 1);
            }
            return;
          }
          for (const child of composedChildren(node)) walk(child, depth);
        }
        walk(root, 0);
        // Children of a cut node are never visited, so a count here would undercount.
        if (omitted) lines.push('- … cut at maxNodes or maxDepth; raise them or pick a narrower selector');
        const text = lines.join('\\n');
        if (!structured) return text;
        const recovered = readRef && ref(root) !== readRef;
        return { text: recovered ? 'Replacement found for reading only. Use the new ref for actions.\\n' + text : text, controls };
      }
      window.__nookDevPicker = { start, stop, flash, snapshot, ref, resolve, formForRef, reachable, matches, frameElement, frameDocument, parentFrame, composedChildren, boundaryHelp, roleOf, nameOf, sensitive };
    })();
    """
}
