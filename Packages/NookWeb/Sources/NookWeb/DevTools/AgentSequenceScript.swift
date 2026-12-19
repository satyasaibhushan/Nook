// Licensed under GPL-3.0. See LICENSE.

enum AgentSequenceScript {
    static let source = #"""
    (() => {
      if (window.__nookSequence) return;
      const picker = window.__nookDevPicker;
      let documentID, documentURL;

      function begin(id) {
        documentID = id;
        documentURL = location.href;
      }

      function check(id) {
        if (id !== documentID || documentURL !== location.href) throw new Error('Sequence page changed.');
      }

      function classify(el, action) {
        const hints = [el.id, el.getAttribute('name'), el.getAttribute('autocomplete'),
                       picker.nameOf(el), ...Array.from(el.labels || [], label => label.textContent)].join(' ');
        if (picker.sensitive(el) ||
            /password|passcode|secret|token|otp|one[-_ ]?time|verification[-_ ]?code|security[-_ ]?code|api[-_ ]?key|credit[-_ ]?card|card[-_ ]?number|cvv|cvc|pin\b/i.test(hints)) {
          return 'sensitive';
        }
        if (action === 'setDisclosure' && el.matches('details:not([name])')) return 'local';
        if (action === 'fill' && !el.isContentEditable &&
            (el.matches('textarea, select:not([multiple])') ||
             (el.matches('input') && ['text', 'search', 'email', 'tel', 'url', 'number'].includes(el.type)))) {
          return 'local';
        }
        return 'explicitCall';
      }

      // A hint for explicit actions. It cannot grant permission to put them in a sequence.
      function risk(spec, action, submit) {
        if (action === 'expect') return 'readOnly';
        if (action === 'uploadFile') return 'upload';
        if (action === 'press') return 'explicitCall';
        const el = window.__nookAgent.find(spec);
        const kind = classify(el, action);
        if (kind === 'sensitive') return kind;
        if (action === 'fill' && submit) return 'submission';
        if (kind === 'local') return action === 'fill' ? 'fieldEdit' : 'disclosure';
        if (action !== 'clickElement') return 'explicitCall';
        const label = picker.nameOf(el);
        if (/\b(delete|destroy|remove|erase|revoke|discard|unsubscribe|cancel subscription)\b/i.test(label)) return 'destructive';
        if (/\b(pay|purchase|buy|checkout|place order|donate)\b/i.test(label)) return 'purchase';
        if ((el.form && ['submit', 'image'].includes(el.type)) ||
            /\b(submit|apply|send|post|publish|confirm|sign in|log in|register)\b/i.test(label)) return 'submission';
        return 'explicitCall';
      }

      function requireLocal(el, action, id) {
        check(id);
        if (el.ownerDocument !== document || !picker.reachable(el) || classify(el, action) !== 'local' ||
            el.matches(':disabled') || el.readOnly) throw new Error('Sequence target is unavailable or requires a single call.');
      }

      function preflight(spec, action, id, value) {
        check(id);
        if (spec.selector) {
          // Also validate a selector whose expectation intentionally checks for absence.
          document.querySelector(spec.selector);
        }
        if (action === 'expect') {
          if (spec.ref) window.__nookAgent.find(spec);
          return '';
        }
        const el = window.__nookAgent.find(spec);
        if (spec.selector) {
          const matches = picker.matches(spec.selector);
          matches.next();
          if (!matches.next().done) throw new Error('Sequence target is ambiguous.');
        }
        requireLocal(el, action, id);
        if (action === 'fill' && el.matches('select')) {
          const option = [...el.options].find(o => o.value === value || o.label.trim() === value || o.text.trim() === value);
          if (!option || option.matches(':disabled')) throw new Error('Sequence option is unavailable.');
        }
        return picker.ref(el);
      }

      function setDisclosure(ref, open, id) {
        const el = window.__nookAgent.find({ ref });
        requireLocal(el, 'setDisclosure', id);
        // Apply the native disclosure state without activating page click handlers.
        el.open = open;
      }

      window.__nookSequence = { risk, begin, check, preflight, requireLocal, setDisclosure };
    })();
    """#
}
