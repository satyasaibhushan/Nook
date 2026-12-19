// Licensed under GPL-3.0. See LICENSE.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const source = fs.readFileSync('Packages/NookWeb/Sources/NookWeb/DevTools/AgentSequenceScript.swift', 'utf8');
const document = { querySelector() {} };
const location = { href: 'https://synthetic.test/' };
const controls = new Map();
const window = {
  __nookDevPicker: {
    sensitive: el => el.type === 'password',
    nameOf: el => el.label,
    reachable: el => controls.has(el.id),
    ref: el => el.id,
    *matches(selector) {
      yield controls.get(selector);
      if (selector === 'ambiguous') yield controls.get('name');
    },
  },
  __nookAgent: {
    find(spec) {
      const el = controls.get(spec.ref || spec.selector);
      if (!el) throw new Error('stale');
      return el;
    },
  },
};

function control(id, type, matches, label = id) {
  controls.set(id, { id, type, label, ownerDocument: document, matches: selector => matches.includes(selector),
                     getAttribute: () => null });
}
control('name', 'text', ['input']);
control('password', 'password', ['input']);
control('code', 'text', ['input'], 'Verification code');
control('file', 'file', ['input']);
control('details', '', ['details:not([name])']);
control('ambiguous', 'text', ['input']);
control('button', 'submit', []);
vm.runInNewContext(source.split('#"""')[1].split('"""#')[0], { window, document, location });
const sequence = window.__nookSequence;
sequence.begin('id');
for (const [label, risk] of [['Submit application', 'submission'], ['Delete', 'destructive'], ['Buy now', 'purchase'], ['More', 'explicitCall']]) {
  control('target', 'button', [], label);
  assert.equal(sequence.risk({ref: 'target'}, 'clickElement'), risk);
}
assert.equal(sequence.risk({ref: 'password'}, 'fill'), 'sensitive');
assert.equal(sequence.risk({ref: 'name'}, 'fill'), 'fieldEdit');
assert.equal(sequence.risk({ref: 'name'}, 'fill', true), 'submission');
assert.equal(sequence.preflight({ ref: 'name' }, 'fill', 'id'), 'name');
for (const ref of ['password', 'code', 'file', 'button', 'stale']) {
  assert.throws(() => sequence.preflight({ ref }, 'fill', 'id'));
}
assert.throws(() => sequence.preflight({ selector: 'ambiguous' }, 'fill', 'id'));
sequence.setDisclosure('details', true, 'id');
assert.equal(controls.get('details').open, true);
location.href += 'changed';
assert.throws(() => sequence.setDisclosure('details', false, 'id'));
assert.equal(controls.get('details').open, true);
