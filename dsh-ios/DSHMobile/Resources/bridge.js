(() => {
  // iOS native transport shim. The dsh-mobile web client expects window.dshMobileNative
  // with postMessage(string) (Android WebMessage) and assigns bridge.onmessage itself.
  if (!window.dshMobileNative || typeof window.dshMobileNative.postMessage !== 'function') {
    const handler = {
      onmessage: null,
      postMessage: function (raw) {
        window.webkit.messageHandlers.dshMobileNative.postMessage(String(raw));
      }
    };
    Object.defineProperty(window, 'dshMobileNative', {
      value: handler,
      configurable: false,
      enumerable: true,
      writable: false
    });
  }

  const bridge = window.dshMobileNative;
  if (!bridge || typeof bridge.postMessage !== 'function') return;
  if (window.__DSH_MOBILE_NATIVE__) return;

  const oldState = window.__DSH_MOBILE_NATIVE_STATE__;
  const pending = oldState && oldState.pending instanceof Map ? oldState.pending : new Map();
  window.__DSH_MOBILE_KEYBOARD_STATE__ = null;

  const materialize = value => {
    if (!value || typeof value !== 'object' || typeof value.base64 !== 'string' || typeof value.name !== 'string') return value;
    try {
      const raw = atob(value.base64);
      const bytes = Uint8Array.from(raw, char => char.charCodeAt(0));
      return new File([bytes], value.name, { type: value.type || 'application/octet-stream' });
    } catch (_) {
      return value;
    }
  };

  const handleReply = event => {
    try {
      const response = JSON.parse(typeof event === 'string' ? event : event.data);
      if (response.event === 'keyboard.state') {
        if (typeof response.imeVisible === 'boolean' && typeof response.noHardwareKeyboard === 'boolean') {
          window.__DSH_MOBILE_KEYBOARD_STATE__ = {
            imeVisible: response.imeVisible,
            noHardwareKeyboard: response.noHardwareKeyboard
          };
        }
        return;
      }
      const item = pending.get(response.requestId);
      if (!item) return;
      clearTimeout(item.timer);
      if (item.cleanup) item.cleanup();
      pending.delete(response.requestId);
      if (response.ok) item.resolve(materialize(response.value));
      else item.reject(Object.assign(new Error(response.message || response.code), { code: response.code }));
    } catch (_) {}
  };

  bridge.onmessage = handleReply;
  window.__DSH_MOBILE_NATIVE_STATE__ = { pending };

  const capabilities = [
    'files.pick',
    'camera.capture',
    'share',
    'files.share',
    'clipboard.read',
    'clipboard.write',
    'auth.renew',
    'notification.notify',
    'notification.settings',
    'mobile.switch-computer',
    'mobile.display-scale.get',
    'mobile.display-scale.set'
  ];

  const randomId = () => {
    if (window.crypto && typeof window.crypto.randomUUID === 'function') return window.crypto.randomUUID();
    return 'ios-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2);
  };

  window.__DSH_MOBILE_NATIVE__ = {
    capabilities: () => Promise.resolve(capabilities.slice()),
    invoke: (action, input = {}, options = {}) => new Promise((resolve, reject) => {
      const signal = action === 'auth.renew' ? options.signal : undefined;
      const cancellation = () => Object.assign(new Error('session renewal was cancelled'), { name: 'AbortError', code: 'cancelled' });
      if (signal && signal.aborted) { reject(cancellation()); return; }

      const requestId = randomId();
      let raw;
      try { raw = JSON.stringify({ version: 1, requestId, action, input }); }
      catch (_) { reject(Object.assign(new Error('native message is invalid'), { code: 'bad_message' })); return; }
      if (new TextEncoder().encode(raw).byteLength > 1048576) {
        reject(Object.assign(new Error('native message is too large'), { code: 'bad_message' }));
        return;
      }

      const waitsForActivity = action === 'files.pick' || action === 'camera.capture';
      const timeout = waitsForActivity ? 305000 : 60000;
      const cancelNativeRenewal = () => {
        if (action !== 'auth.renew') return;
        try {
          bridge.postMessage(JSON.stringify({ version: 1, event: 'auth.renew.cancel', requestId }));
        } catch (_) {}
      };
      const cleanup = () => { if (signal) signal.removeEventListener('abort', onAbort); };
      const onAbort = () => {
        const item = pending.get(requestId);
        if (!item) return;
        pending.delete(requestId);
        clearTimeout(item.timer);
        cleanup();
        cancelNativeRenewal();
        reject(cancellation());
      };
      const timer = setTimeout(() => {
        const item = pending.get(requestId);
        if (!item) return;
        pending.delete(requestId);
        cleanup();
        cancelNativeRenewal();
        item.reject(Object.assign(new Error('native capability timed out'), { code: 'timeout' }));
      }, timeout);

      pending.set(requestId, { resolve, reject, timer, cleanup });
      if (signal) {
        signal.addEventListener('abort', onAbort, { once: true });
        if (signal.aborted) { onAbort(); return; }
      }
      try { bridge.postMessage(raw); }
      catch (_) {
        clearTimeout(timer);
        cleanup();
        pending.delete(requestId);
        reject(Object.assign(new Error('native capability unavailable'), { code: 'unavailable' }));
      }
    })
  };

  window.dispatchEvent(new Event('dsh-mobile-native-ready'));

  if (typeof document === 'undefined' || !document.documentElement) return;

  const postEvent = message => {
    try { bridge.postMessage(JSON.stringify(Object.assign({ version: 1 }, message))); } catch (_) {}
  };

  postEvent({ event: 'keyboard.subscribe' });

  const previousChromeSync = window.__DSH_MOBILE_CHROME_SYNC__;
  if (previousChromeSync && typeof previousChromeSync.dispose === 'function') previousChromeSync.dispose();

  let chromeFrame = 0;
  let lastChromeColor = '';
  const parseChromeColor = value => {
    if (!value || !document.documentElement) return null;
    const probe = document.createElement('span');
    probe.style.position = 'fixed';
    probe.style.visibility = 'hidden';
    probe.style.pointerEvents = 'none';
    probe.style.color = value.trim();
    document.documentElement.appendChild(probe);
    const resolved = getComputedStyle(probe).color;
    probe.remove();
    const match = resolved.match(/^rgba?\(\s*(\d+(?:\.\d+)?)\D+(\d+(?:\.\d+)?)\D+(\d+(?:\.\d+)?)(?:\D+(\d+(?:\.\d+)?))?\s*\)$/i);
    if (!match || (match[4] !== undefined && Number(match[4]) === 0)) return null;
    return [Number(match[1]), Number(match[2]), Number(match[3])].map(channel => Math.max(0, Math.min(255, Math.round(channel))));
  };
  const resolveChromeColor = () => {
    const rootStyle = getComputedStyle(document.documentElement);
    const candidates = [
      rootStyle.getPropertyValue('--dsw-alias-bg-base'),
      document.body ? getComputedStyle(document.body).backgroundColor : '',
      rootStyle.backgroundColor,
      'rgb(255, 255, 255)'
    ];
    for (const candidate of candidates) {
      const color = parseChromeColor(candidate);
      if (color) return color;
    }
    return [255, 255, 255];
  };
  const syncChromeColor = () => {
    chromeFrame = 0;
    const color = resolveChromeColor();
    const key = color.join(',');
    if (key === lastChromeColor) return;
    lastChromeColor = key;
    postEvent({ event: 'page.background', red: color[0], green: color[1], blue: color[2] });
  };
  const scheduleChromeSync = () => {
    if (!chromeFrame) chromeFrame = requestAnimationFrame(syncChromeColor);
  };
  if (typeof MutationObserver === 'function') {
    const chromeObserver = new MutationObserver(scheduleChromeSync);
    chromeObserver.observe(document.documentElement, { attributes: true, attributeFilter: ['class', 'style', 'data-theme'] });
    if (document.body) chromeObserver.observe(document.body, { attributes: true, attributeFilter: ['class', 'style', 'data-theme'] });
    window.__DSH_MOBILE_CHROME_SYNC__ = {
      dispose: () => {
        chromeObserver.disconnect();
        if (chromeFrame) cancelAnimationFrame(chromeFrame);
      }
    };
  }
  if (typeof matchMedia === 'function') {
    const colorScheme = matchMedia('(prefers-color-scheme: dark)');
    if (typeof colorScheme.addEventListener === 'function') colorScheme.addEventListener('change', scheduleChromeSync);
    else if (typeof colorScheme.addListener === 'function') colorScheme.addListener(scheduleChromeSync);
  }

  const previousScrollSync = window.__DSH_MOBILE_SCROLL_SYNC__;
  if (previousScrollSync && typeof previousScrollSync.dispose === 'function') previousScrollSync.dispose();
  const rootScroller = document.scrollingElement || document.documentElement;
  const scrollPositions = new WeakMap();
  scrollPositions.set(rootScroller, Math.max(0, rootScroller.scrollTop || 0));
  let lastScrollAt = 0;
  const onPageScroll = event => {
    const now = Date.now();
    if (now - lastScrollAt < 120) return;
    lastScrollAt = now;
    const scroller = event.target instanceof Element ? event.target : rootScroller;
    const y = Math.max(0, scroller.scrollTop || 0);
    const previous = scrollPositions.get(scroller) || 0;
    const delta = y - previous;
    scrollPositions.set(scroller, y);
    if (delta > 4) postEvent({ event: 'page.scroll', direction: 'down' });
    else if (delta < -4) postEvent({ event: 'page.scroll', direction: 'up' });
  };
  document.addEventListener('scroll', onPageScroll, { passive: true, capture: true });
  window.__DSH_MOBILE_SCROLL_SYNC__ = {
    dispose: () => document.removeEventListener('scroll', onPageScroll, { capture: true })
  };
  // Keyboard viewport fitting for the native iOS shell. Safari/WKWebView does not shrink
  // the layout viewport for the software keyboard, so the native side reports how much of
  // the viewport the keyboard covers. Pin the DSH mobile shell to the remaining height so
  // the composer sits above the keyboard without resizing the WKWebView itself.
  const IOS_KEYBOARD_CLASS = 'dsh-ios-keyboard-open';
  let iosKeyboardStyle = null;
  const ensureIosKeyboardStyle = () => {
    if (iosKeyboardStyle || !document.head) return;
    iosKeyboardStyle = document.createElement('style');
    iosKeyboardStyle.id = 'dsh-ios-keyboard-viewport-style';
    iosKeyboardStyle.textContent = [
      'html.' + IOS_KEYBOARD_CLASS + '{height:var(--dsh-ios-keyboard-height,100%)!important;overflow:hidden!important}',
      'html.' + IOS_KEYBOARD_CLASS + ' body{height:100%!important;overflow:hidden!important}',
      'html.' + IOS_KEYBOARD_CLASS + ' #root{height:100%!important;overflow:hidden!important}',
      'html.' + IOS_KEYBOARD_CLASS + ' .dshm-shell{height:100%!important;min-height:0!important}'
    ].join('');
    document.head.appendChild(iosKeyboardStyle);
  };
  const clearIosKeyboardViewport = () => {
    const root = document.documentElement;
    if (!root) return;
    root.classList.remove(IOS_KEYBOARD_CLASS);
    root.style.removeProperty('--dsh-ios-keyboard-height');
  };
  let lastIosKeyboard = null;
  const applyIosKeyboardViewport = (overlapPoints, viewHeightPoints, visible) => {
    const root = document.documentElement;
    if (!root) return false;
    const overlap = Number(overlapPoints);
    const viewHeight = Number(viewHeightPoints);
    const innerHeight = window.innerHeight || root.clientHeight || 0;
    const fraction = Number.isFinite(overlap) && Number.isFinite(viewHeight) && viewHeight > 0
      ? Math.max(0, Math.min(1, overlap / viewHeight))
      : 0;
    const overlapCss = Math.max(0, Math.min(innerHeight, innerHeight * fraction));
    const height = Math.floor(innerHeight - overlapCss);
    const shell = document.querySelector('.dshm-shell');
    if (visible !== true || overlapCss <= 1 || height < 240 || !shell) {
      clearIosKeyboardViewport();
      return false;
    }
    ensureIosKeyboardStyle();
    root.style.setProperty('--dsh-ios-keyboard-height', height + 'px');
    root.classList.add(IOS_KEYBOARD_CLASS);
    if (window.scrollY !== 0 || window.scrollX !== 0) {
      try { window.scrollTo(0, 0); } catch (_) {}
    }
    return true;
  };
  window.__DSH_IOS_SET_KEYBOARD_VIEWPORT__ = (overlapPoints, viewHeightPoints, visible) => {
    lastIosKeyboard = { overlap: overlapPoints, viewHeight: viewHeightPoints, visible: visible };
    return applyIosKeyboardViewport(overlapPoints, viewHeightPoints, visible);
  };
  window.addEventListener('resize', () => {
    if (lastIosKeyboard) {
      applyIosKeyboardViewport(lastIosKeyboard.overlap, lastIosKeyboard.viewHeight, lastIosKeyboard.visible);
    }
  }, { passive: true });
  scheduleChromeSync();
})();
