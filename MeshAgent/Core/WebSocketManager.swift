import Foundation
import Network

// MARK: - Connection Events
protocol WebSocketManagerDelegate: AnyObject {
    func webSocketDidConnect(tlsCertHash: Data?)
    func webSocketDidDisconnect(error: Error?)
    func webSocketDidReceiveData(_ data: Data)
    func webSocketDidReceiveText(_ text: String)
}

// MARK: - Connection
// One connection to the server or to a session.
class WebSocketManager: NSObject {
    private var webSocketTask: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private let callbackQueue: DispatchQueue?
    private let connection: SupportLog.Connection
    private(set) var connectionID = UUID()
    private let url: URL
    private let relayFingerprint: Data?
    private var tlsCertificateHash: Data?
    private var isConnected: Bool = false
    private var isConnecting: Bool = false
    
    weak var delegate: WebSocketManagerDelegate?
    
    init(url: URL, connection: SupportLog.Connection, relayFingerprint: Data? = nil, callbackQueue: DispatchQueue? = nil) {
        self.callbackQueue = callbackQueue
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
            print("WebSocketManager: Already connected or connecting")
            return
        }
        
        print("WebSocketManager: Connecting to \(url.host ?? "unknown host")")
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

    // MARK: - Local Network Check
    // iOS gives the same error for no internet and for blocked local network access. This finds out which,
    // and writes it to the support log.
    private func diagnoseLocalNetworkAccess(after error: Error) {
        let failure = error as NSError
        guard connection == .agent, failure.domain == NSURLErrorDomain,
            failure.code == NSURLErrorNotConnectedToInternet,
            let host = url.host, let port = NWEndpoint.Port("\(url.port ?? 443)")
        else { return }

        let endpoint = url
        let id = connectionID
        let probe = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let finish: (SupportLog.ConnectionStage) -> Void = { stage in
            guard probe.stateUpdateHandler != nil else { return }
            probe.stateUpdateHandler = nil
            let path = probe.currentPath
            probe.cancel()
            SupportLog.shared.recordConnection(.agent, stage, id: id, endpoint: endpoint, path: path)
        }
        probe.stateUpdateHandler = { state in
            if probe.currentPath?.unsatisfiedReason == .localNetworkDenied {
                finish(.localNetworkAccessDenied)
                return
            }
            switch state {
            case .ready, .failed:
                finish(.localNetworkAccessUndetermined)
            default:
                break
            }
        }
        probe.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            finish(probe.currentPath?.unsatisfiedReason == .localNetworkDenied
                ? .localNetworkAccessDenied : .localNetworkAccessUndetermined)
        }
    }

    func disconnect() {
        guard isConnected || isConnecting else {
            print("WebSocketManager: Already disconnected")
            return
        }
        
        print("WebSocketManager: Disconnecting")
        isConnected = false
        isConnecting = false
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
    }
    
    // MARK: - Sending
    func send(data: Data) {
        guard isConnected, webSocketTask != nil else {
            print("WebSocketManager: Cannot send data - not connected")
            return
        }
        
        let message = URLSessionWebSocketTask.Message.data(data)
        guard let task = webSocketTask else { return }
        task.send(message) { [weak self, weak task] error in
            if let error = error, let self, let task, self.webSocketTask === task {
                self.record(.sendFailed, error: error)
                let socketError = error as NSError
                print("WebSocket send error: \(socketError.domain) (\(socketError.code))")
                // 57 means the connection is already gone.
                if socketError.code == 57 {
                    self.handleConnectionLost(error: error)
                }
            }
        }
    }
    
    // Waits until the data is sent, so a big file doesn't fill the memory.
    func sendAndWait(data: Data) async throws {
        guard let task = webSocketTask else { throw URLError(.networkConnectionLost) }
        do {
            try await task.send(.data(data))
        } catch {
            if webSocketTask === task { record(.sendFailed, error: error) }
            throw error
        }
    }

    func send(text: String) {
        guard isConnected, webSocketTask != nil else {
            print("WebSocketManager: Cannot send text - not connected")
            return
        }
        
        let message = URLSessionWebSocketTask.Message.string(text)
        guard let task = webSocketTask else { return }
        task.send(message) { [weak self, weak task] error in
            if let error = error, let self, let task, self.webSocketTask === task {
                self.record(.sendFailed, error: error)
                let socketError = error as NSError
                print("WebSocket send error: \(socketError.domain) (\(socketError.code))")
                // 57 means the connection is already gone.
                if socketError.code == 57 {
                    self.handleConnectionLost(error: error)
                }
            }
        }
    }
    
    // MARK: - Cleaning Up
    func invalidate() {
        disconnect()
        urlSession?.invalidateAndCancel()
        urlSession = nil
    }

    private func notifyDelegate(_ callback: @escaping (WebSocketManagerDelegate) -> Void) {
        if let callbackQueue {
            callbackQueue.async { [weak self] in
                guard let delegate = self?.delegate else { return }
                callback(delegate)
            }
        } else if let delegate {
            callback(delegate)
        }
    }

    private func handleConnectionLost(error: Error) {
        guard isConnected else { return }
        
        print("WebSocketManager: Connection lost")
        isConnected = false
        isConnecting = false
        notifyDelegate { $0.webSocketDidDisconnect(error: error) }
    }
    
    // MARK: - Receiving
    private func receiveMessage() {
        guard isConnected || isConnecting else {
            print("WebSocketManager: Not receiving - not connected")
            return
        }
        
        guard let task = webSocketTask else { return }
        task.receive { [weak self, weak task] result in
            guard let self, let task, self.webSocketTask === task else { return }
            
            switch result {
            case .success(let message):
                switch message {
                case .data(let data):
                    self.notifyDelegate { $0.webSocketDidReceiveData(data) }
                case .string(let text):
                    self.notifyDelegate { $0.webSocketDidReceiveText(text) }
                @unknown default:
                    break
                }
                
                // Wait for the next message.
                self.receiveMessage()
                
            case .failure(let error):
                self.record(.receiveFailed, error: error,
                    closeCode: task.closeCode == .invalid ? nil : task.closeCode.rawValue)
                let socketError = error as NSError
                print("WebSocket receive error: \(socketError.domain) (\(socketError.code))")
                self.isConnected = false
                self.isConnecting = false
                self.notifyDelegate { $0.webSocketDidDisconnect(error: error) }
            }
        }
    }
}

// MARK: - Connection Updates From iOS
extension WebSocketManager: URLSessionDelegate, URLSessionWebSocketDelegate {
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard self.webSocketTask === webSocketTask else { return }
        print("WebSocketManager: Connection opened")
        record(.opened)
        isConnected = true
        isConnecting = false
        let certificateHash = tlsCertificateHash
        notifyDelegate { $0.webSocketDidConnect(tlsCertHash: certificateHash) }
        receiveMessage()
    }
    
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard self.webSocketTask === webSocketTask else { return }
        record(.closed, closeCode: closeCode.rawValue)
        print("WebSocketManager: Connection closed with code \(closeCode.rawValue)")
        isConnected = false
        isConnecting = false
        notifyDelegate { $0.webSocketDidDisconnect(error: nil) }
    }
    
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let description = task.taskDescription, let id = UUID(uuidString: description) else { return }
        SupportLog.shared.recordConnection(connection, .networkTiming, id: id, endpoint: url,
            task: task, metrics: metrics)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === webSocketTask, isConnecting, let error else { return }
        record(.upgradeFailed, error: error)
        diagnoseLocalNetworkAccess(after: error)
        isConnecting = false
        notifyDelegate { $0.webSocketDidDisconnect(error: error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        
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
