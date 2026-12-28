import Foundation
import os.log

// MARK: - Connection Events
public protocol BroadcastWebSocketDelegate: AnyObject {
    func webSocketDidConnect(tlsCertHash: Data?)
    func webSocketDidDisconnect(error: Error?)
    func webSocketDidReceiveData(_ data: Data)
    func webSocketDidReceiveText(_ text: String)
}

// MARK: - Connection
// The connection used by the screen sharing extension.
public class BroadcastWebSocket: NSObject {
    private var webSocketTask: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private let connection: SupportLog.Connection
    private var connectionID = UUID()
    private let url: URL
    private let relayFingerprint: Data?
    private var tlsCertificateHash: Data?
    private var isConnected: Bool = false
    private var isConnecting: Bool = false

    weak var delegate: BroadcastWebSocketDelegate?

    private let logger = OSLog(
        subsystem: "com.thedevryan.meshagent.ios.BroadcastExtension", category: "WebSocket")

    init(url: URL, connection: SupportLog.Connection, relayFingerprint: Data? = nil) {
        self.connection = connection
        self.url = url
        self.relayFingerprint = relayFingerprint
        super.init()
        setupSession()
    }

    // MARK: - Opening and Closing
    private func setupSession() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 3600
        urlSession = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func connect() {
        guard !isConnected && !isConnecting else {
            os_log(
                "BroadcastWebSocket: ⚠️ Already connected or connecting", log: logger, type: .default
            )
            return
        }

        os_log(
            "BroadcastWebSocket: 🚀 Connecting to %{public}@", log: logger, type: .default,
            url.host ?? "unknown host")
        isConnecting = true
        connectionID = UUID()
        record(.opening)
        webSocketTask = urlSession?.webSocketTask(with: url)
        webSocketTask?.taskDescription = connectionID.uuidString
        webSocketTask?.resume()
    }

    // Adds a line to the support log.
    func record(
        _ stage: SupportLog.ConnectionStage, error: Error? = nil, closeCode: Int? = nil
    ) {
        SupportLog.shared.recordConnection(connection, stage, id: connectionID,
            endpoint: url, task: webSocketTask, error: error, closeCode: closeCode)
    }

    func disconnect() {
        let task = webSocketTask
        webSocketTask = nil
        isConnected = false
        isConnecting = false
        task?.cancel(with: .goingAway, reason: nil)
        urlSession?.finishTasksAndInvalidate()
        urlSession = nil
    }

    // MARK: - Sending
    func send(data: Data, completion: ((Error?) -> Void)? = nil) {
        guard isConnected, webSocketTask != nil else {
            os_log(
                "BroadcastWebSocket: ❌ Cannot send data - not connected", log: logger, type: .error)
            completion?(
                NSError(
                    domain: "BroadcastWebSocket", code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Not connected"]))
            return
        }

        let message = URLSessionWebSocketTask.Message.data(data)
        guard let task = webSocketTask else { return }
        task.send(message) { [weak self, weak task] error in
            if let error = error {
                guard let self, let task, self.webSocketTask === task else {
                    completion?(error)
                    return
                }
                os_log(
                    "BroadcastWebSocket: send error: %{public}@", log: self.logger, type: .error,
                    error.localizedDescription)
                self.record(.sendFailed, error: error)
                if (error as NSError).code == 57 {
                    self.handleConnectionLost(error: error)
                }
            }
            completion?(error)
        }
    }

    func send(text: String, completion: ((Error?) -> Void)? = nil) {
        guard isConnected, webSocketTask != nil else {
            os_log(
                "BroadcastWebSocket: ❌ Cannot send text - not connected", log: logger, type: .error)
            completion?(
                NSError(
                    domain: "BroadcastWebSocket", code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Not connected"]))
            return
        }

        let message = URLSessionWebSocketTask.Message.string(text)
        guard let task = webSocketTask else { return }
        task.send(message) { [weak self, weak task] error in
            if let error = error {
                guard let self, let task, self.webSocketTask === task else {
                    completion?(error)
                    return
                }
                os_log(
                    "BroadcastWebSocket: send error: %{public}@", log: self.logger, type: .error,
                    error.localizedDescription)
                self.record(.sendFailed, error: error)
                if (error as NSError).code == 57 {
                    self.handleConnectionLost(error: error)
                }
            }
            completion?(error)
        }
    }

    // MARK: - Receiving
    private func handleConnectionLost(error: Error) {
        guard isConnected else { return }

        os_log("BroadcastWebSocket: 💥 Connection lost", log: logger, type: .error)
        isConnected = false
        isConnecting = false
        delegate?.webSocketDidDisconnect(error: error)
    }

    private func receiveMessage() {
        guard isConnected || isConnecting else {
            return
        }

        guard let task = webSocketTask else { return }
        task.receive { [weak self, weak task] result in
            guard let self, let task, self.webSocketTask === task else { return }

            switch result {
            case .success(let message):
                switch message {
                case .data(let data):
                    self.delegate?.webSocketDidReceiveData(data)
                case .string(let text):
                    self.delegate?.webSocketDidReceiveText(text)
                @unknown default:
                    break
                }

                // Wait for the next message.
                self.receiveMessage()

            case .failure(let error):
                self.record(.receiveFailed, error: error,
                    closeCode: task.closeCode == .invalid ? nil : task.closeCode.rawValue)
                os_log(
                    "BroadcastWebSocket: receive error: %{public}@", log: self.logger, type: .error,
                    error.localizedDescription)
                self.handleConnectionLost(error: error)
            }
        }
    }
}

// MARK: - Connection Updates From iOS
extension BroadcastWebSocket: URLSessionDelegate, URLSessionWebSocketDelegate {
    public func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        guard self.webSocketTask === webSocketTask else { return }
        os_log("BroadcastWebSocket: ✅ Connection opened", log: logger, type: .default)
        record(.opened)
        isConnected = true
        isConnecting = false
        delegate?.webSocketDidConnect(tlsCertHash: tlsCertificateHash)
        receiveMessage()
    }

    public func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?
    ) {
        guard self.webSocketTask === webSocketTask else { return }
        record(.closed, closeCode: closeCode.rawValue)
        guard isConnected else { return }
        os_log(
            "BroadcastWebSocket: 🔒 Connection closed with code %d", log: logger, type: .default,
            closeCode.rawValue)
        isConnected = false
        isConnecting = false
        delegate?.webSocketDidDisconnect(error: nil)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let description = task.taskDescription, let id = UUID(uuidString: description) else { return }
        SupportLog.shared.recordConnection(connection, .networkTiming, id: id, endpoint: url,
            task: task, metrics: metrics)
    }

    public func urlSession(
        _ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?
    ) {
        guard task === webSocketTask, isConnecting, let error else { return }
        record(.upgradeFailed, error: error)
        isConnecting = false
        delegate?.webSocketDidDisconnect(error: error)
    }

    public func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {

        guard task === webSocketTask else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let connection = self.connection
        let connectionID = self.connectionID
        let endpoint = url
        MeshServerTrust.handleChallenge(
            challenge, endpoint: url, relayFingerprint: relayFingerprint,
            observedHash: &tlsCertificateHash, diagnostic: { stage in
                SupportLog.shared.recordConnection(connection, stage, id: connectionID, endpoint: endpoint, task: task)
            }, completion: completionHandler
        )
    }
}

// MARK: - Random Bytes
extension Data {
    public static func random(length: Int) -> Data {
        var data = Data(count: length)
        _ = data.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, length, $0.baseAddress!)
        }
        return data
    }
}
