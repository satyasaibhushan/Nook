// Licensed under GPL-3.0. See LICENSE.

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

function script(file, name) {
    const source = readFileSync(new URL(
        '../../Packages/NookWeb/Sources/NookWeb/DevTools/PageSession+' + file + '.swift',
        import.meta.url), 'utf8');
    return source.split('let ' + name + ' = """\n')[1].split('\n    """')[0].replaceAll('\\\\', '\\');
}

function element(localName, role, children = []) {
    return {
        localName, role, children, nodeType: 1,
        getAttribute: () => null,
        matches: () => ['input', 'textarea', 'select'].includes(localName),
        get value() { throw Error('Outline read a field value'); },
        get textContent() { throw Error('Outline read page text'); },
        ownerDocument: { defaultView: { getComputedStyle: () => ({visibility: 'visible'}) } },
    };
}
const input = element('input', 'textbox');
const link = element('a', 'link');
link.getAttribute = key => {
    assert.notEqual(key, 'href');
    return null;
};
const frame = element('iframe', '');
frame.body = element('body', '', [link]);
const body = element('body', '', [input, frame, element('div', 'secret-role')]);
const refs = new Map([[input, 'input-ref'], [link, 'link-ref'], [frame, 'frame-ref']]);
const picker = {
    frameElement: node => node === frame,
    frameDocument: node => ({body: node.body}),
    roleOf: node => node.role,
    sensitive: node => node === input,
    nameOf: node => { assert.equal(node, link); return 'Compare'; },
    ref: node => refs.get(node) ?? 'other-ref',
    composedChildren: node => node.children,
};
const outline = script('AgentContext', 'contextScript');
function context(includeNames = false) {
    return vm.runInNewContext('(function(){' + outline + '})()', {
        document: {body}, __nookDevPicker: picker, includeNames,
    });
}
assert.equal(context(), '- textbox [ref=input-ref]\n- frame [ref=frame-ref]\n  - link [ref=link-ref]');
assert.match(context(true), /link "Compare"/);
body.children.push(...Array.from({length: 100}, () => element('button', 'button')));
assert.equal(context().split('\n').length, 41);

let left = 20, scrolls = 0, hosts = [], raf, cleanup, now = 0;
const win = {
    innerWidth: 400, innerHeight: 300,
    getComputedStyle: () => ({visibility: 'visible'}),
    requestAnimationFrame: fn => { raf = fn; return 1; },
    cancelAnimationFrame() {},
    addEventListener() {}, removeEventListener() {},
};
const doc = {
    defaultView: win,
    createElement: () => ({
        style: {setProperty() {}}, offsetHeight: 25, offsetWidth: 100,
        setAttribute() {},
        attachShadow: () => ({ append(...children) { this.children = children; } }),
        remove() { this.isConnected = false; },
    }),
    documentElement: {append(host) { host.isConnected = true; hosts.push(host); }},
};
const target = {
    ownerDocument: doc,
    getClientRects: () => [{}],
    getBoundingClientRect: () => ({left, top: 100, right: left + 90, bottom: 140}),
    scrollIntoView: () => { scrolls++; },
};
const create = doc.createElement;
doc.createElement = () => {
    const el = create();
    const attach = el.attachShadow;
    el.attachShadow = () => (el.shadow = attach());
    return el;
};
const env = vm.createContext({
    Date: {now: () => now},
    __nookDevPicker: {resolve: ref => ref === 'target' ? target : null, reachable: () => true},
    addEventListener() {}, removeEventListener() {}, clearTimeout() {},
    setTimeout: fn => { cleanup = fn; return 1; },
});
vm.runInContext(script('AgentGuide', 'guideScript'), env);
assert.equal(env.__nookGuide.show('stale', 'Ignored'), false);
assert.equal(env.__nookGuide.show('target', '<b>Use this</b>'), true);
assert.equal(hosts[0].shadow.children[1].textContent, '<b>Use this</b>');
left = 45;
raf();
assert.equal(hosts[0].shadow.children[0].style.left, '45px');
cleanup();
assert.equal(hosts[0].isConnected, false);
assert.equal(env.__nookGuide.replay(), true);
assert.equal(scrolls, 2);
now = 300000;
assert.equal(env.__nookGuide.replay(), false);
