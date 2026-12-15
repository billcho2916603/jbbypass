# DSH Mobile for iOS

一个面向 **DeepSeek Harness / dsh-mobile** 的原生 iOS 客户端（SwiftUI + WKWebView），复刻 Android 版 0.8.9 的核心访问逻辑：原生扫码/链接配对、私有 CA 指纹固定、Keychain 凭据存储、短会话自动续期，以及 `dshMobileNative` 网页桥接。

> 它不是另一套 DSH 前端：配对后由 WKWebView 打开电脑端 dsh-mobile 网关提供的已认证 HTTPS 页面，因此自动获得与电脑端一致的 DSH 会话、工作区、插件以及移动布局。

## 已构建产物（GitHub Actions）

- **最新发布页（v1.3.2）**：<https://github.com/billcho2916603/jbbypass/releases/tag/dsh-ios-v1.3.2>
- **直接下载未签名 IPA**：<https://github.com/billcho2916603/jbbypass/releases/download/dsh-ios-v1.3.2/DSHMobile-v1.3.2-unsigned.ipa>
- **成功构建记录**：[Build DSH iOS unsigned IPA #49565987203](https://github.com/billcho2916603/jbbypass/actions/runs/49565987203)（macos-26-intel / Xcode 26.5 / iOS SDK 26.5，arm64，最低 iOS 16.0）
- **IPA 信息**：1,502,491 字节；版本 `1.3.2 (6)`；SHA-256 `6e3f226c0c87d1f0b963bf35e0eaff57e0ecd67226ac986cd9536b99986cbe90`
- **仓库位置**：`dsh-ios/`；自动构建工作流位于仓库根目录 `.github/workflows/build-dsh-ios.yml`
- **旧版本**：<https://github.com/billcho2916603/jbbypass/releases/tag/dsh-ios-v1.3.1>（键盘动画/120Hz/焦点遍历优化）；<https://github.com/billcho2916603/jbbypass/releases/tag/dsh-ios-v1.3.0>（首个键盘修复版）；<https://github.com/billcho2916603/jbbypass/releases/tag/dsh-ios-v1.2.0>（旧 iOS 兼容代理 + URL/CSRF/WebSocket 修复）；<https://github.com/billcho2916603/jbbypass/releases/tag/dsh-ios-v1.1.0>（只显示系统版本提示）
- **NAS 副本（home/DSH-iOS）**：`DSHMobile-v1.3.2-unsigned.ipa`（配套校验文件 `DSHMobile-v1.3.2-unsigned.ipa.sha256`）
- **文件命名与保留约定**：每次传入 NAS 的安装包统一命名为 `DSHMobile-v<版本>-unsigned.ipa`，校验文件同名加 `.sha256`；README 保持原名。NAS 只保留最近两个版本（当前为 v1.3.2 与 v1.3.1），每次上传后运行 `scripts/prune-nas-releases.ps1` 清理旧版本（`powershell -ExecutionPolicy Bypass -File scripts/prune-nas-releases.ps1`）。

> **v1.3.2 新增：长会话键盘聚焦优化**。新会话不卡、长会话点输入框卡，说明瓶颈是 iOS WebKit 聚焦输入框时遍历大量已渲染 DOM。本版在 `pointerdown/touchstart` 时把完全位于会话可视区外的块设为固定外框高度并隐藏其内部子节点，保留可见内容与滚动位置；键盘动画完成或 3 秒兜底后恢复；只对超过 3500 个节点的长页面生效。配合 v1.3.1 的键盘动画后置适配、根视图忽略键盘安全区和 120Hz 设置，进一步缩短键盘出现前的焦点处理时间。

> **v1.3.1 新增：键盘弹出动画/聚焦优化**。针对 v1.3.0 仍出现的“键盘弹出动画卡、键盘拉不出来，拉出后输入正常”：页面高度固定推迟到键盘动画完成后再执行（`keyboardDidChangeFrame` + 0.4 秒兜底）；只给 `.dshm-shell` 设置内联高度，避免根元素 CSS 变量/class 触发整页重排；隐藏始终不可见的 SVG 图标雪碧图，缩短 iOS 焦点遍历（少 754 个渲染节点）；根视图忽略键盘安全区；Info.plist 增加 `CADisableMinimumFrameDurationOnPhone` 适配 120Hz 键盘动画；请求 UA 带版本号便于确认设备版本。

> **v1.3.0 新增：输入框键盘卡顿修复**。键盘弹出时不再由 SwiftUI 缩小、重排整个 WKWebView：原生层监听 `keyboardWillChangeFrame`，按“键盘遮挡高度 / WebView 高度”的比例把可见 CSS 高度传给 `bridge.js`，将 DSH 移动外壳（`.dshm-shell`）固定在键盘上方；收起键盘后恢复。按比例换算适配页面缩放（80–125%）、屏幕旋转和键盘改尺寸，避免 iOS 16.1 旧 WebKit 在键盘切换时反复整页布局。该修复在 App 原生层与注入脚本中，电脑端兼容代理无需改动。

> **v1.2.0 新增：旧 iOS 兼容模式**。在电脑端运行 `dsh-ios/compat-proxy` 后，iOS 16.0–16.3（例如为保留 TrollStore 而停在 16.1）的 WebKit 也能解析 DSH 前端脚本。App 在 iOS < 16.4 时自动探测 3444 端口兼容代理，并把已配对设备从 3443 自动切到 3444（Keychain 令牌与 CA 不变）。DSH 网页原生要求 iOS 16.4+ 的问题由电脑端代理解决。

> 该 IPA 未签名：普通设备需用 Sideloadly / AltStore 等以你的 Apple ID 重签后安装；TrollStore 设备可直接导入。

![应用图标预览](docs/app-icon-preview.png)

## 功能

- **多种添加方式**：相机扫描电脑端配对二维码、粘贴配对链接、手动输入地址 + `dsh1.`/`dsh2.` App 密钥（或 43 位配对码）。
- **局域网发现**：Bonjour 浏览 `_dsh-mobile._tcp`，展示 TXT 中的电脑名称与地址（仍需扫码或链接完成授权）。
- **配对安全**：
  - 先通过 `/mobile-access/ca.cer` 获取私有 CA，校验 `SHA-256(DER) == instanceId` 后才固定；
  - 配对/续期/探测都要求 `Origin` 与 `x-dsh-mobile-capabilities: installation-id`；
  - 响应中的 `instanceId` / `deviceId` 与本地记录不一致即中止配对；
  - 所有凭据（`deviceToken`、会话令牌、CA DER）整体存入 Keychain（`WhenUnlockedThisDeviceOnly`，不同步）。
- **自动续期**：首次打开若会话过期/即将过期先调用 `native-renew`；页面 401/403 或被重定向到配对/登录页时自动续期、安装新 Cookie 并重载；前台恢复与临近过期时后台刷新。并发续期会合并。
- **WKWebView 安全壳**：
  - 主框架仅允许精确已配对 Origin 的 HTTPS；外部链接交系统浏览器；子框架（侧栏浏览器）支持 http/https；
  - HTTPS 挑战使用私有 CA 精确固定；登录重定向自动恢复；
  - 标准 JS 对话框、同源下载（分享面板）、麦克风/摄像头授权、外链处理；
  - 原生底部工具栏：切换设备、历史后退、刷新、页面缩放（80–125%）、刷新登录会话、清除站点数据并重载。
- **原生 JS Bridge**（`window.__DSH_MOBILE_NATIVE__`）：文件选择、拍照、分享、剪贴板、本地通知、打开通知设置、切换电脑、页面缩放、会话续期；文件上限 8 MiB，回复上限 12 MiB，入站消息上限 1 MiB。
- **输入框键盘适配**（v1.3.0）：原生层上报键盘实际遮挡高度，页面按视口比例把 DSH 移动外壳固定在键盘上方；键盘显示期间不改变 WKWebView 尺寸，减少旧 WebKit 上唤起输入法时的整页重排卡顿。
- **原生 WebSocket 桥接**：WKWebView 不会把 WebSocket 的 TLS 挑战交给 `WKNavigationDelegate`，因此主框架的 `WebSocket` 由 `websocket-shim.js` 转到 `URLSessionWebSocketTask`，复用同一私有 CA 固定、精确 Origin 与会话 Cookie，支持文本/二进制帧与断线重连。
- **本地通知**：任务完成时由页面通过 Bridge 触发本地通知，点击可带 `/?dsh-session=...` 回到对应会话（不含 Android 式后台常驻服务）。
- **多设备**：保留多台电脑/多个入口，可重命名、检测连通性、清除单机站点数据、删除；支持启动时直接进入最近使用的电脑。

## 目录结构

```text
dsh-ios/
├── DSHMobile.xcodeproj/            # 可直接用 Xcode 打开的工程与共享 Scheme
├── DSHMobile/
│   ├── App/                        # SwiftUI 入口、通知 AppDelegate
│   ├── Models/                     # 配对链接解析、设备模型、网关 DTO/错误
│   ├── Services/                   # Keychain、设备存储、TLS 校验、网关客户端、续期、Cookie、发现、通知
│   ├── Web/                        # WKWebView 协调器、原生 WebSocket 桥、文件/相机选择器
│   ├── Views/                      # 设备列表、添加/扫码/确认配对、网页容器、设置、主题
│   └── Resources/                  # Info.plist、bridge.js、websocket-shim.js、Assets.xcassets
├── docs/PROTOCOL.md                # 协议、Android 对照、安全模型与实测记录
├── compat-proxy/                   # 旧 iOS（16.0–16.3）WebKit 兼容代理（Node）
├── scripts/
│   ├── build-ipa.sh                # macOS 构建未签名 IPA
│   ├── generate_assets.py          # 重新生成图标/启动图/颜色资源
│   ├── generate_xcodeproj.py       # 重新生成工程文件
│   ├── check-swift-syntax.cjs      # tree-sitter Swift 语法检查（开发辅助，需自行 npm 安装依赖）
│   └── test-js-bridges.cjs         # 两个注入脚本的本地功能测试
└── .github/workflows/ios-build.yml # macOS CI：模拟器编译 + 构建未签名 IPA 产物
```

## 系统要求

- iOS / iPadOS **16.0+**
  - DSH 网页界面原生需要 **iOS / iPadOS 16.4+** 的 WebKit；
  - iOS 16.0–16.3（例如为 TrollStore 停在 16.1）使用 App v1.2.0+ 的**电脑端兼容代理模式**，见下文与 [compat-proxy/README.md](compat-proxy/README.md)。
- 构建：macOS + **Xcode 15 或更新**（CI 使用 `macos-26-intel`；macOS runner 紧张时也可换成可用的 macOS 标签）
- 电脑端：运行 DeepSeek Harness，并安装/启用 `dsh-mobile` 插件（提供 `native-pair/native-renew/native-probe` 的版本；已在 **0.8.11** 上实测）
- 可用通道：
  - 局域网访问（电脑端「移动访问 → 局域网访问」开启）
  - 远程通道（cloudflared / cpolar / Tailscale Funnel / 自建 FRP / 自有反向代理等，生成配对二维码或复制配对链接）
  - 自建私有 CA 入口（对应 `dsh2.` / 私有 CA 二维码）

## 旧 iOS（16.0–16.3）兼容模式

DSH 从 dsh-mobile 0.8.x 起的前端脚本包含两类需要 Safari 16.4 才能解析的语法：正则后行断言 `(?<=…)`/`(?<!…)` 与 class `static { … }` 初始化块。iOS 16.1 的 WebKit 会直接抛出 `SyntaxError`，页面只能显示 `DSH 未能启动 · syntax_error`。App 无法替换系统 WebKit，因此由电脑端做兼容转换：

1. 在电脑上运行 [compat-proxy/proxy.cjs](compat-proxy/proxy.cjs)（Node 20+，默认监听 `https://0.0.0.0:3444`）。它使用 DSH 移动网关现有 TLS 证书，因此手机端 CA 固定仍然有效。
2. 代理用 `esbuild`（`safari16.0` 目标）降级静态块，并把后行断言正则替换为运行时兼容包装 `__dshCompatRegExp`（`compat-regexp.js`，覆盖 DSH 中实际出现的全部四种模式）。
3. 代理改写 `Host`/`Origin`/`Referer` 和响应中的网关地址，WebSocket 原始隧道透传同样改写 Origin；同源 `POST /api/*` 缺少 `x-dsh-mobile-csrf` 时由代理从 Cookie 补齐（修复旧 WebKit 下新建会话/保存设置 403）。
4. **App v1.2.0 及更新版本** 在 iOS < 16.4 时会自动探测 `https://电脑:3444/__dsh_compat_proxy__/health`：探测成功后，已配对设备的端口从 3443 自动切到 3444（令牌、CA 不变）；新配对也会自动走 3444。探测失败时显示「需要电脑端兼容代理」并可点「重新检测」。iOS 16.4+ 继续直连 3443。

Windows 快速启动/自动启动与防火墙、详细原理与验证记录见 [compat-proxy/README.md](compat-proxy/README.md)。

## 构建与安装

### 方式 A：在 Mac 上用 Xcode 运行（推荐）

1. 打开 `DSHMobile.xcodeproj`，选择 `DSHMobile` target → **Signing & Capabilities**：
   - 选择你的 Apple Developer Team（个人免费 Team 也可，7 天有效）；
   - 按需把 Bundle Identifier 从 `com.yg.dshmobile` 改成全局唯一值。
2. 连接 iPhone（或选择模拟器），点击 **Run**。
3. 首次在真机运行时，在 iPhone「设置 → 通用 → VPN 与设备管理」中信任你的开发者证书。
4. 如果要安装到非开发者模式设备，请使用 Xcode / Apple Configurator / 你自己的分发渠道签名安装。

### 方式 B：GitHub Actions 自动构建未签名 IPA

把本目录推送到 GitHub 仓库后：

1. 打开仓库 **Actions → Build iOS unsigned IPA → Run workflow**。
2. 工作流会：
   - 用 `iphonesimulator` 目标完整编译一次（类型/接口编译检查）；
   - 用 `scripts/build-ipa.sh` 以 `CODE_SIGNING_ALLOWED=NO` 产出 `DSHMobile-unsigned.ipa`；
   - 上传为 artifact `DSHMobile-unsigned-ipa`。
3. 下载未签名 IPA 后，用 **Sideloadly / AltStore / TrollStore（视 iOS 版本与设备而定）** 或自己的企业签名流程重签安装。未签名 IPA 需要先重签，才能装到普通非越狱设备。

### 方式 C：本地 macOS 命令行构建

```bash
cd dsh-ios
bash scripts/build-ipa.sh
# 产物：DSHMobile-unsigned.ipa
```

## 配对与使用

1. 电脑端打开 **DeepSeek Harness → 移动访问**，选择「局域网访问」或配置好的远程通道。
2. 点击 **生成配对二维码**（或「复制配对链接」）。
   - 二维码/链接通常形如 `https://192.168.1.10:3443/mobile-access/pair#instance=…&token=…`；
   - 远程私有 CA 链接形如 `…#key=dsh2.…`。
   - 电脑端「复制配对链接」得到的链接可能不含 `dsh2` 前缀，App 会自动尝试 `/ca.cer` 并核对指纹；使用系统信任证书的公网隧道则自动回退系统信任。
3. iOS App 点击右上角 **＋**：
   - **扫描配对二维码**：直接打开相机扫描；
   - **粘贴配对链接**：从剪贴板粘贴后解析；
   - **手动输入**：填写电脑 HTTPS 地址与 `dsh1.`/`dsh2.` 密钥，或 43 位配对码（裸 43 位码没有 `instanceId` 可校验私有 CA，仅适用于系统信任的 HTTPS 地址）。
4. 在「确认配对」页确认电脑地址与设备名称，点击 **配对并连接**。
5. 首次打开页面可能弹出：
   - **本地网络权限**：用于 Bonjour 发现与局域网连接，请允许；
   - **相机权限**：扫码/拍照时需要；
   - **麦克风权限**：DSH 网页语音输入时需要；
   - **通知权限**：任务完成提醒需要（可稍后在 DSH 设置或首次触发时授权）。
6. 配对成功后自动进入 DSH 页面。底部原生长条提供：设备列表、历史后退、刷新、更多（刷新会话/页面缩放/清除站点数据并重载）。

### 电脑地址变化后

- **局域网 IP/端口/域名变化**：旧 Origin 的配对不会自动迁移，请在电脑端重新生成配对二维码，在 App「＋」中扫码；如果仍是同一入口（同 Origin + 同 `instanceId`），重新配对会保留自定义名称与页面缩放。
- **仅叶证书续签（同 CA/同 Origin）**：无需重配，固定的 CA 继续有效。

## 安全模型

| 项目 | 行为 |
| --- | --- |
| 传输 | 主框架与原生 API 仅 `https/wss`；主框架 `http` 被拦截 |
| 私有 CA | `/ca.cer` 的 SHA-256(DER) 必须等于链接 `instanceId`；仅固定该 CA（`SecTrustSetAnchorCertificatesOnly(true)`），不会写入系统信任 |
| 公网 CA | `/ca.cer` 返回 404 且密钥不要求私有 CA 时使用系统信任；`instanceId` 仍参与响应绑定 |
| 凭据 | 设备令牌/会话令牌/CA 仅在 Keychain（本机、解锁后可访问、不同步）；配对令牌不会写入日志或 UserDefaults |
| Origin 校验 | 原生写请求带 `Origin`；JS Bridge 与 WebSocket 桥只接受主框架且 scheme/host/port 精确匹配的页面 |
| Bridge | `WKScriptMessageHandler` + 弱引用代理，不使用任何 JS 注入接口；入站 1 MiB、Bridge 回复 12 MiB、文件 8 MiB、剪贴板 256 KiB |
| 导航 | 外部链接系统打开；同源下载排除 `/mobile-access/auth/*`；子框架无权访问 Bridge |
| 会话失效 | 401 凭据错误标记「需重新配对」；电脑端撤销后 SSE/Bridge 或 probe 会触发标记 |
| 数据清理 | 删除本机设备只删本地凭据/Cookie，不撤销电脑端授权；清理网页数据不会删除配对令牌 |

> `Info.plist` 中 `NSAllowsArbitraryLoadsInWebContent = true` 仅服务于受信任 DSH 页面内的侧栏浏览器 iframe（允许浏览 http 站点）；它不会改变原生 URLSession 的 TLS 校验，也不允许主框架加载 http。

## 已在本地完成的验证

代码在 Windows 上编写；本机未安装 Xcode/iOS SDK，因此完成了可在此环境执行的验证：

- **协议实测**（对正在运行的本机 dsh-mobile 0.8.11 网关）：
  - `/mobile-access/ca.cer` 指纹 == `instanceId`；
  - `native-pair` 201 及字段完整；`native-renew` 200（缺 `Origin` 时 403）；`native-probe` 200；
  - 测试设备撤销后 probe 返回 401；
  - 四枚 Cookie 可正常打开受保护页面；
  - `wss://…/api/remote.mux` 在带正确 `Origin` + Cookie 时握手 101，缺 Origin 时 403。
  - 所有测试设备已撤销，未保留凭据。
- **JS 注入脚本功能测试**：`node scripts/test-js-bridges.cjs` 通过（Bridge 能力/请求回复/文件对象/取消/错误 + WebSocket 垫片 open/send/message/binary/close）。
- **Swift 语法解析**：全部 30 个 Swift 文件通过 tree-sitter-swift 语法树检查，无 ERROR/MISSING 节点。
- **Swift 模型实跑（部分）**：4 个纯 Foundation 的模型/协议文件（`ModelSupport`、`GatewayProtocol`、`PairingLink`、`PairedDevice`）在 Swift 5.10 Linux 工具链下通过 `-typecheck`，并实际运行了配对链接解析、不合法链接拦截、设备初始化、续期合并、身份不匹配拦截、探测与 Codable 往返测试（`SWIFT MODEL TESTS PASSED`）；同时用相同的 Swift 5 语言模式验证了 `@MainActor` 隔离写法。
- **Xcode 工程结构**：`project.pbxproj` 由 npm `xcode` 解析通过；30 个 Swift Source 文件、3 个资源（`Assets.xcassets`、`bridge.js`、`websocket-shim.js`）引用完整。

尚未在本机完成（需要 macOS/Xcode）：最终 Mach-O 编译、链接、真机签名与运行测试。GitHub Actions 工作流已配置为在 macOS 上执行模拟器编译与未签名 IPA 构建；如果编译器报告个别 SDK 签名差异，按 Xcode 提示修正即可。

## 已知限制

- 不含 **iroh** 实验传输（需要原生 iroh 库）；请使用局域网、HTTPS 隧道或自建私有 CA 入口。
- 不含 Android 式后台常驻通知服务；本地通知依赖页面存活。主屏幕 PWA 的 Web Push 属于 Safari/PWA 能力，不在本 App 内。
- 局域网发现仅使用 Bonjour（未实现 UDP 广播与 /24 主动扫描）。
- 未实现 Android 的“同电脑自动切换（局域网 ↔ 远程入口）”、启动图标切换、画中画。
- 公网 CA 远程入口在 WebSocket 下仍通过原生桥接（系统信任）工作；第三方子框架的 WebSocket 使用 WebKit 默认系统信任。

更完整的协议字段、Android 对照和实测数据见 [docs/PROTOCOL.md](docs/PROTOCOL.md)。
