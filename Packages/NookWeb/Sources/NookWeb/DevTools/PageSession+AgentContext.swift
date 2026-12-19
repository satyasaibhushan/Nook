// Licensed under GPL-3.0. See LICENSE.

extension PageSession {
    public func agentContextOutline(includeNames: Bool) async throws -> String? {
        try await agentScript(Self.contextScript, arguments: ["includeNames": includeNames]) as? String
    }

    private static let contextScript = """
    const picker = __nookDevPicker;
    const roles = new Set(('article banner button checkbox combobox complementary contentinfo dialog form heading img ' +
      'link list listitem main menuitem navigation option progressbar radio region searchbox slider switch tab table textbox').split(' '));
    const skip = new Set(['script', 'style', 'noscript', 'template', 'head']);
    const lines = [];
    let budget = 2000, cut = false;
    function walk(node, depth, hops) {
      if (lines.length >= 40 || budget-- <= 0 || hops > 80 || depth > 8) { cut = true; return; }
      if (node.nodeType !== 1 || skip.has(node.localName) ||
          node.hidden || node.getAttribute('aria-hidden') === 'true') return;
      const style = node.ownerDocument.defaultView.getComputedStyle(node);
      if (style.display === 'none' || style.visibility !== 'visible') return;
      const frame = picker.frameElement(node);
      const role = frame ? 'frame' : picker.roleOf(node);
      const emit = frame || roles.has(role);
      if (emit) {
        const named = includeNames && ['heading', 'button', 'link'].includes(role) &&
          !node.matches('input, textarea, select, [contenteditable]') && !node.isContentEditable && !picker.sensitive(node);
        const name = named ? picker.nameOf(node) : '';
        lines.push('  '.repeat(depth) + '- ' + role + (name ? ' ' + JSON.stringify(name) : '') + ' [ref=' + picker.ref(node) + ']');
      }
      if (frame) {
        const body = picker.frameDocument(node)?.body;
        if (body) walk(body, depth + 1, hops + 1);
        return;
      }
      if (node.matches('input, textarea, select, [contenteditable]') || node.isContentEditable) return;
      for (const child of picker.composedChildren(node)) {
        if (lines.length >= 40 || budget <= 0) { cut = true; break; }
        walk(child, depth + Number(emit), hops + 1);
      }
    }
    if (!document.body) return null;
    walk(document.body, 0, 0);
    if (cut) lines.push('… outline limit reached');
    return lines.join('\\n');
    """
}
