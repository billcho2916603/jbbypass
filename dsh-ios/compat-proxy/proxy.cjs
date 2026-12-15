#!/usr/bin/env node
'use strict';

/*
 * DSH Mobile compatibility reverse proxy.
 *
 * Sits beside the dsh-mobile HTTPS gateway (default 3443) and serves the same
 * gateway on another port (default 3444) while lowering JavaScript syntax that
 * older iOS WebKit cannot parse (regex lookbehind, class static blocks).
 *
 * - TLS uses the gateway's existing server certificate/key, which is already
 *   signed by the CA pinned by the iOS app.
 * - Origin/Host headers are rewritten toward the gateway; absolute gateway
 *   origins in HTML/CSS/JS responses are rewritten toward this proxy.
 * - WebSocket upgrades are tunnelled with Origin rewritten.
 */

const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const https = require('node:https');
const tls = require('node:tls');
const crypto = require('node:crypto');
const esbuild = require('esbuild');
const acorn = require('acorn');

const LISTEN_HOST = process.env.DSH_COMPAT_HOST || '0.0.0.0';
const LISTEN_PORT = Number(process.env.DSH_COMPAT_PORT || 3444);
const UPSTREAM = new URL(process.env.DSH_COMPAT_UPSTREAM || 'https://192.168.50.198:3443');
const UPSTREAM_ORIGIN = UPSTREAM.origin;
const UPSTREAM_WS_ORIGIN = UPSTREAM_ORIGIN.replace(/^https:/, 'wss:');
const UPSTREAM_PORT = Number(UPSTREAM.port || 443);
const TLS_DIR = process.env.DSH_COMPAT_TLS_DIR || path.join(os.homedir(), '.dsh', 'mobile-access', 'tls');
const LOG_DIR = path.join(__dirname, 'logs');
const LOG_FILE = path.join(LOG_DIR, 'proxy.log');
const HELPER_FILE = path.join(__dirname, 'compat-regexp.js');
const HELPER_SOURCE = fs.readFileSync(HELPER_FILE, 'utf8');
const POLYFILL_FILE = path.join(__dirname, 'runtime-polyfills.js');
const POLYFILL_SOURCE = fs.readFileSync(POLYFILL_FILE, 'utf8');
const JS_TARGET = 'safari16.0';
const MAX_JS_BYTES = 40 * 1024 * 1024;
const MAX_TEXT_BYTES = 8 * 1024 * 1024;
const CACHE_LIMIT = 48;

fs.mkdirSync(LOG_DIR, { recursive: true });

function log(message) {
  const line = new Date().toISOString() + ' ' + message + '\n';
  try { fs.appendFileSync(LOG_FILE, line); } catch (_) {}
  try {
    if (fs.statSync(LOG_FILE).size > 5 * 1024 * 1024) fs.renameSync(LOG_FILE, LOG_FILE + '.1');
  } catch (_) {}
  process.stdout.write(line);
}

function loadTLS() {
  return {
    key: fs.readFileSync(path.join(TLS_DIR, 'server-key.pem')),
    cert: fs.readFileSync(path.join(TLS_DIR, 'server-cert.pem')),
  };
}

// ---------- URL/header rewriting ----------

function proxyBaseOf(req) {
  const host = (req.headers && req.headers.host) || (UPSTREAM.hostname + ':' + LISTEN_PORT);
  return 'https://' + host;
}

function portOfUrl(value) {
  try {
    const u = new URL(value);
    return { url: u, port: Number(u.port || (u.protocol === 'https:' ? 443 : 80)) };
  } catch (_) {
    return null;
  }
}

function rewriteOriginToUpstream(value) {
  if (typeof value !== 'string') return value;
  const parsed = portOfUrl(value);
  if (parsed && parsed.url.protocol === 'https:' && parsed.port === LISTEN_PORT) return UPSTREAM_ORIGIN;
  return value;
}

function rewriteRefererToUpstream(value, proxyBase) {
  if (typeof value !== 'string') return value;
  if (proxyBase && value.startsWith(proxyBase)) return UPSTREAM_ORIGIN + value.slice(proxyBase.length);
  return rewriteOriginToUpstream(value);
}

function rewriteLocationToProxy(value, proxyBase) {
  if (typeof value !== 'string') return value;
  if (value === UPSTREAM_ORIGIN) return proxyBase;
  if (value.startsWith(UPSTREAM_ORIGIN + '/')) return proxyBase + value.slice(UPSTREAM_ORIGIN.length);
  if (value === UPSTREAM_WS_ORIGIN) return proxyBase.replace(/^https:/, 'wss:');
  if (value.startsWith(UPSTREAM_WS_ORIGIN + '/')) return proxyBase.replace(/^https:/, 'wss:') + value.slice(UPSTREAM_WS_ORIGIN.length);
  return value;
}

function rewriteTextOrigins(text, proxyBase) {
  if (!text) return text;
  let out = text.split(UPSTREAM_ORIGIN).join(proxyBase);
  out = out.split(UPSTREAM_WS_ORIGIN).join(proxyBase.replace(/^https:/, 'wss:'));
  return out;
}

function upstreamRequestHeaders(req, options) {
  const { identity, proxyBase } = options;
  const headers = {};
  for (const [name, value] of Object.entries(req.headers)) {
    if (value === undefined) continue;
    const lower = name.toLowerCase();
    if (lower === 'host') continue;
    if (lower === 'origin') { headers.origin = rewriteOriginToUpstream(Array.isArray(value) ? value[0] : value); continue; }
    if (lower === 'referer') { headers.referer = rewriteRefererToUpstream(Array.isArray(value) ? value[0] : value, proxyBase); continue; }
    if (lower === 'connection' || lower === 'proxy-connection' || lower === 'keep-alive' || lower === 'transfer-encoding' || lower === 'upgrade') continue;
    headers[lower] = value;
  }
  headers.host = UPSTREAM.host;
  if (identity) {
    headers['accept-encoding'] = 'identity';
    delete headers['if-none-match'];
    delete headers['if-modified-since'];
  }

  // Old WebKit (iOS 16.0-16.3) can fail to expose the __Host- CSRF cookie to
  // document.cookie, so the gateway's page-side fetch bootstrap sends POST /api
  // requests without x-dsh-mobile-csrf. The gateway then answers 403 and the
  // mobile UI cannot create sessions or save anything. Restore the header from
  // the cookie for same-origin requests only; cross-origin requests are left
  // untouched so the gateway still rejects them.
  const method = String(req.method || 'GET').toUpperCase();
  const reqUrl = String(req.url || '');
  if (method !== 'GET' && method !== 'HEAD' && method !== 'OPTIONS'
      && reqUrl.startsWith('/api/') && !headers['x-dsh-mobile-csrf']
      && isSameProxyOrigin(req, req.headers.origin)) {
    const cookieHeader = String(req.headers.cookie || '');
    const csrf = readCookieValue(cookieHeader, '__Host-dsh_ma_csrf') || readCookieValue(cookieHeader, 'dsh_ma_csrf');
    if (csrf) {
      headers['x-dsh-mobile-csrf'] = csrf;
      options.csrfInjected = true;
    }
  }
  return headers;
}

function isSameProxyOrigin(req, origin) {
  if (origin === undefined) return true;
  try {
    const incoming = new URL(String(origin));
    const hostUrl = new URL('https://' + ((req.headers && req.headers.host) || (UPSTREAM.hostname + ':' + LISTEN_PORT)));
    return incoming.protocol === 'https:' && Number(incoming.port || 443) === LISTEN_PORT && incoming.hostname === hostUrl.hostname;
  } catch (_) {
    return false;
  }
}

function readCookieValue(header, name) {
  if (!header) return '';
  const prefix = name + '=';
  for (const part of header.split(';')) {
    const item = part.trim();
    if (item.startsWith(prefix)) return item.slice(prefix.length);
  }
  return '';
}

function sanitizedResponseHeaders(upHeaders, removeBodyHeaders) {
  const headers = {};
  const drop = new Set(['connection', 'keep-alive', 'proxy-authenticate', 'proxy-authorization', 'te', 'trailer', 'transfer-encoding', 'upgrade']);
  for (const [name, value] of Object.entries(upHeaders)) {
    if (value === undefined) continue;
    const lower = name.toLowerCase();
    if (drop.has(lower)) continue;
    if (removeBodyHeaders && (lower === 'content-length' || lower === 'content-encoding' || lower === 'etag' || lower === 'content-md5')) continue;
    headers[lower] = value;
  }
  return headers;
}

// ---------- JS detection / transform ----------

function isJavaScriptRequest(reqUrl) {
  if (!reqUrl) return false;
  if (/\.js\.map(?:$|[,?&])/i.test(reqUrl)) return false;
  return /\.js(?:$|[,?&])/i.test(reqUrl);
}

function isTextLikeRequest(req, reqUrl) {
  if (isJavaScriptRequest(reqUrl)) return true;
  const pathname = (reqUrl || '').split('?')[0];
  if (pathname === '/' || pathname === '/index.html') return true;
  if (pathname.startsWith('/mobile-access/pair')) return true;
  if (pathname.endsWith('.css')) return true;
  return String(req.headers.accept || '').toLowerCase().includes('text/html');
}

function findRegExpCallReplacements(ast) {
  const ranges = [];
  const stack = [ast];
  while (stack.length) {
    const node = stack.pop();
    if (!node || typeof node !== 'object') continue;
    if (node.type === 'NewExpression' && node.callee && node.callee.type === 'Identifier' && node.callee.name === 'RegExp') {
      const arg = node.arguments && node.arguments[0];
      let pattern = null;
      if (arg && arg.type === 'Literal' && typeof arg.value === 'string') pattern = arg.value;
      else if (arg && arg.type === 'TemplateLiteral' && arg.expressions.length === 0 && arg.quasis.length === 1) pattern = arg.quasis[0].value.cooked;
      if (pattern && (pattern.includes('(?<=') || pattern.includes('(?<!'))) ranges.push({ start: node.callee.start, end: node.callee.end });
    }
    for (const key of Object.keys(node)) {
      if (key === 'loc' || key === 'start' || key === 'end') continue;
      const value = node[key];
      if (Array.isArray(value)) {
        for (const child of value) if (child && typeof child.type === 'string') stack.push(child);
      } else if (value && typeof value.type === 'string') stack.push(value);
    }
  }
  return ranges;
}

function parseTransformedJS(code) {
  let ast = null;
  let sourceType = 'module';
  try { ast = acorn.parse(code, { ecmaVersion: 'latest', sourceType: 'module', allowHashBang: true }); }
  catch (_) {
    sourceType = 'script';
    try { ast = acorn.parse(code, { ecmaVersion: 'latest', sourceType: 'script', allowHashBang: true }); }
    catch (_) { return null; }
  }
  return { ast, sourceType };
}

function directiveInsertOffset(ast, code) {
  let offset = 0;
  if (!ast || !Array.isArray(ast.body)) return offset;
  for (const stmt of ast.body) {
    if (stmt.type === 'ExpressionStatement' && stmt.expression && stmt.expression.type === 'Literal' && typeof stmt.expression.value === 'string') offset = stmt.end;
    else break;
  }
  return offset;
}

function applyRegExpWrapping(code) {
  const parsed = parseTransformedJS(code);
  if (!parsed) return { code, replacements: 0 };
  const ranges = findRegExpCallReplacements(parsed.ast);
  if (ranges.length === 0) return { code, replacements: 0 };
  ranges.sort((a, b) => b.start - a.start);
  let updated = code;
  for (const range of ranges) updated = updated.slice(0, range.start) + '__dshCompatRegExp' + updated.slice(range.end);
  const offset = directiveInsertOffset(parsed.ast, updated);
  updated = updated.slice(0, offset) + '\n' + HELPER_SOURCE + '\n' + updated.slice(offset);
  return { code: updated, replacements: ranges.length };
}

const transformCache = new Map();

async function transformJS(source, label) {
  const hash = crypto.createHash('sha256').update(source).digest('hex');
  const cached = transformCache.get(hash);
  if (cached) { transformCache.delete(hash); transformCache.set(hash, cached); return cached; }
  const started = Date.now();
  // Keep identifiers intact (plugin code can inspect function/class names) but emit compact code.
  // Pretty-printed transforms inflate the mobile-boot bundles by ~30 percent, which is costly to
  // parse and retain on an old iPhone; whitespace+syntax minification keeps the payload near the
  // original size.
  const lowered = await esbuild.transform(source, {
    target: JS_TARGET,
    loader: 'js',
    minifyWhitespace: true,
    minifySyntax: true,
    minifyIdentifiers: false,
    legalComments: 'none',
    logLevel: 'silent',
  });
  const wrapped = applyRegExpWrapping(lowered.code);
  const result = { code: wrapped.code, replacements: wrapped.replacements, ms: Date.now() - started };
  transformCache.set(hash, result);
  while (transformCache.size > CACHE_LIMIT) transformCache.delete(transformCache.keys().next().value);
  log('transform ' + label + ' ' + source.length + '->' + result.code.length + ' bytes, regexp=' + result.replacements + ', ' + result.ms + 'ms');
  return result;
}

function collectBody(stream, limit) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let bytes = 0;
    stream.on('data', (chunk) => {
      bytes += chunk.length;
      if (bytes > limit) { reject(new Error('body limit exceeded')); stream.destroy(); return; }
      chunks.push(chunk);
    });
    stream.on('end', () => resolve(Buffer.concat(chunks)));
    stream.on('error', reject);
  });
}

// ---------- HTTP proxy ----------

const upstreamAgent = new https.Agent({ keepAlive: true, maxSockets: 16, rejectUnauthorized: false });

async function handleRequest(req, res) {
  const started = Date.now();
  const reqUrl = req.url || '/';
  const proxyBase = proxyBaseOf(req);
  let parsedUrl;
  try { parsedUrl = new URL(reqUrl, 'https://proxy.local'); }
  catch (_) { res.writeHead(400, { 'content-type': 'text/plain' }); res.end('bad request'); return; }

  if (parsedUrl.pathname === '/__dsh_compat_proxy__/health') {
    const payload = JSON.stringify({
      ok: true, service: 'dsh-mobile-compat-proxy', version: 1, minWebKit: 'iOS 16.4',
      upstreamOrigin: UPSTREAM_ORIGIN, transforms: ['class-static-blocks', 'regex-lookbehind', 'csrf-header-fallback', 'url-canparse-parse'], target: JS_TARGET,
    });
    res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'content-length': Buffer.byteLength(payload), 'cache-control': 'no-store' });
    res.end(payload);
    return;
  }

  const wantsJS = isJavaScriptRequest(reqUrl);
  const textLike = isTextLikeRequest(req, reqUrl);
  const headers = upstreamRequestHeaders(req, { identity: textLike, proxyBase });
  const method = req.method || 'GET';
  if (wantsJS) headers.accept = 'text/javascript, application/javascript, */*;q=0.1';

  const upstreamReq = https.request({
    hostname: UPSTREAM.hostname,
    port: UPSTREAM_PORT,
    path: reqUrl,
    method,
    headers,
    rejectUnauthorized: false,
    agent: upstreamAgent,
  }, async (upstreamRes) => {
    const status = upstreamRes.statusCode || 502;
    const contentType = String(upstreamRes.headers['content-type'] || '').toLowerCase();
    const encoded = upstreamRes.headers['content-encoding'];
    const canTransformJS = wantsJS && status === 200 && !encoded && method !== 'HEAD' && contentType.includes('javascript');
    const canTransformText = !canTransformJS && textLike && status === 200 && !encoded && method !== 'HEAD' && /^\s*(text\/(html|css))/.test(contentType);
    try {
      if (canTransformJS) {
        const original = await collectBody(upstreamRes, MAX_JS_BYTES);
        let sourceText = original.toString('utf8');
        if (parsedUrl.pathname.startsWith('/mobile-access/compat-')) {
          // The gateway's compat bootstrap runs before every application module.
          sourceText = POLYFILL_SOURCE + '\n' + sourceText;
        }
        let transformed;
        try {
          transformed = await transformJS(sourceText, parsedUrl.pathname + parsedUrl.search);
        } catch (error) {
          log('transform failed ' + parsedUrl.pathname + ': ' + String(error && error.message || error).slice(0, 200));
          transformed = { code: sourceText, replacements: 0, ms: 0 };
        }
        const out = Buffer.from(rewriteTextOrigins(transformed.code, proxyBase), 'utf8');
        const responseHeaders = sanitizedResponseHeaders(upstreamRes.headers, true);
        responseHeaders['content-length'] = String(out.length);
        responseHeaders['cache-control'] = 'no-cache';
        responseHeaders['x-dsh-compat-transform'] = '1';
        if (!responseHeaders['content-type']) responseHeaders['content-type'] = 'text/javascript; charset=utf-8';
        res.writeHead(status, responseHeaders);
        res.end(out);
        return;
      }
      if (canTransformText) {
        const original = await collectBody(upstreamRes, MAX_TEXT_BYTES);
        const out = Buffer.from(rewriteTextOrigins(original.toString('utf8'), proxyBase), 'utf8');
        const responseHeaders = sanitizedResponseHeaders(upstreamRes.headers, true);
        responseHeaders['content-length'] = String(out.length);
        if (responseHeaders['location']) responseHeaders['location'] = rewriteLocationToProxy(String(responseHeaders['location']), proxyBase);
        if (!responseHeaders['content-type']) responseHeaders['content-type'] = contentType || 'text/plain; charset=utf-8';
        res.writeHead(status, responseHeaders);
        res.end(out);
        return;
      }
      // Streaming pass-through.
      const responseHeaders = sanitizedResponseHeaders(upstreamRes.headers, false);
      if (responseHeaders['location']) responseHeaders['location'] = rewriteLocationToProxy(String(responseHeaders['location']), proxyBase);
      res.writeHead(status, responseHeaders);
      upstreamRes.pipe(res);
      upstreamRes.on('error', () => { try { res.destroy(); } catch (_) {} });
    } catch (error) {
      log('response error ' + parsedUrl.pathname + ': ' + String(error && error.message || error).slice(0, 200));
      if (!res.headersSent) { res.writeHead(502, { 'content-type': 'text/plain; charset=utf-8' }); res.end('upstream response error'); }
      else { try { res.destroy(); } catch (_) {} }
    }
  });

  upstreamReq.on('error', (error) => {
    log('upstream error ' + method + ' ' + parsedUrl.pathname + ': ' + String(error && error.message || error).slice(0, 200));
    if (!res.headersSent) { res.writeHead(502, { 'content-type': 'text/plain; charset=utf-8' }); res.end('upstream unavailable'); }
    else { try { res.destroy(); } catch (_) {} }
  });
  req.on('aborted', () => upstreamReq.destroy());
  req.pipe(upstreamReq);
  res.on('finish', () => {
    if (process.env.DSH_COMPAT_LOG_REQUESTS === '1') log(method + ' ' + parsedUrl.pathname + ' ' + res.statusCode + ' ' + (Date.now() - started) + 'ms');
  });
}

// ---------- WebSocket pass-through ----------

function buildUpgradeRequest(req) {
  const proxyBase = proxyBaseOf(req);
  const lines = [];
  const raw = req.rawHeaders || [];
  let hasHost = false;
  let hasOrigin = false;
  for (let i = 0; i < raw.length; i += 2) {
    const name = raw[i];
    let value = raw[i + 1];
    const lower = String(name).toLowerCase();
    if (lower === 'host') { value = UPSTREAM.host; hasHost = true; }
    else if (lower === 'origin') { value = rewriteOriginToUpstream(value); hasOrigin = true; }
    else if (lower === 'referer') value = rewriteRefererToUpstream(value, proxyBase);
    else if (lower === 'proxy-connection') continue;
    lines.push(name + ': ' + value);
  }
  if (!hasHost) lines.push('Host: ' + UPSTREAM.host);
  // URLSessionWebSocketTask can omit a custom Origin header (and WKWebView's own
  // upgrade path would not carry the proxy origin); the gateway rejects upgrades
  // without the exact gateway Origin. This proxy is already same-origin trusted,
  // so restore the upstream origin when the client did not send one. A foreign
  // Origin that IS present stays untouched and is rejected by the gateway.
  if (!hasOrigin) lines.push('Origin: ' + UPSTREAM_ORIGIN);
  return req.method + ' ' + (req.url || '/') + ' HTTP/1.1\r\n' + lines.join('\r\n') + '\r\n\r\n';
}

function handleUpgrade(req, clientSocket, head) {
  const upstream = tls.connect({ host: UPSTREAM.hostname, port: UPSTREAM_PORT, rejectUnauthorized: false, servername: /^[0-9.]+$/.test(UPSTREAM.hostname) || UPSTREAM.hostname.includes(':') ? undefined : UPSTREAM.hostname });
  const pathLabel = String(req.url || '/').split('?')[0];
  const rawNames = [];
  for (let i = 0; i < (req.rawHeaders || []).length; i += 2) rawNames.push(String(req.rawHeaders[i]).toLowerCase());
  const hasOrigin = rawNames.includes('origin');
  const hasCookie = rawNames.includes('cookie');
  const hasCapabilities = rawNames.includes('x-dsh-mobile-capabilities');
  const userAgent = String(req.headers['user-agent'] || '').slice(0, 80);
  let connected = false;
  let handshakeBuffer = Buffer.alloc(0);
  let handshakeLogged = false;
  let upstreamToClient = 0;
  let clientToUpstream = 0;
  let closeLogged = false;
  const logClose = (who) => {
    if (closeLogged) return;
    closeLogged = true;
    log('upgrade closed ' + who + ' ' + pathLabel + ' clientToUpstream=' + clientToUpstream + ' upstreamToClient=' + upstreamToClient);
  };
  upstream.on('data', (chunk) => {
    upstreamToClient += chunk.length;
    if (!handshakeLogged) {
      handshakeBuffer = Buffer.concat([handshakeBuffer, chunk]);
      const end = handshakeBuffer.indexOf('\r\n\r\n');
      if (end !== -1 || handshakeBuffer.length > 65536) {
        const headText = handshakeBuffer.slice(0, end === -1 ? 1024 : end).toString('latin1');
        const statusLine = headText.split('\r\n')[0];
        log('upgrade upstream response ' + pathLabel + ' origin=' + hasOrigin + ' cookie=' + hasCookie + ' caps=' + hasCapabilities + ' ua="' + userAgent + '" -> ' + statusLine);
        handshakeLogged = true;
        handshakeBuffer = Buffer.alloc(0);
      }
    }
  });
  clientSocket.on('data', (chunk) => { clientToUpstream += chunk.length; });
  upstream.on('secureConnect', () => {
    connected = true;
    upstream.write(Buffer.from(buildUpgradeRequest(req), 'latin1'));
    if (head && head.length) upstream.write(head);
    upstream.pipe(clientSocket);
    clientSocket.pipe(upstream);
    log('upgrade start ' + pathLabel + ' origin=' + hasOrigin + ' cookie=' + hasCookie + ' caps=' + hasCapabilities + ' ua="' + userAgent + '"');
  });
  upstream.on('error', (error) => {
    log('upgrade upstream error: ' + String(error && error.message || error).slice(0, 200));
    try { clientSocket.destroy(); } catch (_) {}
  });
  clientSocket.on('error', () => { try { upstream.destroy(); } catch (_) {} });
  clientSocket.on('close', () => { logClose('client'); if (connected) upstream.end(); });
  upstream.on('close', () => { logClose('upstream'); if (connected) clientSocket.end(); });
}

// ---------- bootstrap ----------

let tlsOptions;
try { tlsOptions = loadTLS(); }
catch (error) {
  console.error('Cannot load gateway TLS key/cert from ' + TLS_DIR + ': ' + error.message);
  process.exit(1);
}

const server = https.createServer({ ...tlsOptions, minVersion: 'TLSv1.2' }, (req, res) => {
  handleRequest(req, res).catch((error) => {
    log('request handler error: ' + String(error && error.stack || error).slice(0, 300));
    try { if (!res.headersSent) { res.writeHead(500); res.end(); } else res.destroy(); } catch (_) {}
  });
});
server.on('upgrade', handleUpgrade);
server.on('tlsClientError', (error) => { if (process.env.DSH_COMPAT_LOG_TLS === '1') log('tls client error: ' + String(error && error.message || error).slice(0, 120)); });
server.on('error', (error) => { console.error('proxy server error: ' + error.message); log('server error: ' + error.message); });
server.listen(LISTEN_PORT, LISTEN_HOST, () => {
  log('DSH compat proxy listening on https://' + LISTEN_HOST + ':' + LISTEN_PORT + ' -> ' + UPSTREAM_ORIGIN + ' (target ' + JS_TARGET + ')');
});

try {
  fs.watch(TLS_DIR, { persistent: false }, () => {
    setTimeout(() => {
      try { server.setSecureContext(loadTLS()); log('reloaded TLS certificate/key'); }
      catch (error) { log('TLS reload failed: ' + String(error && error.message || error).slice(0, 160)); }
    }, 200);
  });
} catch (_) {}
