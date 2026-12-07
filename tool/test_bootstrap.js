// Sanity test of assets/plugins/bootstrap.js using Node's vm (no native bridge).
const fs = require('fs');
const vm = require('vm');
const assert = require('assert');

const sent = [];
const ctx = vm.createContext({ sendMessage: (ch, msg) => sent.push([ch, JSON.parse(msg)]) });
vm.runInContext(fs.readFileSync(__dirname + '/../assets/plugins/bootstrap.js', 'utf8'), ctx);

// 1. The native bridge is gone from plugin-visible scope.
assert.strictEqual(vm.runInContext('typeof sendMessage', ctx), 'undefined');
assert.strictEqual(vm.runInContext('typeof host', ctx), 'object');
assert.strictEqual(vm.runInContext('Object.isFrozen(host)', ctx), true);
assert.strictEqual(vm.runInContext('Object.isFrozen(host.http)', ctx), true);

// 2. Plugin code registers handlers and cannot re-register.
vm.runInContext(`
  host.register({
    search: async (q) => { const r = await host.http.get('https://api.example.com/s?q=' + q); return [{ id: 'a', title: r.body }]; },
    getStream: async (id) => ({ url: 'https://cdn.example.com/' + id }),
  });
`, ctx);
assert.throws(() => vm.runInContext('host.register({})', ctx), /only be called once/);

// 3. A call produces a host request, and answering it completes the call.
vm.runInContext(`__nathCall(7, 'search', ${JSON.stringify(JSON.stringify(['hello']))})`, ctx);
const req = sent.find(([, m]) => m.t === 'req');
assert.ok(req, 'http request expected');
assert.strictEqual(req[1].kind, 'http');
assert.strictEqual(req[1].payload.url, 'https://api.example.com/s?q=hello');
vm.runInContext(`__nathResolve(${JSON.stringify(JSON.stringify({ id: req[1].id, ok: true, value: { status: 200, body: 'T' } }))})`, ctx);

setImmediate(() => {
  const done = sent.find(([, m]) => m.t === 'done');
  assert.ok(done, 'done expected');
  assert.strictEqual(done[1].ok, true);
  assert.deepStrictEqual(JSON.parse(done[1].value), [{ id: 'a', title: 'T' }]);

  // 4. Unknown function and rejected request are reported, not thrown.
  vm.runInContext(`__nathCall(8, 'getLyrics', '[]')`, ctx);
  const missing = sent.filter(([, m]) => m.t === 'done' && m.callId === 8)[0];
  assert.strictEqual(missing[1].ok, false);

  vm.runInContext(`__nathCall(9, 'getStream', '["x"]')`, ctx);
  setImmediate(() => {
    const ok = sent.filter(([, m]) => m.t === 'done' && m.callId === 9)[0];
    assert.strictEqual(JSON.parse(ok[1].value).url, 'https://cdn.example.com/x');
    console.log('bootstrap sandbox tests passed');
  });
});
