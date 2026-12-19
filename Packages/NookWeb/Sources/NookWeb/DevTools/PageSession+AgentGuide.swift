// Licensed under GPL-3.0. See LICENSE.

import Foundation

extension PageSession {
    public func showAgentGuide(ref: String, reason: String) async throws -> Bool {
        try await agentScript(Self.guideScript + "\nreturn __nookGuide.show(ref, reason)",
                              arguments: ["ref": ref, "reason": reason]) as? Bool == true
    }

    public func replayAgentGuide() async {
        _ = try? await agentScript("globalThis.__nookGuide?.replay()", arguments: [:])
    }

    private static let guideScript = """
    globalThis.__nookGuide ??= (() => {
      let pending, stop = () => {};
      function replay() {
        if (!pending || Date.now() >= pending.expires) { pending = null; return false; }
        const { ref, reason } = pending;
        const el = __nookDevPicker.resolve(ref);
        const doc = el?.ownerDocument;
        const win = doc?.defaultView;
        if (!win || !el.getClientRects().length || win.getComputedStyle(el).visibility !== 'visible') return false;
        stop();
        el.scrollIntoView({block:'center', inline:'nearest', behavior:'instant'});
        const host = doc.createElement('div');
        host.setAttribute('aria-hidden', 'true');
        host.style.cssText = 'all:initial!important;position:fixed!important;inset:0!important;pointer-events:none!important;z-index:2147483647!important';
        const root = host.attachShadow({mode:'closed'});
        const ring = doc.createElement('div');
        ring.style.cssText = 'position:fixed;box-sizing:border-box;border:3px solid #0a84ff;border-radius:5px;box-shadow:0 0 0 1px white';
        const label = doc.createElement('div');
        label.style.cssText = 'position:fixed;font:600 13px system-ui;color:white;background:#172133;padding:5px 8px;border-radius:5px;overflow-wrap:anywhere;box-sizing:border-box';
        label.textContent = reason;
        root.append(ring, label);
        doc.documentElement.append(host);
        let raf, timer;
        const cleanup = () => {
          host.remove();
          win.cancelAnimationFrame(raf);
          clearTimeout(timer);
          removeEventListener('pagehide', cleanup);
          win.removeEventListener('pagehide', cleanup);
        };
        stop = cleanup;
        function track() {
          if (!host.isConnected || !__nookDevPicker.reachable(el)) { cleanup(); return; }
          const r = el.getBoundingClientRect();
          const x = Math.max(0, r.left), y = Math.max(0, r.top);
          const right = Math.min(win.innerWidth, r.right), bottom = Math.min(win.innerHeight, r.bottom);
          host.style.setProperty('visibility', right > x && bottom > y ? 'visible' : 'hidden', 'important');
          Object.assign(ring.style, {left:x+'px',top:y+'px',width:Math.max(0,right-x)+'px',height:Math.max(0,bottom-y)+'px'});
          label.style.maxWidth = Math.min(280, win.innerWidth) + 'px';
          label.style.left = Math.max(0, Math.min(x, win.innerWidth - label.offsetWidth)) + 'px';
          const h = label.offsetHeight;
          label.style.top = Math.max(0, y >= h + 6 ? y - h - 6 : Math.min(bottom + 6, win.innerHeight - h)) + 'px';
          raf = win.requestAnimationFrame(track);
        }
        addEventListener('pagehide', cleanup, {once:true});
        win.addEventListener('pagehide', cleanup, {once:true});
        timer = setTimeout(cleanup, 15000);
        track();
        return true;
      }
      return { replay, show(ref, reason) {
        stop();
        pending = {ref, reason, expires: Date.now() + 300000};
        if (replay()) return true;
        pending = null;
        return false;
      }};
    })();
    """
}
