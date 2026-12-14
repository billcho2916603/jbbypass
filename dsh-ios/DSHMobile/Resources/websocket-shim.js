(() => {
  // WKWebView does not let WKNavigationDelegate override TLS trust for WebSocket connections.
  // For paired gateways with a private CA we therefore route main-frame WebSockets through
  // the native URLSessionWebSocketTask (same pinned CA, exact Origin, session cookies).
  const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dshWebSocket;
  if (!handler || typeof handler.postMessage !== 'function') return;
  if (window.__DSH_IOS_WEBSOCKET_SHIM__) return;
  const OriginalWebSocket = window.WebSocket;
  if (typeof OriginalWebSocket !== 'function') return;
  window.__DSH_IOS_ORIGINAL_WEBSOCKET__ = OriginalWebSocket;

  const sockets = new Map();
  let sequence = 0;

  const nativePost = payload => {
    try { handler.postMessage(JSON.stringify(payload)); } catch (_) {}
  };

  const encodeBase64 = bytes => {
    let binary = '';
    const chunk = 0x8000;
    for (let i = 0; i < bytes.length; i += chunk) {
      binary += String.fromCharCode.apply(null, bytes.subarray(i, Math.min(bytes.length, i + chunk)));
    }
    return btoa(binary);
  };

  const decodeBase64 = value => {
    const raw = atob(value || '');
    const bytes = new Uint8Array(raw.length);
    for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
    return bytes;
  };

  const nextId = () => {
    sequence += 1;
    return 'ws-' + Date.now().toString(36) + '-' + sequence + '-' + Math.random().toString(36).slice(2, 8);
  };

  const normalizeUrl = value => {
    const text = String(value);
    let url;
    try {
      url = new URL(text, document.baseURI || location.href);
    } catch (_) {
      throw new DOMException("Failed to construct 'WebSocket': invalid URL", 'SyntaxError');
    }
    return url.href;
  };

  const makeEvent = type => {
    try { return new Event(type); }
    catch (_) {
      const event = document.createEvent('Event');
      event.initEvent(type, false, false);
      return event;
    }
  };

  const makeMessageEvent = data => {
    try { return new MessageEvent('message', { data: data }); }
    catch (_) {
      const event = makeEvent('message');
      Object.defineProperty(event, 'data', { value: data, enumerable: true });
      return event;
    }
  };

  const makeCloseEvent = (code, reason, wasClean) => {
    try { return new CloseEvent('close', { code: code, reason: reason, wasClean: wasClean }); }
    catch (_) {
      const event = makeEvent('close');
      Object.defineProperty(event, 'code', { value: code, enumerable: true });
      Object.defineProperty(event, 'reason', { value: reason, enumerable: true });
      Object.defineProperty(event, 'wasClean', { value: wasClean, enumerable: true });
      return event;
    }
  };

  class IOSWebSocket extends EventTarget {
    constructor(url, protocols) {
      super();
      this._url = normalizeUrl(url);
      this._protocols = protocols === undefined
        ? []
        : (Array.isArray(protocols) ? protocols.map(String) : [String(protocols)]);
      this._id = nextId();
      this._readyState = 0;
      this._binaryType = 'blob';
      this._protocol = '';
      this._extensions = '';
      this._listeners = { open: [], message: [], error: [], close: [] };
      this.onopen = null;
      this.onmessage = null;
      this.onerror = null;
      this.onclose = null;
      sockets.set(this._id, this);
      nativePost({ op: 'open', id: this._id, url: this._url, protocols: this._protocols });
    }

    get url() { return this._url; }
    get readyState() { return this._readyState; }
    get bufferedAmount() { return 0; }
    get protocol() { return this._protocol; }
    get extensions() { return this._extensions; }
    get binaryType() { return this._binaryType; }
    set binaryType(value) {
      if (value === 'blob' || value === 'arraybuffer') this._binaryType = value;
    }

    send(data) {
      if (this._readyState !== 1) {
        throw new DOMException("Failed to execute 'send' on 'WebSocket': Still in CONNECTING state.", 'InvalidStateError');
      }
      const id = this._id;
      if (typeof data === 'string') {
        nativePost({ op: 'send', id: id, kind: 'text', data: data });
        return;
      }
      if (data instanceof ArrayBuffer) {
        nativePost({ op: 'send', id: id, kind: 'binary', data: encodeBase64(new Uint8Array(data)) });
        return;
      }
      if (ArrayBuffer.isView(data)) {
        nativePost({
          op: 'send', id: id, kind: 'binary',
          data: encodeBase64(new Uint8Array(data.buffer, data.byteOffset, data.byteLength))
        });
        return;
      }
      if (typeof Blob !== 'undefined' && data instanceof Blob) {
        data.arrayBuffer().then(buffer => {
          if (sockets.get(id) === this && this._readyState === 1) {
            nativePost({ op: 'send', id: id, kind: 'binary', data: encodeBase64(new Uint8Array(buffer)) });
          }
        }, () => {});
        return;
      }
      nativePost({ op: 'send', id: id, kind: 'text', data: String(data) });
    }

    close(code, reason) {
      if (this._readyState === 2 || this._readyState === 3) return;
      const closeCode = code === undefined ? 1000 : Number(code);
      const closeReason = reason === undefined ? '' : String(reason);
      this._readyState = 2;
      nativePost({ op: 'close', id: this._id, code: closeCode, reason: closeReason });
    }

    addEventListener(type, listener, options) {
      if (listener === null || listener === undefined) return;
      if (typeof listener !== 'function' && typeof listener.handleEvent !== 'function') return;
      const bucket = this._listeners[type];
      if (!bucket) {
        super.addEventListener(type, listener, options);
        return;
      }
      if (bucket.some(entry => entry.listener === listener)) return;
      const once = typeof options === 'object' && options !== null && options.once === true;
      bucket.push({ listener: listener, once: once });
    }

    removeEventListener(type, listener) {
      const bucket = this._listeners[type];
      if (!bucket) return;
      this._listeners[type] = bucket.filter(entry => entry.listener !== listener);
    }

    dispatchEvent(event) {
      const bucket = event && this._listeners[event.type];
      if (!bucket) return true;
      const snapshot = bucket.slice();
      for (const entry of snapshot) {
        if (entry.once) this.removeEventListener(event.type, entry.listener);
        try {
          if (typeof entry.listener === 'function') entry.listener.call(this, event);
          else entry.listener.handleEvent(event);
        } catch (error) {
          setTimeout(() => { throw error; }, 0);
        }
      }
      const propertyHandler = this['on' + event.type];
      if (typeof propertyHandler === 'function') {
        try { propertyHandler.call(this, event); }
        catch (error) { setTimeout(() => { throw error; }, 0); }
      }
      return true;
    }

    _receiveNative(event) {
      if (!event || typeof event.type !== 'string') return;
      switch (event.type) {
        case 'open': {
          if (this._readyState !== 0) return;
          this._readyState = 1;
          this._protocol = typeof event.protocol === 'string' ? event.protocol : '';
          this.dispatchEvent(makeEvent('open'));
          return;
        }
        case 'message': {
          if (this._readyState !== 1) return;
          let data;
          if (event.kind === 'binary') {
            const bytes = decodeBase64(event.data);
            data = this._binaryType === 'arraybuffer' ? bytes.buffer : new Blob([bytes]);
          } else {
            data = typeof event.data === 'string' ? event.data : '';
          }
          this.dispatchEvent(makeMessageEvent(data));
          return;
        }
        case 'error': {
          if (this._readyState === 3) return;
          this.dispatchEvent(makeEvent('error'));
          return;
        }
        case 'close': {
          if (this._readyState === 3) return;
          this._readyState = 3;
          sockets.delete(this._id);
          const code = Number(event.code) || 1000;
          const reason = typeof event.reason === 'string' ? event.reason : '';
          this.dispatchEvent(makeCloseEvent(code, reason, event.wasClean === true));
          return;
        }
        default:
          return;
      }
    }
  }

  IOSWebSocket.CONNECTING = 0;
  IOSWebSocket.OPEN = 1;
  IOSWebSocket.CLOSING = 2;
  IOSWebSocket.CLOSED = 3;
  IOSWebSocket.prototype.CONNECTING = 0;
  IOSWebSocket.prototype.OPEN = 1;
  IOSWebSocket.prototype.CLOSING = 2;
  IOSWebSocket.prototype.CLOSED = 3;

  window.__DSH_IOS_WEBSOCKET__ = {
    _nativeMessage: payload => {
      let event;
      try { event = typeof payload === 'string' ? JSON.parse(payload) : payload; }
      catch (_) { return; }
      if (!event || typeof event.id !== 'string') return;
      const socket = sockets.get(event.id);
      if (socket) socket._receiveNative(event);
    },
    _socketCount: () => sockets.size
  };
  window.__DSH_IOS_WEBSOCKET_SHIM__ = true;
  window.WebSocket = IOSWebSocket;
})();
