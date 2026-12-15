import Foundation

/// Bridges the page's WebSocket constructor (see websocket-shim.js) to URLSessionWebSocketTask.
/// WKWebView does not consult WKNavigationDelegate for WebSocket TLS trust, so a paired gateway
/// with a private CA needs this native path to keep certificate pinning and exact-Origin checks.
@MainActor
final class NativeWebSocketBridge: NSObject, URLSessionWebSocketDelegate {
    private struct SocketMeta {
        let id: String
        let url: URL
        var opened = false
        var userClosing = false
        var requestedCode: Int?
        var requestedReason: String?
    }

    private let target: GatewayTarget
    private let sendToPage: @MainActor (String) -> Void
    private var session: URLSession?
    private var tasks: [String: URLSessionWebSocketTask] = [:]
    private var metas: [String: SocketMeta] = [:]
    private var isShutdown = false

    init(target: GatewayTarget, sendToPage: @escaping @MainActor (String) -> Void) {
        self.target = target
        self.sendToPage = sendToPage
        super.init()
    }

    // MARK: - Page-facing operations

    func open(id: String, urlString: String, protocols: [String], cookieHeader: String) {
        guard !isShutdown, metas[id] == nil else { return }
        guard let url = URL(string: urlString),
              url.scheme?.lowercased() == "wss",
              let host = url.host,
              hostMatches(host),
              effectivePort(url.port) == target.port else {
            rejectSocket(id: id, message: "WebSocket target is not the paired gateway")
            return
        }
        if target.usesPinnedCA && target.pinnedCADER == nil {
            rejectSocket(id: id, message: "Pinned CA is unavailable")
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(target.origin, forHTTPHeaderField: "Origin")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        request.setValue("DSHMobile-iOS/\(version) (WebSocket)", forHTTPHeaderField: "User-Agent")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")

        let task = makeSession().webSocketTask(with: request)
        task.maximumMessageSize = 16 * 1024 * 1024
        tasks[id] = task
        metas[id] = SocketMeta(id: id, url: url)
        task.resume()
    }

    func send(id: String, kind: String, data: String) {
        guard let task = tasks[id] else { return }
        let completion: (Error?) -> Void = { [weak self] error in
            guard let error else { return }
            Task { @MainActor in
                self?.failSocket(id: id, reason: error.localizedDescription)
            }
        }
        if kind == "binary" {
            guard let payload = Data(base64Encoded: data) else {
                failSocket(id: id, reason: "Invalid binary frame")
                return
            }
            task.send(.data(payload), completionHandler: completion)
        } else {
            task.send(.string(data), completionHandler: completion)
        }
    }

    func close(id: String, code: Int, reason: String) {
        guard var meta = metas[id], !meta.userClosing else { return }
        meta.userClosing = true
        meta.requestedCode = code
        meta.requestedReason = reason
        metas[id] = meta
        guard let task = tasks[id] else {
            finish(id: id, code: code, reason: reason, wasClean: true, sendError: false)
            return
        }
        let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
        task.cancel(with: closeCode, reason: Data(reason.utf8))
    }

    /// Called before a new document replaces the page; old sockets have no JS listeners left.
    func closeAllSockets() {
        let currentTasks = Array(tasks.values)
        tasks.removeAll()
        metas.removeAll()
        for task in currentTasks {
            task.cancel(with: .goingAway, reason: nil)
        }
    }

    func shutdown() {
        guard !isShutdown else { return }
        isShutdown = true
        closeAllSockets()
        session?.invalidateAndCancel()
        session = nil
    }

    // MARK: - Internals

    private func hostMatches(_ host: String) -> Bool {
        normalizedHostKey(host) == normalizedHostKey(target.host)
    }

    private func makeSession() -> URLSession {
        if let session { return session }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        let created = URLSession(configuration: configuration, delegate: self, delegateQueue: OperationQueue.main)
        session = created
        return created
    }

    private func taskID(for task: URLSessionWebSocketTask) -> String? {
        tasks.first(where: { $0.value === task })?.key
    }

    private func emit(_ event: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(event),
              let data = try? JSONSerialization.data(withJSONObject: event),
              let json = String(data: data, encoding: .utf8) else { return }
        sendToPage(json)
    }

    private func rejectSocket(id: String, message: String) {
        emit(["type": "error", "id": id, "message": message])
        emit(["type": "close", "id": id, "code": 1006, "reason": message, "wasClean": false])
    }

    private func receiveNext(id: String, task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.metas[id] != nil else { return }
                switch result {
                case .success(let message):
                    switch message {
                    case .string(let text):
                        self.emit(["type": "message", "id": id, "kind": "text", "data": text])
                    case .data(let data):
                        self.emit(["type": "message", "id": id, "kind": "binary", "data": data.base64EncodedString()])
                    @unknown default:
                        break
                    }
                    self.receiveNext(id: id, task: task)
                case .failure(let error):
                    self.failSocket(id: id, reason: error.localizedDescription)
                }
            }
        }
    }

    private func failSocket(id: String, reason: String) {
        guard let meta = metas[id] else { return }
        if meta.userClosing {
            finish(id: id, code: meta.requestedCode ?? 1000, reason: meta.requestedReason ?? "", wasClean: true, sendError: false)
        } else {
            finish(id: id, code: 1006, reason: reason, wasClean: false, sendError: true)
        }
    }

    private func finish(id: String, code: Int, reason: String, wasClean: Bool, sendError: Bool) {
        guard metas.removeValue(forKey: id) != nil else { return }
        let task = tasks.removeValue(forKey: id)
        if sendError {
            emit(["type": "error", "id": id, "message": reason])
        }
        emit(["type": "close", "id": id, "code": code, "reason": reason, "wasClean": wasClean])
        task?.cancel(with: .normalClosure, reason: nil)
    }

    // MARK: - URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol `protocol`: String?) {
        guard let id = taskID(for: webSocketTask), var meta = metas[id], !meta.userClosing else { return }
        meta.opened = true
        metas[id] = meta
        emit(["type": "open", "id": id, "protocol": `protocol` ?? ""])
        receiveNext(id: id, task: webSocketTask)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard let id = taskID(for: webSocketTask), let meta = metas[id] else { return }
        let reasonText = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        if meta.userClosing {
            finish(id: id, code: meta.requestedCode ?? 1000, reason: meta.requestedReason ?? reasonText, wasClean: true, sendError: false)
        } else {
            finish(id: id, code: closeCode.rawValue, reason: reasonText, wasClean: true, sendError: false)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let webSocketTask = task as? URLSessionWebSocketTask,
              let id = taskID(for: webSocketTask),
              let meta = metas[id] else { return }
        if let error {
            if meta.userClosing {
                finish(id: id, code: meta.requestedCode ?? 1000, reason: meta.requestedReason ?? "", wasClean: true, sendError: false)
            } else {
                finish(id: id, code: 1006, reason: error.localizedDescription, wasClean: false, sendError: true)
            }
        } else {
            finish(id: id, code: meta.requestedCode ?? 1000, reason: meta.requestedReason ?? "", wasClean: true, sendError: false)
        }
    }

    // MARK: - TLS trust, exact Origin and redirect policy

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handleChallenge(challenge, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handleChallenge(challenge, completionHandler: completionHandler)
    }

    private func handleChallenge(_ challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust,
              hostMatches(space.host),
              effectivePort(space.port) == target.port else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if target.usesPinnedCA, let caDER = target.pinnedCADER {
            let port = effectivePort(space.port)
            let accepted = TLSVerifier.evaluate(serverTrust: trust, host: normalizedHostKey(space.host), port: port, pinnedCADER: caDER)
            completionHandler(accepted ? .useCredential : .cancelAuthenticationChallenge, accepted ? URLCredential(trust: trust) : nil)
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
