#!/usr/bin/env node
/**
 * Local functional tests for the two WebKit user scripts. No browser required.
 * Usage: node scripts/test-js-bridges.cjs
 */
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const assert = require('assert');

const root = path.resolve(__dirname, '..');
const bridgeSource = fs.readFileSync(path.join(root, 'DSHMobile/Resources/bridge.js'), 'utf8');
const shimSource = fs.readFileSync(path.join(root, 'DSHMobile/Resources/websocket-shim.js'), 'utf8');

function makeWindow() {
  const nativeMessages = [];
  const websocketMessages = [];
  class FakeEventTarget {
    addEventListener() {}
    removeEventListener() {}
    dispatchEvent() { return true; }
  }
  const window = {
    crypto: require('crypto').webcrypto,
    __messages: nativeMessages,
    __wsMessages: websocketMessages,
    addEventListener() {},
    removeEventListener() {},
    dispatchEvent() { return true; },
    webkit: {
      messageHandlers: {
        dshMobileNative: { postMessage: raw => nativeMessages.push(raw) },
        dshWebSocket: { postMessage: raw => websocketMessages.push(raw) }
      }
    }
  };
  const context = {
    window,
    self: window,
    globalThis: window,
    console,
    setTimeout,
    clearTimeout,
    setInterval,
    clearInterval,
    queueMicrotask,
    URL,
    URLSearchParams,
    TextEncoder,
    TextDecoder,
    Uint8Array,
    ArrayBuffer,
    DataView,
    Blob: globalThis.Blob,
    File: globalThis.File || require('buffer').File,
    atob: globalThis.atob,
    btoa: globalThis.btoa,
    DOMException: globalThis.DOMException,
    Event: globalThis.Event,
    EventTarget: FakeEventTarget,
    MessageEvent: globalThis.MessageEvent || function MessageEvent(type, init) { return Object.assign(new Event(type), init || {}); },
    document: undefined
  };
  window.window = window;
  window.self = window;
  window.globalThis = window;
  window.setTimeout = setTimeout;
  window.clearTimeout = clearTimeout;
  window.crypto = { randomUUID: () => require('crypto').randomUUID() };
  vm.createContext(context);
  // scripts refer to window.* and bare globals such as URL, TextEncoder, crypto
  context.crypto = window.crypto;
  return { context, window, nativeMessages, websocketMessages };
}

function sleep(ms) { return new Promise(resolve => setTimeout(resolve, ms)); }

async function testNativeBridge() {
  const { context, window, nativeMessages } = makeWindow();
  vm.runInContext(bridgeSource, context, { filename: 'bridge.js' });
  assert.ok(window.__DSH_MOBILE_NATIVE__, 'native bridge object exists');
  const caps = await window.__DSH_MOBILE_NATIVE__.capabilities();
  for (const cap of ['files.pick', 'camera.capture', 'auth.renew', 'clipboard.read', 'clipboard.write', 'notification.notify', 'notification.settings', 'mobile.switch-computer', 'mobile.display-scale.get', 'mobile.display-scale.set']) {
    assert.ok(caps.includes(cap), 'capability ' + cap);
  }
  assert.ok(!caps.includes('notification.background.get'), 'no Android-only background notification capability');
  assert.equal(typeof window.dshMobileNative.onmessage, 'function', 'reply handler installed');

  // Capability round trip via bridge.onmessage
  const pending = window.__DSH_MOBILE_NATIVE__.invoke('clipboard.read', {});
  await sleep(5);
  assert.equal(nativeMessages.length, 1);
  const request = JSON.parse(nativeMessages[0]);
  assert.equal(request.version, 1);
  assert.equal(request.action, 'clipboard.read');
  window.dshMobileNative.onmessage(JSON.stringify({ requestId: request.requestId, ok: true, value: { text: 'hello' } }));
  const result = await pending;
  assert.deepEqual(result, { text: 'hello' });

  // File materialization
  const filePromise = window.__DSH_MOBILE_NATIVE__.invoke('files.pick', {});
  await sleep(5);
  const fileReq = JSON.parse(nativeMessages[1]);
  window.dshMobileNative.onmessage(JSON.stringify({ requestId: fileReq.requestId, ok: true, value: { base64: Buffer.from('abc').toString('base64'), name: 'a.txt', type: 'text/plain' } }));
  const file = await filePromise;
  assert.equal(file.name, 'a.txt');
  assert.equal(await file.text(), 'abc');

  // auth.renew abort posts cancel event and rejects with cancelled
  const abort = new AbortController();
  const renew = window.__DSH_MOBILE_NATIVE__.invoke('auth.renew', {}, { signal: abort.signal });
  await sleep(5);
  abort.abort();
  await assert.rejects(renew, err => err.code === 'cancelled');
  const cancelEvent = JSON.parse(nativeMessages[nativeMessages.length - 1]);
  assert.equal(cancelEvent.event, 'auth.renew.cancel');

  // Error mapping
  const failing = window.__DSH_MOBILE_NATIVE__.invoke('camera.capture', {});
  await sleep(5);
  const failingReq = JSON.parse(nativeMessages[nativeMessages.length - 1]);
  window.dshMobileNative.onmessage(JSON.stringify({ requestId: failingReq.requestId, ok: false, code: 'cancelled', message: 'cancelled' }));
  await assert.rejects(failing, err => err.code === 'cancelled');
  console.log('bridge.js OK:', caps.length, 'capabilities');
}

async function testWebSocketShim() {
  const { context, window, websocketMessages } = makeWindow();
  // minimal DOM needed by the shim's event fallbacks
  context.document = {
    baseURI: 'https://192.168.50.198:3443/',
    createEvent: () => ({ initEvent() {}, type: '' })
  };
  context.location = { href: 'https://192.168.50.198:3443/' };
  context.CloseEvent = undefined;
  window.WebSocket = function OriginalWebSocket() {};
  context.WebSocket = window.WebSocket;
  vm.runInContext(shimSource, context, { filename: 'websocket-shim.js' });
  assert.ok(window.__DSH_IOS_WEBSOCKET_SHIM__, 'shim installed');
  assert.equal(typeof window.WebSocket, 'function');

  const socket = new window.WebSocket('wss://192.168.50.198:3443/api/remote.mux');
  assert.equal(socket.readyState, 0);
  await sleep(5);
  assert.equal(websocketMessages.length, 1);
  const open = JSON.parse(websocketMessages[0]);
  assert.equal(open.op, 'open');
  assert.equal(open.url, 'wss://192.168.50.198:3443/api/remote.mux');
  const id = open.id;

  const events = [];
  socket.addEventListener('open', () => events.push('open'));
  socket.addEventListener('message', event => events.push(['message', event.data]));
  socket.addEventListener('close', event => events.push(['close', event.code, event.reason, event.wasClean]));
  socket.addEventListener('error', () => events.push('error'));

  window.__DSH_IOS_WEBSOCKET__._nativeMessage(JSON.stringify({ type: 'open', id, protocol: '' }));
  assert.equal(socket.readyState, 1);
  assert.deepEqual(events, ['open']);

  socket.send('ping-frame');
  await sleep(5);
  assert.deepEqual(JSON.parse(websocketMessages[1]), { op: 'send', id, kind: 'text', data: 'ping-frame' });

  window.__DSH_IOS_WEBSOCKET__._nativeMessage(JSON.stringify({ type: 'message', id, kind: 'text', data: '{"hello":1}' }));
  assert.deepEqual(events[1], ['message', '{"hello":1}']);

  // binary frame as arraybuffer
  socket.binaryType = 'arraybuffer';
  window.__DSH_IOS_WEBSOCKET__._nativeMessage(JSON.stringify({ type: 'message', id, kind: 'binary', data: Buffer.from([1, 2, 3]).toString('base64') }));
  assert.ok(events[2][1] instanceof ArrayBuffer);
  assert.deepEqual(Array.from(new Uint8Array(events[2][1])), [1, 2, 3]);

  // once listener and onmessage property
  let onceCount = 0;
  let propertyCount = 0;
  socket.addEventListener('message', () => { onceCount += 1; }, { once: true });
  socket.onmessage = () => { propertyCount += 1; };
  window.__DSH_IOS_WEBSOCKET__._nativeMessage(JSON.stringify({ type: 'message', id, kind: 'text', data: 'one' }));
  window.__DSH_IOS_WEBSOCKET__._nativeMessage(JSON.stringify({ type: 'message', id, kind: 'text', data: 'two' }));
  assert.equal(onceCount, 1, 'once listener runs once');
  assert.equal(propertyCount, 2, 'onmessage property invoked');

  // binary send
  socket.send(new Uint8Array([9, 8, 7]).buffer);
  await sleep(5);
  assert.deepEqual(JSON.parse(websocketMessages[2]), { op: 'send', id, kind: 'binary', data: Buffer.from([9, 8, 7]).toString('base64') });

  socket.close(1000, 'bye');
  assert.equal(socket.readyState, 2);
  await sleep(5);
  assert.deepEqual(JSON.parse(websocketMessages[3]), { op: 'close', id, code: 1000, reason: 'bye' });

  window.__DSH_IOS_WEBSOCKET__._nativeMessage(JSON.stringify({ type: 'error', id, message: 'closed' }));
  window.__DSH_IOS_WEBSOCKET__._nativeMessage(JSON.stringify({ type: 'close', id, code: 1000, reason: 'bye', wasClean: true }));
  assert.equal(socket.readyState, 3);
  assert.deepEqual(events[events.length - 1], ['close', 1000, 'bye', true]);
  assert.equal(window.__DSH_IOS_WEBSOCKET__._socketCount(), 0);
  console.log('websocket-shim.js OK: open/send/message/binary/close verified');
}

(async () => {
  await testNativeBridge();
  await testWebSocketShim();
  console.log('ALL JS BRIDGE TESTS PASSED');
})().catch(error => {
  console.error(error);
  process.exit(1);
});
