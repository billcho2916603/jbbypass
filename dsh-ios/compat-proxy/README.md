# DSH Mobile 旧 WebKit 兼容代理

让 **iOS / iPadOS 16.0–16.3**（例如为了保留 TrollStore 而停在 iOS 16.1 的设备）也能打开 DSH 的移动网页界面。

## 原理

DSH 移动页面从 `dsh-mobile 0.8.x` 起使用了两类需要 **Safari 16.4** 才能解析的语法：

- 正则后行断言 `(?<=…)` / `(?<!…)`
- class 静态初始化块 `static { … }`

iOS 16.1 的系统 WebKit 在解析阶段就会抛 `SyntaxError`，页面自身只能显示 `DSH 未能启动 · syntax_error`。App 无法替换系统 WebKit，所以由电脑端代理把脚本降级后再交给手机：

1. 代理监听 `https://0.0.0.0:3444`，使用 DSH 移动网关现有 TLS 证书（`~/.dsh/mobile-access/tls/server-cert.pem` / `server-key.pem`），因此手机端私有 CA 指纹固定继续有效。
2. 对每个 JS 响应执行：
   - `esbuild` 以 `safari16.0` 为目标降级 class static blocks 等语法；
   - 把正则后行断言字面量改成运行时兼容包装 `__dshCompatRegExp`（`compat-regexp.js` 实现，支持 DSH 中实际出现的四种模式：`(?<!\S)`、`(?<=^|\s|\p{P}|\p{S})` 等）；
   - 其它脚本保持原语义，附加 `no-cache`，并按内容哈希缓存转换结果；
   - 转换结果只压缩空白与语法、不改标识符（`minifyWhitespace + minifySyntax`），避免 esbuild 美化输出把首屏脚本膨胀 20–30%，降低旧 iPhone 的解析和内存压力。
3. 请求进入代理时把 `Host`、`Origin`、`Referer` 改写成上游网关（默认 `https://192.168.50.198:3443`）；HTML/CSS/JS 响应里的网关绝对地址改写为代理地址。
4. WebSocket 升级（`wss://…/api/remote.mux` 等）以原始 TLS 隧道透传，同样改写 `Origin`；如果客户端（URLSessionWebSocketTask 等）没有带 `Origin`，代理补上网关 Origin，带错误 Origin 的升级仍会被网关以 403 拦截。每个升级会记录客户端是否带 Origin/Cookie、上游响应状态和双向流量字节数，便于排查。
5. **CSRF 头补齐**：旧 WebKit 下 `document.cookie` 可能不暴露 `__Host-dsh_ma_csrf`，网关页面内的 fetch 包装因此不会附加 `x-dsh-mobile-csrf`，导致新建会话、保存设置等 `POST /api/*` 请求返回 403。代理对**同源** `POST/PUT/PATCH/DELETE /api/*` 请求，在缺少该头时从请求 Cookie 的 `__Host-dsh_ma_csrf`（或 `dsh_ma_csrf`）取值补齐；跨源请求不补齐，仍由网关以 403 拒绝。
6. **URL API 补齐**：Safari 16.0–16.3 缺少 `URL.canParse`（Safari 17 才有）与 `URL.parse`（Safari 18 才有）。DSH 的 Markdown/路径渲染代码会无条件调用 `URL.canParse`，在 iOS 16.1 上抛出 TypeError，表现是**对话里只有「已完成」状态和工具卡片，助手正文文字整段不显示**。代理把 `runtime-polyfills.js` 注入网关最先加载的 `/mobile-access/compat-*.js`，在任何应用模块之前补齐这两个 API。

App v1.2.0 起会在 **iOS < 16.4** 时自动探测 `https://电脑:3444/__dsh_compat_proxy__/health`：

- 探测成功：已配对设备从 3443 自动切到 3444（令牌与 CA 不变），或者新配对直接用 3444；
- 探测失败：App 显示「需要电脑端兼容代理」，可点「重新检测」；
- iOS 16.4+ 继续直连 3443，不经过代理。

## 运行

要求：Node.js 20+（`node:sqlite` 不需要；仅使用标准库 + `esbuild` + `acorn`）。

```bash
cd dsh-ios/compat-proxy
npm install --omit=dev
node proxy.cjs
```

健康检查：

```bash
curl -k https://192.168.50.198:3444/__dsh_compat_proxy__/health
# {"ok":true,"service":"dsh-mobile-compat-proxy", ...}
```

可选环境变量：

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `DSH_COMPAT_HOST` | `0.0.0.0` | 监听地址 |
| `DSH_COMPAT_PORT` | `3444` | 监听端口（App 固定探测 3444） |
| `DSH_COMPAT_UPSTREAM` | `https://192.168.50.198:3443` | 上游 DSH 移动网关地址 |
| `DSH_COMPAT_TLS_DIR` | `~/.dsh/mobile-access/tls` | 网关证书目录 |
| `DSH_COMPAT_LOG_REQUESTS` | 未设置 | 设为 `1` 记录每个请求 |

Windows 上还需要放行入站 TCP 3444（管理员 PowerShell）：

```powershell
New-NetFirewallRule -DisplayName 'DSH Mobile Compat Proxy (TCP 3444)' -Direction Inbound -Protocol TCP -LocalPort 3444 -Action Allow -Profile Any
```

开机自动启动：把本目录复制到 `%USERPROFILE%\.dsh\compat-proxy`，将 `start-proxy.cmd` 加入「启动」文件夹或注册表 `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`，值为 `wscript.exe "…\DSHCompatProxy.vbs"`（无控制台窗口）。

## 验证记录

- `test-regexp.cjs`：针对 DSH 用到的全部四种后行断言模式，对比原生 RegExp 的 `exec / test / match / replace / matchAll / lastIndex` 行为全部一致。
- 经代理实测：`/mobile-access/ca.cer` 返回 200、`native-pair` 经 Origin 改写返回 201、首屏 7 个 JS 全部返回 `x-dsh-compat-transform: 1` 且无静态块/字面量后行断言、`/api/remote.mux` WebSocket 返回 `101 Switching Protocols`。
- CSRF 回归：同源、不带 `x-dsh-mobile-csrf` 头的 `POST /api/settings/describe` 经代理返回 200；同一请求带第三方 `Origin` 时返回 403。`/api/remote.mux` 升级在补齐后继续正常。
- WebSocket Origin 回归：不带 Origin 的升级经代理补 Origin 后返回 101；带代理 Origin 返回 101；带第三方 Origin 返回 403。
- 体积对比：首屏 7 个 JS 的转换输出从约 16.3 MB（美化输出）降到约 13.5 MB（接近原始 13.6 MB）。
- Markdown 正文回归：无头 Chrome 打开同一会话能渲染全部助手正文；删除 Safari 16.1 缺失的 API 集合后正文消失（复现 iOS 现象），加入 URL polyfill 后同一模拟环境正文恢复；仅 `URL.canParse/URL.parse` 缺失即可复现，补齐后恢复。
- 用无头 Chrome 经代理加载页面，DSH 移动界面正常渲染；关闭首次插件须知后，输入 `/` 能正常弹出指令菜单（包含由后行断言正则驱动的 `目标 / goal` 规则），页面没有脚本错误（仅有无害的 CSP base-uri 与本地 HMR ingest 拦截日志）。

## 维护提示

- 如果 DSH 网关监听地址/端口改变，请同步修改 `DSH_COMPAT_UPSTREAM` 与 App 的配对地址；App 的代理探测目前只对默认 3443 端口自动生效。
- 如果网关证书轮换，代理会在文件变化后自动重载 `server-cert.pem` / `server-key.pem`。
- 如果 DSH 未来包含新的非语法 API 依赖，请保持 `dsh-mobile` 自带 `compat.js` 开启；它已覆盖 `Promise.withResolvers`、`Iterator` helpers 与 `AbortSignal.any`。
