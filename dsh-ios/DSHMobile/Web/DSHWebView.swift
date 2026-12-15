import Foundation
import UIKit
import WebKit
import SwiftUI

enum BridgeScript {
    static let webSocketSource: String = load("websocket-shim")
    static let source: String = load("bridge")

    private static func load(_ name: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: "js"),
              let text = try? String(contentsOf: url, encoding: .utf8),
              !text.isEmpty else { return "" }
        return text
    }
}

/// Breaks the WKUserContentController -> coordinator retain cycle.
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

@MainActor
struct DSHWebView: UIViewRepresentable {
    let device: PairedDevice
    let store: DeviceStore
    let initialPath: String?
    let controller: DSHWebController
    let onSwitchDevice: () -> Void
    let onDeviceRevoked: () -> Void

    func makeCoordinator() -> DSHWebCoordinator {
        DSHWebCoordinator(
            device: device,
            store: store,
            controller: controller,
            initialPath: initialPath,
            onSwitchDevice: onSwitchDevice,
            onDeviceRevoked: onDeviceRevoked
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.makeWebView()
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(
            device: device,
            store: store,
            onSwitchDevice: onSwitchDevice,
            onDeviceRevoked: onDeviceRevoked
        )
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: DSHWebCoordinator) {
        coordinator.teardown()
    }
}

/// WKWebView shell implementing the same origin checks, cookie installation, native CA pinning and
/// dshMobileNative bridge contract as the Android client (v0.8.9) adapted to iOS.
@MainActor
final class DSHWebCoordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    private let messageHandlerName = "dshMobileNative"
    private let webSocketHandlerName = "dshWebSocket"
    private let maxMessageBytes = 1_048_576
    private let maxWebSocketMessageBytes = 8 * 1024 * 1024
    private let maxReplyBytes = 12 * 1024 * 1024

    private var device: PairedDevice
    private var store: DeviceStore
    private let controller: DSHWebController
    private let initialPath: String?
    private var onSwitchDevice: () -> Void
    private var onDeviceRevoked: () -> Void

    private weak var webView: WKWebView?
    private var webSocketBridge: NativeWebSocketBridge?
    private var backObservation: NSKeyValueObservation?
    private var keyboardObservers: [NSObjectProtocol] = []
    private var downloadDestinations: [ObjectIdentifier: URL] = [:]
    private var didStart = false
    private var isTornDown = false
    private var isRecoveringLogin = false
    private var loginRecoveryCount = 0
    private var interactiveBusy = false
    private var keyboardVisible = false
    private var keyboardOverlapPoints: CGFloat = 0
    private var keyboardWebViewHeightPoints: CGFloat = 1
    private var pendingKeyboardMetrics: (overlap: CGFloat, height: CGFloat)?
    private var keyboardApplyGeneration = 0
    private var cancelledRequests: Set<String> = []
    private var lastLoadPath: String?
    private var toastToken = UUID()

    init(
        device: PairedDevice,
        store: DeviceStore,
        controller: DSHWebController,
        initialPath: String?,
        onSwitchDevice: @escaping () -> Void,
        onDeviceRevoked: @escaping () -> Void
    ) {
        self.device = device
        self.store = store
        self.controller = controller
        self.initialPath = initialPath
        self.onSwitchDevice = onSwitchDevice
        self.onDeviceRevoked = onDeviceRevoked
    }

    func update(device: PairedDevice, store: DeviceStore, onSwitchDevice: @escaping () -> Void, onDeviceRevoked: @escaping () -> Void) {
        self.device = device
        self.store = store
        self.onSwitchDevice = onSwitchDevice
        self.onDeviceRevoked = onDeviceRevoked
    }

    // MARK: - Web view lifecycle

    func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        configuration.allowsInlineMediaPlayback = true
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.mediaTypesRequiringUserActionForPlayback = []

        let userContentController = WKUserContentController()
        userContentController.add(WeakScriptMessageHandler(target: self), name: messageHandlerName)
        userContentController.add(WeakScriptMessageHandler(target: self), name: webSocketHandlerName)
        if !BridgeScript.webSocketSource.isEmpty {
            userContentController.addUserScript(WKUserScript(
                source: BridgeScript.webSocketSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            ))
        }
        if !BridgeScript.source.isEmpty {
            userContentController.addUserScript(WKUserScript(
                source: BridgeScript.source,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            ))
        }
        configuration.userContentController = userContentController

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = false
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.keyboardDismissMode = .interactive
        webView.pageZoom = CGFloat(min(125, max(80, device.displayScalePercent))) / 100.0
        self.webView = webView
        controller.coordinator = self
        webSocketBridge = NativeWebSocketBridge(target: GatewayTarget.from(device: device)) { [weak self] json in
            self?.deliverWebSocketEvent(json)
        }

        backObservation = webView.observe(\.canGoBack, options: [.new]) { [weak self] _, change in
            let canGoBack = change.newValue ?? false
            Task { @MainActor in
                self?.controller.canGoBack = canGoBack
            }
        }
        installKeyboardObservers()
        start()
        return webView
    }

    func teardown() {
        guard !isTornDown else { return }
        isTornDown = true
        backObservation?.invalidate()
        backObservation = nil
        for observer in keyboardObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        keyboardObservers.removeAll()
        downloadDestinations.removeAll()
        webSocketBridge?.shutdown()
        webSocketBridge = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: messageHandlerName)
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: webSocketHandlerName)
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView = nil
        controller.coordinator = nil
    }

    private func installKeyboardObservers() {
        let center = NotificationCenter.default
        keyboardObservers.append(center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
            let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
            Task { @MainActor in self?.keyboardWillChangeFrame(frame) }
        })
        keyboardObservers.append(center.addObserver(forName: UIResponder.keyboardDidChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
            let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
            Task { @MainActor in self?.keyboardDidChangeFrame(frame) }
        })
        keyboardObservers.append(center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.keyboardWillHide() }
        })
    }

    /// Returns how much of the WKWebView the software keyboard covers and the view's own
    /// height, both in points. The JS side converts this to a CSS pixel height using the
    /// ratio, which also works when the user changed WKWebView.pageZoom.
    private func keyboardMetrics(for screenFrame: CGRect?) -> (overlap: CGFloat, height: CGFloat) {
        guard let webView, let window = webView.window else {
            return (0, max(1, webView?.bounds.height ?? 1))
        }
        let webFrame = webView.convert(webView.bounds, to: nil)
        var overlap: CGFloat = 0
        if let screenFrame {
            let keyboardFrame = window.convert(screenFrame, from: nil)
            let intersection = webFrame.intersection(keyboardFrame)
            if !intersection.isNull && !intersection.isEmpty {
                overlap = max(0, min(intersection.height, webFrame.height))
            }
        }
        return (overlap, max(1, webFrame.height))
    }

    /// Track the keyboard immediately so the page's Enter behaviour stays correct, but defer
    /// the page viewport change until the keyboard presentation animation has settled.
    @MainActor
    private func keyboardWillChangeFrame(_ frame: CGRect?) {
        let metrics = keyboardMetrics(for: frame)
        pendingKeyboardMetrics = metrics
        let visible = metrics.overlap > 1
        if keyboardVisible != visible {
            keyboardVisible = visible
            sendKeyboardState()
        }
        keyboardApplyGeneration += 1
        let generation = keyboardApplyGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            Task { @MainActor in
                guard let self, self.keyboardApplyGeneration == generation, self.keyboardVisible else { return }
                self.applyPendingKeyboardViewport()
            }
        }
    }

    @MainActor
    private func keyboardDidChangeFrame(_ frame: CGRect?) {
        let metrics = keyboardMetrics(for: frame)
        pendingKeyboardMetrics = metrics
        let visible = metrics.overlap > 1
        if keyboardVisible != visible {
            keyboardVisible = visible
            sendKeyboardState()
        }
        if visible {
            applyPendingKeyboardViewport()
        } else {
            keyboardApplyGeneration += 1
            applyKeyboardViewport(overlap: 0, viewHeight: metrics.height)
        }
    }

    @MainActor
    private func keyboardWillHide() {
        let metrics = keyboardMetrics(for: nil)
        pendingKeyboardMetrics = nil
        keyboardApplyGeneration += 1
        if keyboardVisible {
            keyboardVisible = false
            sendKeyboardState()
        }
        applyKeyboardViewport(overlap: 0, viewHeight: metrics.height)
    }

    @MainActor
    private func applyPendingKeyboardViewport() {
        guard let metrics = pendingKeyboardMetrics else {
            applyKeyboardViewport(overlap: 0, viewHeight: keyboardWebViewHeightPoints)
            return
        }
        applyKeyboardViewport(overlap: metrics.overlap, viewHeight: metrics.height)
    }

    @MainActor
    private func applyKeyboardViewport(overlap: CGFloat, viewHeight: CGFloat) {
        keyboardOverlapPoints = max(0, overlap)
        keyboardWebViewHeightPoints = max(1, viewHeight)
        applyKeyboardViewportToPage()
    }

    @MainActor
    private func applyKeyboardViewportToPage() {
        guard let webView else { return }
        let overlap = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), keyboardOverlapPoints)
        let viewHeight = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), keyboardWebViewHeightPoints)
        let visible = keyboardOverlapPoints > 1 ? "true" : "false"
        let script = "window.__DSH_IOS_SET_KEYBOARD_VIEWPORT__ && window.__DSH_IOS_SET_KEYBOARD_VIEWPORT__(\(overlap), \(viewHeight), \(visible)); window.__DSH_IOS_KEYBOARD_SETTLED__ && window.__DSH_IOS_KEYBOARD_SETTLED__();"
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    private func start() {
        guard !didStart else { return }
        didStart = true
        Task { @MainActor in
            await self.bootstrapLoad(forceRenew: false)
        }
    }

    // MARK: - Loading and session bootstrap

    @MainActor
    private func bootstrapLoad(forceRenew: Bool) async {
        guard !isTornDown, let webView else { return }
        controller.errorMessage = nil
        controller.showLaunchOverlay = true
        controller.isLoading = true

        var current = store.device(id: device.id) ?? device
        let needsRenewal = forceRenew || current.sessionExpiresAt <= Date().addingTimeInterval(60)

        if needsRenewal {
            do {
                let renewed = try await SessionRenewer.shared.renew(device: current, store: store)
                current = renewed
                device = renewed
            } catch let gateway as GatewayError {
                if gateway.invalidatesDevice {
                    device.invalidReason = gateway.code
                    controller.showLaunchOverlay = false
                    controller.isLoading = false
                    controller.errorMessage = gateway.errorDescription
                    return
                }
                if current.sessionExpiresAt <= Date().addingTimeInterval(5) {
                    controller.showLaunchOverlay = false
                    controller.isLoading = false
                    controller.errorMessage = gateway.errorDescription
                    return
                }
                // The existing session is still valid; load the page and let the web client recover later.
            } catch {
                controller.showLaunchOverlay = false
                controller.isLoading = false
                controller.errorMessage = GatewayError.message(for: "failed")
                return
            }
        }

        guard store.device(id: current.id) != nil else {
            controller.showLaunchOverlay = false
            controller.isLoading = false
            controller.errorMessage = "这台电脑的配对记录已被移除。"
            return
        }

        await WebCookieBridge.install(current, into: webView.configuration.websiteDataStore.httpCookieStore)
        guard !isTornDown else { return }
        loadPage(current, path: lastLoadPath ?? initialPath)
    }

    @MainActor
    private func loadPage(_ current: PairedDevice, path: String?) {
        guard let webView else { return }
        let safePath = path.flatMap { NotificationRouter.sanitizedRoute($0) }
        guard let url = URL(string: current.origin + (safePath ?? "/")) else {
            controller.showLaunchOverlay = false
            controller.isLoading = false
            controller.errorMessage = GatewayError.message(for: "invalid_response")
            return
        }
        lastLoadPath = safePath
        store.markUsed(id: current.id)
        controller.isLoading = true
        controller.errorMessage = nil
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadRevalidatingCacheData
        request.timeoutInterval = 30
        webView.load(request)
    }

    @MainActor
    private func recoverFromLoginRedirect() async {
        guard !isRecoveringLogin else { return }
        if loginRecoveryCount >= 2 {
            controller.showLaunchOverlay = false
            controller.isLoading = false
            controller.errorMessage = "登录会话未能生效。请清除站点数据后重试，或在电脑端重新生成配对。"
            return
        }
        loginRecoveryCount += 1
        isRecoveringLogin = true
        defer { isRecoveringLogin = false }
        await bootstrapLoad(forceRenew: true)
    }

    private func scheduleBackgroundRefresh() {
        let now = Date()
        guard !device.isInvalid,
              device.sessionExpiresAt < now.addingTimeInterval(600),
              now.timeIntervalSince(device.lastRenewedAt ?? .distantPast) > 60 else { return }
        let snapshot = device
        Task { @MainActor in
            do {
                let updated = try await SessionRenewer.shared.renew(device: snapshot, store: self.store)
                if let cookieStore = self.webView?.configuration.websiteDataStore.httpCookieStore {
                    await WebCookieBridge.install(updated, into: cookieStore)
                }
                self.device = updated
            } catch {
                // The page's own recovery path and the bridge auth.renew report credential failures.
            }
        }
    }

    @MainActor
    private func showToast(_ text: String) {
        controller.toast = text
        let token = UUID()
        toastToken = token
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if self.toastToken == token {
                self.controller.toast = nil
            }
        }
    }

    // MARK: - Toolbar actions (nonisolated entry points for DSHWebController)

    nonisolated func userReload() {
        Task { @MainActor in self.performUserReload() }
    }

    nonisolated func retryLoad() {
        Task { @MainActor in await self.bootstrapLoad(forceRenew: true) }
    }

    nonisolated func goBackInHistory() {
        Task { @MainActor in
            if let webView = self.webView, webView.canGoBack {
                webView.goBack()
            }
        }
    }

    nonisolated func manualRenew() {
        Task { @MainActor in await self.performManualRenew() }
    }

    nonisolated func clearSiteDataAndReload() {
        Task { @MainActor in
            await WebCookieBridge.clearSiteData(host: self.device.host)
            self.controller.showLaunchOverlay = true
            self.controller.errorMessage = nil
            await self.bootstrapLoad(forceRenew: true)
        }
    }

    nonisolated func refreshSessionOnForeground() {
        Task { @MainActor in await self.performForegroundRefresh() }
    }

    nonisolated func changeDisplayScale(by delta: Int) {
        Task { @MainActor in
            let current = self.store.device(id: self.device.id)?.displayScalePercent ?? self.device.displayScalePercent
            self.applyDisplayScale(current + delta)
        }
    }

    nonisolated func resetDisplayScale() {
        Task { @MainActor in self.applyDisplayScale(100) }
    }

    private func performUserReload() {
        guard let webView else { return }
        if controller.errorMessage != nil || webView.url == nil {
            Task { @MainActor in await self.bootstrapLoad(forceRenew: true) }
            return
        }
        controller.errorMessage = nil
        controller.isLoading = true
        webView.reload()
    }

    private func performManualRenew() async {
        let snapshot = store.device(id: device.id) ?? device
        do {
            let updated = try await SessionRenewer.shared.renew(device: snapshot, store: store)
            if let cookieStore = webView?.configuration.websiteDataStore.httpCookieStore {
                await WebCookieBridge.install(updated, into: cookieStore)
            }
            device = updated
            showToast("登录会话已刷新")
        } catch let gateway as GatewayError {
            if gateway.invalidatesDevice {
                device.invalidReason = gateway.code
                controller.showLaunchOverlay = false
                controller.isLoading = false
                controller.errorMessage = gateway.errorDescription
            } else {
                UIKitHelpers.showAlert(title: "刷新会话失败", message: gateway.errorDescription ?? "请稍后重试")
            }
        } catch {
            UIKitHelpers.showAlert(title: "刷新会话失败", message: "请稍后重试")
        }
    }

    private func performForegroundRefresh() async {
        guard !isTornDown, controller.errorMessage == nil else { return }
        let snapshot = device
        guard snapshot.sessionExpiresAt < Date().addingTimeInterval(120) else { return }
        let latest = store.device(id: snapshot.id) ?? snapshot
        do {
            let updated = try await SessionRenewer.shared.renew(device: latest, store: store)
            if let cookieStore = webView?.configuration.websiteDataStore.httpCookieStore {
                await WebCookieBridge.install(updated, into: cookieStore)
            }
            device = updated
        } catch {
            // The page-level recovery path and login redirect handling surface credential failures.
        }
    }

    private func applyDisplayScale(_ value: Int) {
        let clamped = store.setDisplayScale(id: device.id, percent: value)
        device.displayScalePercent = clamped
        webView?.pageZoom = CGFloat(clamped) / 100.0
        showToast("页面缩放 \(clamped)%")
    }

    // MARK: - Origin checks

    private func isSameOriginURL(_ url: URL?) -> Bool {
        guard let url,
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else { return false }
        return normalizedHostKey(host) == normalizedHostKey(device.host) && effectivePort(url.port) == device.port
    }

    private func isSameOriginBlob(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "blob" else { return false }
        return url.absoluteString.hasPrefix("blob:" + device.origin + "/")
    }

    private func isAuthControlURL(_ url: URL) -> Bool {
        url.path.hasPrefix("/mobile-access/auth/")
    }

    private func originMatches(_ origin: WKSecurityOrigin) -> Bool {
        guard origin.`protocol`.lowercased() == "https" else { return false }
        guard normalizedHostKey(origin.host) == normalizedHostKey(device.host) else { return false }
        return effectivePort(origin.port) == device.port
    }

    // MARK: - WKScriptMessageHandler / native bridge

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard webView != nil,
              message.frameInfo.isMainFrame,
              originMatches(message.frameInfo.securityOrigin) else { return }

        if message.name == webSocketHandlerName {
            handleWebSocketMessage(message)
            return
        }

        guard message.name == messageHandlerName else { return }
        guard let body = message.body as? String, body.utf8.count <= maxMessageBytes else { return }
        guard let data = body.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        if let event = object["event"] as? String {
            handleEvent(event, payload: object)
            return
        }

        guard let action = object["action"] as? String,
              let requestId = object["requestId"] as? String,
              !requestId.isEmpty, requestId.count <= 128 else { return }
        let input = object["input"] as? [String: Any] ?? [:]
        Task { @MainActor in
            await self.perform(action: action, input: input, requestId: requestId)
        }
    }

    // MARK: - Native WebSocket bridge

    private func cookieHeader(for device: PairedDevice) -> String {
        [
            "dsh_ma_session=\(device.sessionToken)",
            "__Host-dsh_ma_session=\(device.sessionToken)",
            "dsh_ma_csrf=\(device.csrfToken)",
            "__Host-dsh_ma_csrf=\(device.csrfToken)"
        ].joined(separator: "; ")
    }

    private func handleWebSocketMessage(_ message: WKScriptMessage) {
        guard let bridge = webSocketBridge,
              let body = message.body as? String,
              body.utf8.count <= maxWebSocketMessageBytes,
              let data = body.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let op = object["op"] as? String,
              let id = object["id"] as? String,
              !id.isEmpty, id.count <= 128 else { return }

        switch op {
        case "open":
            guard let url = object["url"] as? String, url.count <= 8192 else { return }
            let protocols = object["protocols"] as? [String] ?? []
            bridge.open(id: id, urlString: url, protocols: protocols, cookieHeader: cookieHeader(for: device))
        case "send":
            guard let kind = object["kind"] as? String, let payload = object["data"] as? String else { return }
            bridge.send(id: id, kind: kind, data: payload)
        case "close":
            let code = (object["code"] as? NSNumber)?.intValue ?? 1000
            let reason = object["reason"] as? String ?? ""
            bridge.close(id: id, code: code, reason: String(reason.prefix(123)))
        default:
            break
        }
    }

    private func deliverWebSocketEvent(_ json: String) {
        guard !isTornDown,
              json.utf8.count <= 24 * 1024 * 1024,
              let literal = DSHWebCoordinator.jsStringLiteral(json) else { return }
        let script = "window.__DSH_IOS_WEBSOCKET__ && window.__DSH_IOS_WEBSOCKET__._nativeMessage(\(literal));"
        webView?.evaluateJavaScript(script, completionHandler: nil)
    }

    private func handleEvent(_ event: String, payload: [String: Any]) {
        switch event {
        case "keyboard.subscribe":
            sendKeyboardState()
        case "auth.renew.cancel":
            if let requestId = payload["requestId"] as? String, !requestId.isEmpty {
                cancelledRequests.insert(requestId)
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 70_000_000_000)
                    self?.cancelledRequests.remove(requestId)
                }
            }
        case "page.background":
            let red = (payload["red"] as? NSNumber)?.doubleValue ?? 255
            let green = (payload["green"] as? NSNumber)?.doubleValue ?? 255
            let blue = (payload["blue"] as? NSNumber)?.doubleValue ?? 255
            applyPageBackground(red: red, green: green, blue: blue)
        case "page.scroll":
            break
        default:
            break
        }
    }

    private func applyPageBackground(red: Double, green: Double, blue: Double) {
        let color = UIColor(
            red: CGFloat(min(255, max(0, red))) / 255.0,
            green: CGFloat(min(255, max(0, green))) / 255.0,
            blue: CGFloat(min(255, max(0, blue))) / 255.0,
            alpha: 1
        )
        webView?.backgroundColor = color
        webView?.scrollView.backgroundColor = color
    }

    private func sendKeyboardState() {
        sendEvent([
            "event": "keyboard.state",
            "imeVisible": keyboardVisible,
            "noHardwareKeyboard": true
        ])
    }

    @MainActor
    private func perform(action: String, input: [String: Any], requestId: String) async {
        switch action {
        case "files.pick":
            await handleFilesPick(input: input, requestId: requestId)
        case "camera.capture":
            await handleCameraCapture(requestId: requestId)
        case "clipboard.read":
            let text = UIPasteboard.general.string ?? ""
            if text.utf8.count > NativeFileSupport.maxClipboardBytes {
                sendFailure(requestId, code: "payload_too_large")
            } else {
                sendSuccess(requestId, value: ["text": text])
            }
        case "clipboard.write":
            let text = (input["text"] as? String) ?? ""
            if text.utf8.count > NativeFileSupport.maxClipboardBytes {
                sendFailure(requestId, code: "payload_too_large")
            } else {
                UIPasteboard.general.string = text
                sendSuccess(requestId, value: ["ok": true])
            }
        case "share", "files.share":
            handleShare(input: input, requestId: requestId)
        case "auth.renew":
            await handleAuthRenew(requestId: requestId)
        case "notification.notify":
            await handleNotification(input: input, requestId: requestId)
        case "notification.settings":
            let granted = await NotificationManager.shared.handleSettingsRequest()
            sendSuccess(requestId, value: ["ok": true, "granted": granted])
        case "mobile.switch-computer":
            sendSuccess(requestId, value: ["ok": true])
            onSwitchDevice()
        case "mobile.display-scale.get":
            let percent = store.device(id: device.id)?.displayScalePercent ?? device.displayScalePercent
            sendSuccess(requestId, value: scalePayload(percent))
        case "mobile.display-scale.set":
            handleDisplayScaleSet(input: input, requestId: requestId)
        case "device.revoked":
            store.markInvalid(id: device.id, code: "device_revoked")
            device.invalidReason = "device_revoked"
            sendSuccess(requestId, value: ["ok": true])
            onDeviceRevoked()
        default:
            sendFailure(requestId, code: "unsupported")
        }
    }

    @MainActor
    private func handleAuthRenew(requestId: String) async {
        let snapshot = store.device(id: device.id) ?? device
        do {
            let updated = try await SessionRenewer.shared.renew(device: snapshot, store: store)
            if let cookieStore = webView?.configuration.websiteDataStore.httpCookieStore {
                await WebCookieBridge.install(updated, into: cookieStore)
            }
            device = updated
            sendSuccess(requestId, value: ["renewed": true])
        } catch {
            let gateway = error as? GatewayError ?? GatewayError(code: "failed")
            if gateway.invalidatesDevice {
                device.invalidReason = gateway.code
                controller.showLaunchOverlay = false
                controller.isLoading = false
                controller.errorMessage = gateway.errorDescription
            }
            sendFailure(requestId, code: gateway.code, message: gateway.errorDescription)
        }
    }

    @MainActor
    private func handleFilesPick(input: [String: Any], requestId: String) async {
        guard !interactiveBusy else {
            sendFailure(requestId, code: "busy")
            return
        }
        interactiveBusy = true
        defer { interactiveBusy = false }

        let contentTypes = UIKitHelpers.contentTypes(forMIMETypes: mimeTypes(from: input))
        let picker = DocumentPickerCoordinator()
        guard let url = await picker.pick(contentTypes: contentTypes) else {
            sendFailure(requestId, code: "cancelled")
            return
        }
        do {
            let payload = try NativeFileSupport.loadFilePayload(from: url)
            try? FileManager.default.removeItem(at: url)
            sendSuccess(requestId, value: payload)
        } catch let gateway as GatewayError {
            sendFailure(requestId, code: gateway.code, message: gateway.errorDescription)
        } catch {
            sendFailure(requestId, code: "failed")
        }
    }

    @MainActor
    private func handleCameraCapture(requestId: String) async {
        guard !interactiveBusy else {
            sendFailure(requestId, code: "busy")
            return
        }
        interactiveBusy = true
        defer { interactiveBusy = false }

        let picker = CameraPickerCoordinator()
        do {
            guard let image = try await picker.capture() else {
                sendFailure(requestId, code: "cancelled")
                return
            }
            guard let jpeg = NativeFileSupport.jpegData(image, maxBytes: NativeFileSupport.maxBridgeFileBytes) else {
                sendFailure(requestId, code: "payload_too_large")
                return
            }
            let payload: [String: Any] = [
                "base64": jpeg.base64EncodedString(),
                "name": "photo-\(Int(Date().timeIntervalSince1970)).jpg",
                "type": "image/jpeg"
            ]
            if let encoded = try? JSONSerialization.data(withJSONObject: payload), encoded.count + 256 > maxReplyBytes {
                sendFailure(requestId, code: "payload_too_large")
                return
            }
            sendSuccess(requestId, value: payload)
        } catch let gateway as GatewayError {
            sendFailure(requestId, code: gateway.code, message: gateway.errorDescription)
        } catch {
            sendFailure(requestId, code: "failed")
        }
    }

    private func mimeTypes(from input: [String: Any]) -> [String] {
        var values: [String] = []
        if let single = input["accept"] as? String {
            values.append(contentsOf: single.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) })
        }
        if let list = input["accept"] as? [String] { values.append(contentsOf: list) }
        if let single = input["mimeType"] as? String { values.append(single) }
        if let list = input["mimeTypes"] as? [String] { values.append(contentsOf: list) }
        if let list = input["types"] as? [String] { values.append(contentsOf: list) }
        return values.filter { !$0.isEmpty }
    }

    @MainActor
    private func handleShare(input: [String: Any], requestId: String) {
        do {
            var items: [Any] = []
            if let text = input["text"] as? String, !text.isEmpty {
                items.append(text)
            }
            if let raw = input["url"] as? String,
               let url = URL(string: raw),
               let scheme = url.scheme?.lowercased(),
               ["https", "http", "mailto", "tel"].contains(scheme) {
                items.append(url)
            }
            if let base64 = input["base64"] as? String {
                let file: [String: Any] = [
                    "base64": base64,
                    "name": (input["name"] as? String) ?? "file",
                    "type": (input["type"] as? String) ?? ""
                ]
                items.append(try NativeFileSupport.materializeShareFile(file))
            }
            if let files = input["files"] as? [[String: Any]] {
                guard files.count <= 4 else { throw GatewayError(code: "bad_message") }
                for file in files {
                    items.append(try NativeFileSupport.materializeShareFile(file))
                }
            }
            if items.isEmpty, let title = input["title"] as? String, !title.isEmpty {
                items.append(title)
            }
            guard !items.isEmpty else { throw GatewayError(code: "bad_message") }
            UIKitHelpers.presentShare(items: items)
            sendSuccess(requestId, value: ["ok": true])
        } catch let gateway as GatewayError {
            sendFailure(requestId, code: gateway.code, message: gateway.errorDescription)
        } catch {
            sendFailure(requestId, code: "failed")
        }
    }

    @MainActor
    private func handleNotification(input: [String: Any], requestId: String) async {
        let title = input["title"] as? String ?? ""
        let body = input["body"] as? String ?? ""
        let tag = input["tag"] as? String
        let navigate = input["navigate"] as? String
        do {
            try await NotificationManager.shared.post(
                deviceID: device.id,
                title: title,
                body: body,
                tag: tag,
                navigate: navigate
            )
            sendSuccess(requestId, value: ["ok": true])
        } catch let gateway as GatewayError {
            sendFailure(requestId, code: gateway.code, message: gateway.errorDescription)
        } catch {
            sendFailure(requestId, code: "failed")
        }
    }

    @MainActor
    private func handleDisplayScaleSet(input: [String: Any], requestId: String) {
        guard let number = input["percent"] as? NSNumber else {
            sendFailure(requestId, code: "bad_message", message: "显示比例必须是 80 到 125 之间的整数")
            return
        }
        let value = number.doubleValue
        guard value.isFinite, value.rounded() == value, value >= 80, value <= 125 else {
            sendFailure(requestId, code: "bad_message", message: "显示比例必须是 80 到 125 之间的整数")
            return
        }
        let clamped = store.setDisplayScale(id: device.id, percent: Int(value))
        device.displayScalePercent = clamped
        webView?.pageZoom = CGFloat(clamped) / 100.0
        sendSuccess(requestId, value: scalePayload(clamped))
    }

    private func scalePayload(_ percent: Int) -> [String: Any] {
        ["percent": min(125, max(80, percent)), "minPercent": 80, "maxPercent": 125]
    }

    // MARK: - Bridge replies

    private func sendSuccess(_ requestId: String, value: Any) {
        sendReply(requestId: requestId, payload: [
            "requestId": requestId,
            "ok": true,
            "value": value
        ])
    }

    private func sendFailure(_ requestId: String, code: String, message: String? = nil) {
        sendReply(requestId: requestId, payload: [
            "requestId": requestId,
            "ok": false,
            "code": code,
            "message": message ?? GatewayError.message(for: code)
        ])
    }

    private func sendReply(requestId: String, payload: [String: Any]) {
        if cancelledRequests.remove(requestId) != nil { return }
        var finalPayload = payload
        if let encoded = try? JSONSerialization.data(withJSONObject: finalPayload), encoded.count + 256 > maxReplyBytes {
            finalPayload = [
                "requestId": requestId,
                "ok": false,
                "code": "payload_too_large",
                "message": GatewayError.message(for: "payload_too_large")
            ]
        }
        guard JSONSerialization.isValidJSONObject(finalPayload),
              let data = try? JSONSerialization.data(withJSONObject: finalPayload),
              let text = String(data: data, encoding: .utf8) else { return }
        deliverToPage(text)
    }

    private func sendEvent(_ payload: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else { return }
        deliverToPage(text)
    }

    private func deliverToPage(_ text: String) {
        guard let literal = DSHWebCoordinator.jsStringLiteral(text) else { return }
        let script = "window.dshMobileNative && window.dshMobileNative.onmessage && window.dshMobileNative.onmessage(\(literal));"
        webView?.evaluateJavaScript(script, completionHandler: nil)
    }

    private static func jsStringLiteral(_ value: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
              let wrapped = String(data: data, encoding: .utf8),
              wrapped.count >= 2 else { return nil }
        return String(wrapped.dropFirst().dropLast())
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        let frameIsMain = navigationAction.targetFrame?.isMainFrame ?? true
        let isPopup = navigationAction.targetFrame == nil

        if !frameIsMain {
            // The DSH sidebar browser embeds third-party pages in sandboxed frames.
            if ["https", "http", "about", "blob", "data"].contains(scheme) {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
            return
        }

        let sameOrigin = isSameOriginURL(url) || isSameOriginBlob(url)
        if sameOrigin {
            if navigationAction.shouldPerformDownload {
                if isSameOriginURL(url) && !isAuthControlURL(url) {
                    decisionHandler(.download)
                } else {
                    decisionHandler(.cancel)
                }
                return
            }
            if isPopup {
                if isSameOriginURL(url) {
                    decisionHandler(.cancel)
                    webView.load(URLRequest(url: url))
                } else {
                    decisionHandler(.allow)
                }
                return
            }
            decisionHandler(.allow)
            return
        }

        if scheme == "about" {
            decisionHandler(.allow)
            return
        }

        // Everything external opens in the system browser and never receives the native bridge.
        decisionHandler(.cancel)
        if ["https", "mailto", "tel", "sms"].contains(scheme) {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard let url = navigationResponse.response.url else {
            decisionHandler(.cancel)
            return
        }
        if navigationResponse.isForMainFrame && !(isSameOriginURL(url) || isSameOriginBlob(url) || url.scheme?.lowercased() == "about") {
            decisionHandler(.cancel)
            return
        }
        if !navigationResponse.canShowMIMEType {
            if isSameOriginURL(url) && !isAuthControlURL(url) {
                decisionHandler(.download)
            } else {
                decisionHandler(.cancel)
            }
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        webSocketBridge?.closeAllSockets()
        controller.errorMessage = nil
        controller.isLoading = true
        if !controller.hasLoadedOnce {
            controller.showLaunchOverlay = true
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        controller.showLaunchOverlay = false
        controller.canGoBack = webView.canGoBack
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let url = webView.url, isSameOriginURL(url),
           url.path == "/mobile-access/login" || url.path == "/mobile-access/pair" {
            Task { @MainActor in
                await self.recoverFromLoginRedirect()
            }
            return
        }
        loginRecoveryCount = 0
        controller.isLoading = false
        controller.showLaunchOverlay = false
        controller.hasLoadedOnce = true
        controller.errorMessage = nil
        controller.canGoBack = webView.canGoBack
        scheduleBackgroundRefresh()
        applyKeyboardViewportToPage()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleNavigationFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleNavigationFailure(error)
    }

    private func handleNavigationFailure(_ error: Error) {
        guard !shouldIgnoreNavigationError(error) else { return }
        controller.showLaunchOverlay = false
        controller.isLoading = false
        controller.errorMessage = GatewayClient.mapURLError(error).errorDescription
    }

    private func shouldIgnoreNavigationError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return true }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return true }
        return false
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let host = normalizedHostKey(space.host)
        let port = effectivePort(space.port)
        let isDeviceOrigin = host == normalizedHostKey(device.host) && port == device.port
        guard isDeviceOrigin, device.usesPinnedCA, let caDER = device.pinnedCADER else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let accepted = TLSVerifier.evaluate(serverTrust: trust, host: host, port: port, pinnedCADER: caDER)
        completionHandler(accepted ? .useCredential : .cancelAuthenticationChallenge, accepted ? URLCredential(trust: trust) : nil)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { @MainActor in
            self.controller.showLaunchOverlay = true
            await self.bootstrapLoad(forceRenew: false)
        }
    }

    // MARK: - WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        presentDialog(title: nil, message: message, confirmTitle: "好", onConfirm: { _ in completionHandler() })
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        presentDialog(
            title: "确认",
            message: message,
            confirmTitle: "确定",
            cancelTitle: "取消",
            onConfirm: { _ in completionHandler(true) },
            onCancel: { completionHandler(false) }
        )
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        presentDialog(
            title: "输入",
            message: prompt,
            textField: defaultText ?? "",
            confirmTitle: "确定",
            cancelTitle: "取消",
            onConfirm: { text in completionHandler(text) },
            onCancel: { completionHandler(nil) }
        )
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        if frame.isMainFrame && originMatches(origin) {
            decisionHandler(.grant)
        } else {
            decisionHandler(.deny)
        }
    }

    private func presentDialog(
        title: String?,
        message: String,
        textField: String? = nil,
        confirmTitle: String,
        cancelTitle: String? = nil,
        onConfirm: @escaping (String?) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        guard let host = UIKitHelpers.topViewController() else {
            if let onCancel { onCancel() } else { onConfirm(nil) }
            return
        }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        if textField != nil {
            alert.addTextField { field in
                field.text = textField
                field.autocapitalizationType = .none
                field.autocorrectionType = .no
            }
        }
        if let cancelTitle {
            alert.addAction(UIAlertAction(title: cancelTitle, style: .cancel) { _ in onCancel?() })
        }
        alert.addAction(UIAlertAction(title: confirmTitle, style: .default) { _ in onConfirm(alert.textFields?.first?.text) })
        host.present(alert, animated: true)
    }

    // MARK: - WKDownloadDelegate

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("DSHMobileDownloads", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            let destination = base.appendingPathComponent(sanitizedFilename(suggestedFilename, fallback: "download"))
            downloadDestinations[ObjectIdentifier(download)] = destination
            completionHandler(destination)
        } catch {
            completionHandler(nil)
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let url = downloadDestinations.removeValue(forKey: ObjectIdentifier(download)) else { return }
        UIKitHelpers.presentShare(items: [url])
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloadDestinations.removeValue(forKey: ObjectIdentifier(download))
    }
}
