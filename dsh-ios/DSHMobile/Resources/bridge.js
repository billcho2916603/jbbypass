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
  // Native keyboard fitting: keep the DSH mobile shell above the software keyboard.
  // Only the shell gets an inline height (no root custom properties), and the native side
  // applies it after the keyboard animation has settled, so focus/keyboard presentation
  // does not trigger a full-document restyle or a concurrent page relayout.
  const IOS_HIDDEN_SPRITE_STYLE_ID = 'dsh-ios-focus-walk-style';
  const hideHiddenIconSprite = () => {
    if (document.getElementById(IOS_HIDDEN_SPRITE_STYLE_ID) || !document.head) return;
    const style = document.createElement('style');
    style.id = IOS_HIDDEN_SPRITE_STYLE_ID;
    style.textContent = 'svg[data-dsh-icon-sprite]{display:none!important}';
    document.head.appendChild(style);
  };
  // Long conversations make iOS WebKit walk every rendered focusable node before it
  // animates the keyboard in. On a composer tap, temporarily collapse the descendants of
  // completely off-screen conversation blocks while preserving each block's outer height
  // (so scroll position and the visible conversation do not move). The collapse is removed
  // as soon as the keyboard has settled, or after a short safety timeout.
  const IOS_FOCUS_FROZEN_STYLE_ID = 'dsh-ios-focus-freeze-style';
  let frozenConversationItems = [];
  let frozenRestoreTimer = 0;
  const ensureFocusFreezeStyle = () => {
    if (document.getElementById(IOS_FOCUS_FROZEN_STYLE_ID) || !document.head) return;
    const style = document.createElement('style');
    style.id = IOS_FOCUS_FROZEN_STYLE_ID;
    style.textContent = '.dsh-ios-focus-frozen>*{display:none!important}';
    document.head.appendChild(style);
  };
  const restoreOffscreenConversation = () => {
    if (frozenRestoreTimer) {
      window.clearTimeout(frozenRestoreTimer);
      frozenRestoreTimer = 0;
    }
    for (const record of frozenConversationItems) {
      const el = record.el;
      el.classList.remove('dsh-ios-focus-frozen');
      const restore = (prop, value, priority) => {
        if (value) el.style.setProperty(prop, value, priority || '');
        else el.style.removeProperty(prop);
      };
      restore('height', record.height, record.heightPriority);
      restore('overflow', record.overflow, record.overflowPriority);
      restore('box-sizing', record.boxSizing, record.boxSizingPriority);
    }
    frozenConversationItems = [];
  };
  const freezeOffscreenConversation = () => {
    if (frozenConversationItems.length) return;
    if (document.getElementsByTagName('*').length < 3500) return;
    const nativeKeyboard = window.__DSH_MOBILE_KEYBOARD_STATE__;
    if (nativeKeyboard && nativeKeyboard.imeVisible === true) return;
    const viewport = window.visualViewport;
    if (!nativeKeyboard && viewport && window.innerHeight - viewport.height > 120) return;
    const rootScroller = document.querySelector('[data-conversation-scroll]');
    if (!rootScroller) return;
    const scrollCandidates = [rootScroller, ...rootScroller.querySelectorAll('.V4vHZW_scroll')];
    const scroller = scrollCandidates.find(el => el && el.scrollHeight > el.clientHeight + 40) || rootScroller;
    const view = scroller.getBoundingClientRect();
    const flowSlots = [...scroller.querySelectorAll('[data-slot="conversation.chat.flow"]')];
    let candidates = [];
    if (flowSlots.length) {
      const seen = new Set();
      for (const slot of flowSlots) {
        for (const child of slot.children) {
          if (!seen.has(child)) {
            seen.add(child);
            candidates.push(child);
          }
        }
      }
    } else {
      candidates = [...scroller.querySelectorAll('.V4vHZW_flowItem')];
    }
    if (!candidates.length) return;
    const margin = 80;
    const toFreeze = [];
    for (const item of candidates) {
      if (!(item instanceof HTMLElement)) continue;
      const rect = item.getBoundingClientRect();
      if (rect.height <= 0) continue;
      if (rect.bottom < view.top - margin || rect.top > view.bottom + margin) {
        toFreeze.push({ item, rectHeight: rect.height });
      }
    }
    if (!toFreeze.length) return;
    ensureFocusFreezeStyle();
    // Batch reads above, writes below, so this pointerdown handler does not interleave
    // layout reads with style mutation.
    for (const entry of toFreeze) {
      const el = entry.item;
      frozenConversationItems.push({
        el,
        height: el.style.getPropertyValue('height'),
        heightPriority: el.style.getPropertyPriority('height'),
        overflow: el.style.getPropertyValue('overflow'),
        overflowPriority: el.style.getPropertyPriority('overflow'),
        boxSizing: el.style.getPropertyValue('box-sizing'),
        boxSizingPriority: el.style.getPropertyPriority('box-sizing')
      });
      el.classList.add('dsh-ios-focus-frozen');
      el.style.setProperty('box-sizing', 'border-box', 'important');
      el.style.setProperty('height', Math.round(entry.rectHeight) + 'px', 'important');
      el.style.setProperty('overflow', 'hidden', 'important');
    }
    frozenRestoreTimer = window.setTimeout(restoreOffscreenConversation, 3000);
  };
  window.__DSH_IOS_KEYBOARD_SETTLED__ = restoreOffscreenConversation;
  const onComposerIntent = event => {
    const target = event.target instanceof Element ? event.target : null;
    if (target === null) return;
    if (target.closest('[data-composer-card],[data-composer-input],[data-composer-seat]') === null) return;
    freezeOffscreenConversation();
  };
  document.addEventListener('pointerdown', onComposerIntent, { capture: true, passive: true });
  document.addEventListener('touchstart', onComposerIntent, { capture: true, passive: true });

  let iosKeyboardShell = null;
  let lastIosKeyboard = null;
  const clearIosKeyboardViewport = () => {
    if (iosKeyboardShell) {
      iosKeyboardShell.style.removeProperty('height');
      iosKeyboardShell.style.removeProperty('min-height');
    }
    iosKeyboardShell = null;
  };
  const applyIosKeyboardViewport = (overlapPoints, viewHeightPoints, visible) => {
    const root = document.documentElement;
    if (!root) return false;
    const overlap = Number(overlapPoints);
    const viewHeight = Number(viewHeightPoints);
    const innerHeight = window.innerHeight || root.clientHeight || 0;
    const fraction = Number.isFinite(overlap) && Number.isFinite(viewHeight) && viewHeight > 0
      ? Math.max(0, Math.min(1, overlap / viewHeight))
      : 0;
    const height = Math.floor(innerHeight * (1 - fraction));
    const shell = document.querySelector('.dshm-shell');
    if (visible !== true || fraction <= 0.001 || height < 240 || !shell) {
      clearIosKeyboardViewport();
      return false;
    }
    hideHiddenIconSprite();
    if (iosKeyboardShell && iosKeyboardShell !== shell) {
      iosKeyboardShell.style.removeProperty('height');
      iosKeyboardShell.style.removeProperty('min-height');
    }
    iosKeyboardShell = shell;
    shell.style.setProperty('height', height + 'px', 'important');
    shell.style.setProperty('min-height', '0', 'important');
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
  hideHiddenIconSprite();
  scheduleChromeSync();
})();
