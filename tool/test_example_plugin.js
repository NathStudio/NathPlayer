// Runs examples/internet-archive/plugin.js against the real bootstrap with
// canned archive.org answers. No network, no app needed.
const fs = require('fs');
const vm = require('vm');
const assert = require('assert');

const sent = [];
const ctx = vm.createContext({ sendMessage: (ch, msg) => sent.push(JSON.parse(msg)) });
vm.runInContext(fs.readFileSync(__dirname + '/../assets/plugins/bootstrap.js', 'utf8'), ctx);
vm.runInContext(fs.readFileSync(__dirname + '/../examples/internet-archive/plugin.js', 'utf8'), ctx);

const canned = (url) => {
  if (url.includes('/advancedsearch.php')) {
    return { response: { docs: [{ identifier: 'demo-item', title: 'Demo', creator: ['Someone'] }] } };
  }
  if (url.includes('/metadata/demo-item')) {
    return { files: [{ name: 'cover.jpg' }, { name: 'track 01.mp3', bitrate: '128' }] };
  }
  throw new Error('unexpected url ' + url);
};

function call(callId, fn, args) {
  return new Promise((resolve, reject) => {
    const seen = new Set();
    const timer = setInterval(() => {
      for (const m of sent) {
        if (m.t === 'req' && !seen.has(m.id)) {
          seen.add(m.id);
          const body = JSON.stringify(canned(m.payload.url));
          vm.runInContext(`__nathResolve(${JSON.stringify(JSON.stringify({ id: m.id, ok: true, value: { status: 200, body } }))})`, ctx);
        }
        if (m.t === 'done' && m.callId === callId) {
          clearInterval(timer);
          return m.ok ? resolve(JSON.parse(m.value)) : reject(new Error(m.error));
        }
      }
    }, 1);
    vm.runInContext(`__nathCall(${callId}, '${fn}', ${JSON.stringify(JSON.stringify(args))})`, ctx);
  });
}

(async () => {
  const songs = await call(1, 'search', ['bach']);
  assert.deepStrictEqual(songs[0], { id: 'demo-item', title: 'Demo', artist: 'Someone', image: 'https://archive.org/services/img/demo-item' });
  const stream = await call(2, 'getStream', ['demo-item', 'high']);
  assert.strictEqual(stream.url, 'https://archive.org/download/demo-item/track%2001.mp3');
  assert.strictEqual(stream.bitrate, 128);
  console.log('example plugin tests passed');
})().catch((e) => { console.error(e); process.exit(1); });
