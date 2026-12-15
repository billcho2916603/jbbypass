# DSH 移动网关协议与 iOS 实现说明

本文记录 iOS 客户端所依据的配对、信任、会话、网页桥接与 WebSocket 机制。内容来自对 Android APK **v0.8.9**（`io.github.sayach.dshmobile`，versionCode 102）的反编译、对电脑端 **dsh-mobile 0.8.11** 插件源码（由 `lib/index.mjs.map` / `client.js.map` 还原）的核对，以及对本机正在运行的局域网网关的协议冒烟验证。

> 所有令牌、私钥与配对码均不会写入客户端源码或本文档。验证用的测试设备已在验证结束后从电脑端撤销。

---

## 1. Android App 的实现逻辑（对照）

Android 版不是另一套 DSH 前端，而是一个**已认证 WebView 壳**：

1. 原生界面扫描二维码 / 粘贴链接 / 手动输入 App 密钥，得到电脑地址、一次性配对码和实例身份。
2. 通过 `/mobile-access/ca.cer` 获取私有 CA 证书，校验它的 **SHA-256(DER) 指纹等于 `instanceId`**，随后把该 CA 作为精确 Origin 的信任锚（不安装到系统）。
3. 调用 `POST /mobile-access/auth/native-pair` 换取长期 `deviceToken` 与短期 `sessionToken` / `csrfToken`。
4. 把短期会话写入 WebView Cookie（`__Host-dsh_ma_session`、`dsh_ma_session` 及对应 CSRF Cookie），然后打开 `https://电脑地址/`，加载由 dsh-mobile 网关代理并注入移动布局的真实 DSH 页面。
5. 页面发生 401/403 或断线时，网页客户端调用 `window.__DSH_MOBILE_NATIVE__.invoke('auth.renew')`；原生端用 `deviceToken` 调 `native-renew`，安装新 Cookie 后才回应 `{renewed:true}`，网页随后调用 `connection.reconnect()`。
6. 原生能力通过受限 JS Bridge 暴露：文件/相机/剪贴板/分享/通知/页面缩放/切换电脑等。Android 0.8.9 注入的桥接脚本见 APK 内 `defpackage.gd` 的解码字符串；协议端点见 `defpackage.p`、`p5.cf`、`l3.m`。

Android 的 `PairingKey` 规则：

- `^dsh([12])\.([a-f0-9]{64})\.([A-Za-z0-9_-]{43})$`
- `dsh2.` 表示必须固定私有 CA（远程自签/私有 CA 入口）；`dsh1.` 用于局域网/发现入口。
- 配对链接片段只接受：
  - `instance=<64 hex>&token=<43 base64url>`（局域网扫码）
  - `key=dsh2.<64 hex>.<43 base64url>`（远程扫码）
- 链接路径必须精确为 `/mobile-access/pair`，仅 `https`，禁止 userinfo 与 query。

---

## 2. 配对与身份

### 2.1 配对链接与密钥

| 形式 | 示例 | iOS 处理 |
| --- | --- | --- |
| 局域网/私有 CA 二维码链接 | `https://192.168.1.10:3443/mobile-access/pair#instance=<hex64>&token=<tok43>` | 解析 origin/host/port/token/instanceId；优先获取并固定 CA |
| 远程私有 CA 二维码链接 | `https://example.trycloudflare.com/mobile-access/pair#key=dsh2.<hex64>.<tok43>` | 必须获取并固定 CA；CA 缺失即失败 |
| App 密钥 + 手动地址 | `dsh1.<hex64>.<tok43>` 或 `dsh2.<hex64>.<tok43>` | 地址必须为 `https://`；`dsh2` 强制私有 CA |
| 43 位配对码 + 手动地址 | `<tok43>` | 仅使用系统 HTTPS 信任（无 `instanceId` 可校验私有 CA，故不做引导固定）；地址须为受系统信任的 HTTPS，不适用于自签局域网地址 |

iOS 还兼容 `#key=dsh1...` 片段与公网 CA 入口的 `#instance=...&token=...` 链接。后者在 `/ca.cer` 返回 404 时使用系统 HTTPS 信任。只有“裸 43 位配对码 + 手动地址”没有 `instanceId` 可用于核验私有 CA，因此该路径不执行引导固定，只接受系统信任的 HTTPS。

### 2.2 协议端点

所有原生写请求都需要：

```http
Content-Type: application/json
Origin: <origin>
x-dsh-mobile-capabilities: installation-id
```

缺少 `Origin` 会被网关以 `403 {"error":"forbidden"}` 驳回（已实测）。

| 方法与路径 | 请求体 | 成功响应 |
| --- | --- | --- |
| `GET /mobile-access/ca.cer` | 无（无凭据；TLS 采用仅本次的引导连接） | `200 application/pkix-cert`，DER 证书；公网 CA 入口返回 404 |
| `GET /mobile-access/health` | 无 | `{"ok":true}` |
| `GET /mobile-access/metadata` | 无 | `{"version":1,"pluginVersion":"0.8.11","minimumAndroidAppVersion":"0.2.2","discoveryProtocol":1}` 等 |
| `POST /mobile-access/auth/native-pair` | `{"token":"<43>","label":"设备名"}`（`201`） | `instanceId, installationId?, deviceId, deviceToken, deviceExpiresAt, sessionToken, csrfToken, sessionExpiresAt` |
| `POST /mobile-access/auth/native-renew` | `{"deviceToken":"..."}` | `instanceId, installationId?, deviceId, sessionToken, csrfToken, sessionExpiresAt` |
| `POST /mobile-access/auth/native-probe` | `{"deviceToken":"..."}` | `instanceId, installationId?, deviceId, deviceExpiresAt` |

说明：

- `installationId` 仅在请求带 `x-dsh-mobile-capabilities: installation-id` 时返回，用于识别“同一台电脑的不同入口”。
- 时间为 JavaScript 毫秒时间戳。
- `deviceId` 为 32 位十六进制；`instanceId` 为 64 位十六进制（CA 的 SHA-256 指纹）；`deviceToken` / `sessionToken` / `csrfToken` 为 43 位 base64url 不透明令牌。
- 配对码一次性有效，默认 2 分钟；配对或重新生成即替换旧窗口。
- 常见错误：`authentication_failed`（401，码错/过期/设备已不在列表）、`device_revoked` / `device_expired`、`source_network_untrusted`（403，来源网段不在信任范围）、`device_limit`（409）、`rate_limited`（429）、`forbidden`（403）。
- 设备从电脑端移除后，`native-probe` 返回 `401 authentication_failed`（实测）。

### 2.3 私有 CA 固定流程

1. iOS 用临时引导代理请求 `GET /mobile-access/ca.cer`：只允许同 host/port，不携带任何令牌或 Cookie。该请求接受任意服务器证书，因为此时尚未建立信任。
2. 读取 DER 字节，计算 `SHA-256(DER)`：
   - 若链接带 `instanceId`，指纹必须完全一致，否则报 `ca_fingerprint_mismatch`，**不继续配对**。
   - 无期望指纹的裸码路径不进入引导固定（见 2.1）。
3. 验证 Security 框架能将该证书作为锚点，保存 DER（整体存入 Keychain 的设备记录）。
4. 之后的 `native-pair` 使用仅信任该 CA 的 `URLSession`；`native-pair` 返回的 `instanceId` 还必须等于链接/CA 指纹。
5. 后续 `native-renew`、`native-probe`、WKWebView 的 HTTPS 挑战以及原生 WebSocket 挑战均只信任该 CA，并做主机名、有效期和链验证（`SecTrustSetAnchorCertificatesOnly(true)` + SSL policy）。
6. `/ca.cer` 返回 404 时：`dsh2` 直接失败；其余使用系统 HTTPS 信任。配对响应中的 `instanceId` 仍必须与链接中的一致。

固定是**按设备记录保存**的，不会写入系统描述文件，也不扩大信任到其他主机；等待同一 CA 续签的叶证书无需重新配对。

---

## 3. 会话 Cookie 与续期

TLS 网关使用四枚 Cookie（由 `browser-auth-cookies.ts` 定义）：

| Cookie | 值 | 标志 |
| --- | --- | --- |
| `dsh_ma_session` | `sessionToken` | Path=/; Secure; HttpOnly; SameSite=Strict |
| `__Host-dsh_ma_session` | `sessionToken` | 同上，host-only |
| `dsh_ma_csrf` | `csrfToken` | Path=/; Secure; SameSite=Strict（JS 可读） |
| `__Host-dsh_ma_csrf` | `csrfToken` | 同上，host-only |

- 网关按请求里是否存在 `__Host-dsh_ma_session` 选择读取 host 版还是普通版；页面启动时也按同一规则选择 CSRF Cookie 名称。因此 iOS 同时安装四枚，保证任意一种被 WebKit 接受时另一组仍可用。
- 页面内写请求由注入的 fetch 包装读取 CSRF Cookie 并附加 `x-dsh-mobile-csrf`；原生写请求不依赖 CSRF，但必须带 `Origin`。
- 续期语义：原生端必须**先完成** `native-renew` 并把新 Cookie 写入 `WKHTTPCookieStore`，再回复 JS `{renewed:true}`；JS 收到后才调用 `connection.reconnect()`。
- iOS 的 `SessionRenewer` 对同一设备合并并发续期请求，避免多个 401 / 桥接调用同时消耗限流额度。
- 若主框架被重定向到 `/mobile-access/login` 或 `/mobile-access/pair`，iOS 会取消展示登录表单，自动调用一次（最多两次）续期并重新加载原入口。

已实测（本机网关）：仅带 `__Host-dsh_ma_session` 访问 `/` 返回 200；无 Cookie 返回 302；native-renew 后新会话令牌可立即使用；native-pair 使用 `installation-id` 能力时返回 `installationId`。

---

## 4. 局域网发现

电脑端 dsh-mobile 网关发布：

- **Bonjour/mDNS**：服务类型 `_dsh-mobile._tcp`，TXT：
  `deviceName`、`origin`（例如 `https://192.168.x.x:3443`）、`instanceId`、`protocol=1`。
- **UDP 广播**：端口 `3443`，查询报文 `DSH_MOBILE_DISCOVER_V1`，响应为 JSON：
  `{"deviceName","origin","port","protocol","instanceId"}`。

iOS 版使用 `NWBrowser` 浏览 `_dsh-mobile._tcp` 展示同网电脑地址；发现只提供地址元数据，**不可替代一次性配对密钥**。Android 额外做 UDP 广播与私有 /24 主动探测，iOS 首版未实现，可用扫码、粘贴链接或手动地址覆盖。

Info.plist 需要 `NSBonjourServices = _dsh-mobile._tcp` 与 `NSLocalNetworkUsageDescription`。

---

## 5. 网页桥接协议（`dshMobileNative`）

### 5.1 注入与传输

`Resources/bridge.js` 在 `atDocumentStart` 注入主框架，先建立 iOS 传输壳：

```js
window.dshMobileNative = {
  onmessage: null,
  postMessage(raw) { window.webkit.messageHandlers.dshMobileNative.postMessage(String(raw)); }
};
```

随后定义 `window.__DSH_MOBILE_NATIVE__`（与 dsh-mobile 网页客户端约定一致）：

- `capabilities(): Promise<string[]>`
- `invoke(action, input?, options?): Promise<unknown>`

JS → 原生：`{"version":1,"requestId":"...","action":"...","input":{...}}`（上限 1 MiB）。
原生 → JS：`{"requestId":"...","ok":true,"value":...}` 或 `{"requestId":"...","ok":false,"code":"...","message":"..."}`（编码上限 12 MiB）。
原生通过 `window.dshMobileNative.onmessage("<json>") → handleReply` 送回。每个入站消息都校验：消息名、精确顶层 Origin（scheme/host/port）、主框架、1 MiB 上限。

事件消息无 `requestId`：

| 事件 | 方向 | 说明 |
| --- | --- | --- |
| `keyboard.subscribe` | JS → 原生 | 订阅键盘状态 |
| `keyboard.state` | 原生 → JS | `{imeVisible, noHardwareKeyboard}`；iOS 在软键盘显示/隐藏时推送 |
| `auth.renew.cancel` | JS → 原生 | 取消对应请求的回复（共享中的续期仍可完成，只是不再回包） |
| `page.background` | JS → 原生 | `{red,green,blue}`，iOS 用作 WKWebView 过滚动底色 |
| `page.scroll` | JS → 原生 | 方向；iOS 忽略 |
| `dsh-mobile-native-ready` | 页面 DOM 事件 | 桥接对象就绪 |

### 5.2 iOS 声明的能力

```
files.pick, camera.capture, share, files.share,
clipboard.read, clipboard.write, auth.renew,
notification.notify, notification.settings,
mobile.switch-computer,
mobile.display-scale.get, mobile.display-scale.set
```

与 Android 的差异：iOS **不声明** `notification.background.get/set` 与 `files.save`。iOS 无 Android 的 `dataSync` 前台常驻服务；不声明 background 能力后，网页客户端按其兼容逻辑回退为页面存活期间调用 `notification.notify`，由 App 发本地通知（点击可携带 `/?dsh-session=...` 路由回到对应会话）。

| Action | 输入 | 返回 / 行为 |
| --- | --- | --- |
| `files.pick` | 可选 `accept`（字符串或数组）、`mimeType(s)`、`types` | UIDocumentPicker（复制到沙盒），返回单个 `{base64,name,type}`；原始文件 ≤ 8 MiB |
| `camera.capture` | `{}` | UIImagePickerController 拍照，压缩为 JPEG（≤ 8 MiB），返回文件对象；无相机 `unavailable` |
| `share` | `{text?, url?, title?, base64?, name?, type?, files?}` | UIActivityViewController；返回 `{ok:true}` |
| `files.share` | 同上 | 将 base64 文件落到临时目录后分享 |
| `clipboard.read` | `{}` | `{text}`（≤ 256 KiB） |
| `clipboard.write` | `{text}` | `{ok:true}`（≤ 256 KiB） |
| `auth.renew` | `{}`，JS 可传 `AbortSignal` | `native-renew` + 安装 Cookie，返回 `{renewed:true}`；凭据错误保留 code（`authentication_failed` 等） |
| `notification.notify` | `{title, body, tag?, navigate?}` | 请求授权并投递本地通知；权限被驳回时 `permission_denied` |
| `notification.settings` | `{}` | 未决定则请求权限；权限已关闭则打开系统设置；返回 `{ok, granted}` |
| `mobile.switch-computer` | `{}` | 回包后回到设备列表 |
| `mobile.display-scale.get` | `{}` | `{percent,minPercent:80,maxPercent:125}` |
| `mobile.display-scale.set` | `{percent}`（80–125 整数） | 设置 `WKWebView.pageZoom = percent/100` 并持久化 |
| `device.revoked` | 未宣传；网页收到撤销 SSE 后调用 | 标记设备失效、回包并返回设备列表 |

文件/相机操作串行；重复调用返回 `busy`；取消返回 `cancelled`。

---

## 6. WebSocket：为什么 iOS 需要原生桥接

WKWebView 有一个关键限制：**`WKNavigationDelegate.webView(_:didReceive:completionHandler:)` 的服务器信任覆盖不适用于 WebSocket 连接**（Apple DTS 工程师在 Apple Developer Forums 明确说明，radar r. 25491679）。因此仅靠 WKWebView 的代理覆盖，私有 CA 的局域网/自建入口会出现页面 HTML 可以加载、但 `wss://.../api/remote.mux` 等实时连接全部失败的情况。

iOS 方案：

1. `Resources/websocket-shim.js` 在页面脚本运行前把主框架的 `window.WebSocket` 替换为兼容实现（保留原构造器为 `__DSH_IOS_ORIGINAL_WEBSOCKET__`）。
2. `new WebSocket(url, protocols?)` → `webkit.messageHandlers.dshWebSocket`，消息为
   `{op:"open"|"send"|"close", id, url?, protocols?, kind?, data?, code?, reason?}`。
3. 原生 `NativeWebSocketBridge` 用 `URLSessionWebSocketTask` 建立连接：
   - 仅允许 `wss://`，host + effective port 必须与已配对 Origin 完全一致（不是开放代理）。
   - 使用与 HTTPS 相同的私有 CA 固定 / 系统信任校验（`URLSessionWebSocketDelegate` 的任务级挑战）。
   - 手动附加 `Origin: <已配对 origin>` 与当前设备四枚会话 Cookie（含续期后的新令牌）。
   - 不接受重定向；不发送页面提供的任意请求头。
   - 最大接收消息 16 MiB。
4. 原生 → JS 通过 `window.__DSH_IOS_WEBSOCKET__._nativeMessage(json)` 回送 `open / message(text|binary base64) / error / close(code,reason,wasClean)`。
5. 主框架发生新导航/刷新时先关闭所有旧 Socket；页面内 SPA 导航保持连接。JS 侧断线重连会重新创建 `WebSocket`，自然拿到续期后的 Cookie。

JS 垫片支持：`readyState`、`url`、`protocol`、`extensions`、`binaryType`（`blob`/`arraybuffer`）、`send(string|ArrayBuffer|TypedArray|Blob)`、`close(code,reason)`、`addEventListener/removeEventListener`（含 `once`）、`onopen/onmessage/onerror/onclose`、标准常量、文本与二进制消息。

网关允许的 WebSocket 路径（`WS_PATHS` + 经管理员批准的插件路径）包括 `/api/events.mux`、`/api/events.host`、`/api/remote.mux`、`/sidebar/ws/terminal`。实测：

- `wss://192.168.x.x:3443/api/remote.mux` 带正确 `Origin` 与 Cookie：握手 101 成功，客户端 `close(1000)` 正常收到 1000；
- 不带 `Origin`：HTTP 403；
- 页面 bundle 中确认 DSH 的 `RemoteStreamMuxClient` 以 `new WebSocket(remoteStreamUrl())` 建立 `/api/remote.mux`，只收发 JSON 文本帧。

该垫片只注入主框架；侧栏浏览器 iframe 等第三方子框架仍使用 WebKit 原生 WebSocket 与系统信任。

---

## 7. 导航、下载与媒体策略

- 主框架：只允许精确已配对 Origin 的 `https` 页面、同源 `blob:`（如 PDF 预览）、`about:blank`。外部 `https/mailto/tel/sms` 交给系统打开；`http` 主框架被拦截。
- 子框架：允许 `https/http/about/blob/data`，以支持 DSH 侧栏浏览器标签页；子框架永远拿不到原生桥接（仅主框架 + 精确 Origin）。
- 下载：仅当前精确 Origin 的前台响应，且排除 `/mobile-access/auth/*`；保存到 App 临时目录后弹出系统分享面板。
- WKWebView 的 HTTPS 挑战：仅对已配对的 host+port 使用私有 CA 固定评估；系统信任设备与第三方子框架使用默认系统评估。
- 摄像头/麦克风：`requestMediaCapturePermissionFor` 仅对主框架精确 Origin 授予；Info.plist 声明相机、麦克风用途。
- 标准文件选择器与网页录音由 WKWebView 自身处理；Bridge 的 `files.pick`/`camera.capture` 用于移动扩展的专用入口。
- Info.plist 中 `NSAllowsArbitraryLoadsInWebContent = true` 仅用于允许受信任 DSH 页面内的侧栏浏览器 iframe 访问 `http` 站点；不用于原生 URLSession，主框架也始终要求 `https`。

---

## 8. 密钥链与本地持久化

- 整个设备数组（含 `deviceToken`、短期会话令牌、固定 CA 的 DER）作为一个 `kSecClassGenericPassword` 条目保存：
  - service: `com.yg.dshmobile`
  - account: `paired-devices-v1`
  - `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`，不同步 iCloud。
- 首次安装标记存于 UserDefaults；若检测到全新安装（UserDefaults 无标记但 Keychain 有残留），清除旧条目，避免卸载重装后继承旧凭据。
- 启动偏好（是否直接进入最近电脑）存于 UserDefaults，不含密钥。
- 删除本机设备：移除 Keychain 记录并清理该主机认证 Cookie；不撤销电脑端授权。网页数据（缓存/LocalStorage/Cookie）可单机清理或全部清理；配对令牌保留。
- 电脑端撤销后，页面 SSE 事件触发 `device.revoked` 或下一次 `native-renew/probe` 返回 401，设备标记为“需重新配对”。

---

## 9. 实测记录（已脱敏）

对本机正在运行的网关（`dsh-mobile 0.8.11`，Origin `https://192.168.x.x:3443`，instanceId `<instanceId 前 8 位>…`）执行：

| 检查 | 结果 |
| --- | --- |
| `GET /mobile-access/ca.cer` | 200，`application/pkix-cert`，SHA-256(DER) == `instanceId` |
| `POST native-pair`（带 Origin + installation-id） | 201，字段：`csrfToken, deviceExpiresAt, deviceId, deviceToken, installationId, instanceId, sessionExpiresAt, sessionToken`；instanceId 一致 |
| `POST native-renew` | 200，返回新 sessionToken/csrfToken；`installationId` 保留 |
| `POST native-renew` 不带 Origin | 403 `{"error":"forbidden"}` |
| `POST native-probe` | 200，返回 `deviceExpiresAt, deviceId, installationId, instanceId` |
| 电脑端撤销测试设备后再 probe | 200 revoke；probe 返回 `401 {"error":"authentication_failed"}` |
| 用配对返回的四枚 Cookie 请求 `GET /` | 200 页面；仅 `__Host-dsh_ma_session` 也返回 200；无 Cookie 返回 302 |
| `wss /api/remote.mux`（正确 Origin + Cookie） | 101 握手成功；`close(1000)` 正常返回 1000 |
| `wss /api/remote.mux` 不带 Origin | 403 |

测试设备均在验证后立即调用电脑端设备撤销接口移除。

---

## 10. iOS 首版边界

- 不含 **iroh** 实验传输（需要 Rust/iroh 原生库与专用配对描述符）；请使用局域网、HTTPS 反向代理/隧道或自建私有 CA 入口。
- 不含 Android 式 **后台常驻提醒服务**；本地通知依赖页面仍在运行或后台未被挂起。iOS 主屏幕 Web App 的 Web Push 仍由 Safari/PWA 提供。
- 局域网发现仅使用 Bonjour；没有 Android 的 UDP 广播和 /24 主动探测。
- 未接入 Android 的“同电脑自动切换（局域网 ↔ 远程）”、桌面图标切换、画中画等平台专属功能。同一电脑的多个入口可分别配对并显示在设备列表中。
- 原生配对依赖 `dsh-mobile` 插件提供 `native-pair/native-renew/native-probe` 的版本（Android App 0.8.9 对应的插件代际；本机 0.8.11 已验证）。
- 本仓库在 Windows 上编写；已做 Swift 语法树解析、JS 垫片功能测试、pbxproj 解析与协议实测。最终 Mach-O 编译与签名需在 macOS + Xcode 上完成（见 README 的构建步骤与 GitHub Actions 工作流）。