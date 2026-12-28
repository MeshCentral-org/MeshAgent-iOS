import Combine
import CommonCrypto
import DeviceKit
import Foundation
import UIKit

// MARK: - Updates for the App
protocol MeshAgentDelegate: AnyObject {
    func meshAgentDidChangeState(_ state: ConnectionState)
    func meshAgentDidDisconnect()
    func meshAgent(_ agent: MeshAgent, didReportConnectionIssue issue: MeshIssueCode)
    func meshAgentDidReceiveServerInfo(title: String?, subtitle: String?, image: UIImage?)
    func meshAgentDidReceiveUserInfo(_ userInfo: MeshUserInfo)
    func meshAgentDidCreateTunnel(_ tunnel: MeshTunnel)
    func meshAgentDidRemoveTunnel(_ tunnel: MeshTunnel)
}

// Stays connected to MeshCentral and handles messages from the server.
class MeshAgent {
    let host: String
    let serverCertHash: String
    let deviceGroupId: String

    weak var delegate: MeshAgentDelegate?

    private var agentSocket: WebSocketManager?
    private var state: ConnectionState = .disconnected {
        didSet {
            DispatchQueue.main.async {
                self.delegate?.meshAgentDidChangeState(self.state)
            }
        }
    }

    private var nonce: Data?
    private var serverNonce: Data?
    private var verifiedServer = false
    private var lastReportedIssue: MeshIssueCode?
    private var serverTlsCertHash: Data?
    private var connectionTimer: Timer?
    private var authenticationTimer: Timer?
    private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid
    private var backgroundKeepAliveTimer: Timer?
    private var foregroundKeepAliveTimer: Timer?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var shouldReconnect: Bool = true
    private var waitingForBroadcastAgent = false
    // The last share that took over the connection.
    private var lastBroadcastTakeover: String?
    
    private var auth2FAUrlString: String?

    var tunnels: [MeshTunnel] = []

    init(host: String, certHash: String, deviceGroupId: String) {
        self.host = host
        self.serverCertHash = certHash
        self.deviceGroupId = deviceGroupId
        lastBroadcastTakeover = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios")?
            .string(forKey: "broadcastAgentLastTakeover")
        installLifecycleObservers()
        saveCredentialsToAppGroup()

    }

    // MARK: - Sharing the Pairing With the Extension
    private func saveCredentialsToAppGroup() {
        guard let sharedDefaults = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios")
        else {
            print("MeshAgent: Failed to access App Group for saving credentials")
            return
        }

        sharedDefaults.set(host, forKey: "serverHost")
        sharedDefaults.set(serverCertHash, forKey: "serverCertHash")
        sharedDefaults.set(deviceGroupId, forKey: "deviceGroupId")

        print("MeshAgent: ✅ Saved credentials to App Group for Broadcast Extension")
    }

    deinit {
        print("MeshAgent: Deinit")
        connectionTimer?.invalidate()
        disconnectAgentSocket()
        stopBackgroundHold(reason: "deinit")
        lifecycleObservers.forEach { NotificationCenter.default.removeObserver($0) }
        lifecycleObservers.removeAll()
    }

    // MARK: - Starting and Stopping
    func start() {
        guard !broadcastOwnsAgentConnection else { return }
        // Don't start twice.
        guard state == .disconnected || state == .reconnecting else {
            print("MeshAgent: Already connecting/connected, ignoring duplicate start")
            return
        }
        
        state = .connecting
        shouldReconnect = true

        nonce = nil
        verifiedServer = false
        serverNonce = nil
        serverTlsCertHash = nil

        guard let url = URL(string: "wss://\(host)/agent.ashx"), url.host != nil else {
            SupportLog.shared.recordConnection(.agent, .invalidEndpoint, issue: .agentConnectionFailed)
            reportIssue(.agentConnectionFailed)
            stop(reason: "Invalid agent URL")
            return
        }
        print("MeshAgent: Starting connection to \(url.host ?? "unknown host")")
        SupportLog.shared.record(.agentConnectionStarted)
        let socket = WebSocketManager(url: url, connection: .agent, callbackQueue: .main)
        socket.delegate = self
        agentSocket = socket
        socket.connect()
        startAuthenticationTimer()
    }

    func stop(reason: String = "Unknown") {
        if state != .disconnected {
            SupportLog.shared.record(.agentStopped)
        }
        print("MeshAgent: Stopping - Reason: \(reason)")
        connectionTimer?.invalidate()
        connectionTimer = nil
        stopAuthenticationTimer()
        stopBackgroundHold(reason: "stop")
        stopForegroundKeepAliveTimer()
        shouldReconnect = false

        let tunnelsToStop = tunnels
        for tunnel in tunnelsToStop {
            tunnel.stop()
            // A session that never started is still in the list, so remove it here.
            if tunnels.contains(where: { $0.id == tunnel.id }) {
                removeTunnel(tunnel)
            }
        }

        disconnectAgentSocket()

        state = .disconnected
        delegate?.meshAgentDidDisconnect()
    }

    // MARK: - Sending to the Server
    // Tells the server the app version, the push token and what the app supports.
    func sendCoreInfo() {
        let appVersion =
            Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"

        let info: [String: Any] = [
            "action": "coreinfo",
            "value": "iOS Agent v\(appVersion)",
            "caps": 13,  // Added together: 1 = Desktop, 4 = Files, 8 = Console
        ]

        if let token = AppState.shared.pushToken {
            var mutableInfo = info
            mutableInfo["pmt"] = token
            print("MeshAgent: Sending coreinfo with push token")
            SupportLog.shared.record(.agentCoreInfoWithPush)
            sendJSON(mutableInfo)
        } else {
            print("MeshAgent: ⚠️ Sending coreinfo WITHOUT push token (token is nil)")
            SupportLog.shared.record(.agentCoreInfoWithoutPush)
            sendJSON(info)
        }
    }

    func sendBatteryInfo() {
        let batteryInfo = DeviceInfo.getBatteryInfo()
        sendJSON(batteryInfo)
    }

    func sendNetworkInfo(force: Bool = false) {
        let networkInfo: [String: Any] = [
            "action": "netinfo",
            "netif2": DeviceInfo.getNetworkInfo(),
        ]
        sendJSON(networkInfo)
    }

    // Only sent if something changed since the server last asked.
    func sendSystemInfo(hash: String?) {
        var sysInfo = DeviceInfo.getSystemInfo()
        sysInfo["brand"] = "Apple"
        sysInfo["modelIdentifier"] = sysInfo["model"]
        sysInfo["model"] = Device.current.description
        let battery = DeviceInfo.batterySnapshot()
        if battery.level >= 0 { sysInfo["batteryPercent"] = battery.level }
        sysInfo["batteryStatus"] = battery.status
        let identifiers = ["storage_devices": DeviceInfo.getStorageInfo()]

        let hardware: [String: Any] = [
            "mobile": sysInfo,
            "identifiers": identifiers,
        ]

        let data: [String: Any] = ["hardware": hardware]

        // The hash lets the server tell if anything changed.
        if let jsonData = try? JSONSerialization.data(withJSONObject: data, options: .sortedKeys),
            let jsonString = String(data: jsonData, encoding: .utf8)
        {
            let calculatedHash = jsonString.sha384()

            if hash == nil || hash != calculatedHash {
                var finalData = data
                finalData["hash"] = calculatedHash

                let response: [String: Any] = [
                    "action": "sysinfo",
                    "data": finalData,
                ]

                sendJSON(response, asciiOnly: true)
            }
        }
    }

    func requestUserInfo(userId: String) {
        let request: [String: Any] = [
            "action": "getUserImage",
            "userid": userId,
        ]
        sendJSON(request)
    }

    func requestServerInfo() {
        let request: [String: Any] = [
            "action": "getServerImage",
            "agent": "ios",
        ]
        sendJSON(request)
    }

    // Sends the answer to a sign-in request. The address goes back exactly as it arrived.
    func send2FAResponse(url: URL, approved: Bool) {
        let urlString = AppState.shared.auth2FAUrlString ?? url.absoluteString
        
        let response: [String: Any] = [
            "action": "2faauth",
            "url": urlString,
            "approved": approved,
        ]
        sendJSON(response)
    }

    func sendConsoleResponse(_ message: String, sessionId: String?) {
        var response: [String: Any] = [
            "action": "msg",
            "type": "console",
            "value": message,
        ]

        if let sessionId = sessionId {
            response["sessionid"] = sessionId
        }

        sendJSON(response)
    }

    private func sendJSON(_ dictionary: [String: Any], asciiOnly: Bool = false) {
        guard state == .connected else {
            print("MeshAgent: Cannot send JSON - not connected (state: \(state))")
            return
        }

        guard let jsonData = try? JSONSerialization.data(withJSONObject: dictionary) else {
            print("MeshAgent: Failed to serialize JSON")
            return
        }
        // MeshCentral expects these as data, not text.
        agentSocket?.send(data: asciiOnly ? Self.asciiJSON(jsonData) : jsonData)
    }

    private static func asciiJSON(_ jsonData: Data) -> Data {
        // MeshCentral reads these messages as Latin-1, so other characters are sent as JSON escapes.
        guard jsonData.contains(where: { $0 >= 128 }) else { return jsonData }
        var escaped = Data()
        for codeUnit in String(decoding: jsonData, as: UTF8.self).utf16 {
            if codeUnit < 128 {
                escaped.append(UInt8(codeUnit))
            } else {
                escaped.append(contentsOf: String(format: "\\u%04x", Int(codeUnit)).utf8)
            }
        }
        return escaped
    }

    // MARK: - Signing In
    // Command 1 from the server. Its fingerprint must match the certificate we saw.
    private func handleServerAuthRequest(_ data: Data) {
        guard data.count == 98, nonce != nil, serverNonce == nil else {
            print("Invalid server auth request size")
            agentSocket?.record(.malformedAuthChallenge)
            reportIssue(.serverAuthenticationFailed)
            stop(reason: "Invalid server auth request size")
            return
        }

        let receivedCertHash = data.subdata(in: 2..<50)
        guard receivedCertHash == serverTlsCertHash else {
            print("Server certificate hash mismatch")
            agentSocket?.record(.tlsHashMismatch)
            reportIssue(.serverAuthenticationFailed)
            stop(reason: "Server certificate hash mismatch")
            return
        }

        let serverNonce = data.subdata(in: 50..<98)
        self.serverNonce = serverNonce
    }

    // Only sent after the server has passed every check.
    private func sendIdentity(serverTlsCertHash: Data, serverNonce: Data, nonce: Data) {
        // Sign this connection to prove who we are.
        guard
            let signature = CertificateManager.shared.signAuthData(
                serverCertHash: serverTlsCertHash,
                serverNonce: serverNonce,
                clientNonce: nonce
            )
        else {
            print("Failed to sign auth data")
            agentSocket?.record(.agentSigningFailed)
            reportIssue(.serverAuthenticationFailed)
            stop(reason: "Failed to sign auth data")
            return
        }

        // The certificate goes along with it.
        guard let agentCert = CertificateManager.shared.getAgentCertificate() else {
            print("No agent certificate")
            agentSocket?.record(.missingAgentCertificate)
            reportIssue(.serverAuthenticationFailed)
            stop(reason: "No agent certificate")
            return
        }

        // Command 2: certificate length, certificate, signature
        var response = Data([0, 2])
        let certLen = UInt16(agentCert.count)
        response.append(Data([UInt8(certLen >> 8), UInt8(certLen & 0xFF)]))
        response.append(agentCert)
        response.append(signature)

        print("MeshAgent: Sending auth response - command: 2, certLen: \(certLen), signatureLen: \(signature.count), total: \(response.count) bytes")
        agentSocket?.send(data: response)
        SupportLog.shared.record(.agentIdentityResponseSent)
    }

    // Command 2 from the server. This proves it is the server from the pairing link.
    private func handleServerCertificate(_ data: Data) {
        guard !verifiedServer, data.count > 4, let serverTlsCertHash, let nonce, let serverNonce else { return }

        let certLen = Int(UInt16(data[2]) << 8 | UInt16(data[3]))
        guard data.count >= 4 + certLen else {
            agentSocket?.record(.malformedServerIdentity)
            return
        }

        let certData = data.subdata(in: 4..<(4 + certLen))
        let signatureData = data.subdata(in: (4 + certLen)..<data.count)

        // The certificate must match the pairing link, and the signature must match this connection.
        guard
            CertificateManager.shared.verifyServerCertificate(
                certData: certData,
                expectedHash: serverCertHash,
                signature: signatureData,
                serverTlsCertHash: serverTlsCertHash,
                clientNonce: nonce,
                serverNonce: serverNonce
            )
        else {
            print("Server certificate verification failed")
            agentSocket?.record(.serverIdentityRejected)
            reportIssue(.serverAuthenticationFailed)
            stop(reason: "Server certificate verification failed")
            return
        }

        verifiedServer = true
        SupportLog.shared.record(.agentServerVerified)
        sendIdentity(serverTlsCertHash: serverTlsCertHash, serverNonce: serverNonce, nonce: nonce)
        sendDeviceInfo()
    }

    // Command 3 tells the server about this device. The order of these fields matters.
    private func sendDeviceInfo() {
        let deviceNameData = Data(DeviceInfo.effectiveAgentDeviceName.utf8)

        let groupIdData = Data(
            base64Encoded: deviceGroupId.replacingOccurrences(of: "$", with: "/")
                .replacingOccurrences(of: "@", with: "+"))!

        var payload = Data()
        payload.append(Data([0, 3]))  // Command 3
        payload.append(Data([0, 0, 0, 1]))  // Version of this message
        payload.append(Data([0, 0, 0, 46]))  // 46 = Apple iOS
        payload.append(Data([0, 0, 0, 0]))  // Agent version
        payload.append(Data([0, 0, 0, 3]))  // 3 = Mobile
        payload.append(groupIdData)  // Device group, 48 bytes
        payload.append(Data([0, 0, 0, 12]))  // Added together: 4 = Files, 8 = Console

        let nameLen = UInt16(deviceNameData.count)
        payload.append(Data([UInt8(nameLen >> 8), UInt8(nameLen & 0xFF)]))
        payload.append(deviceNameData)

        agentSocket?.send(data: payload)
    }

    // MARK: - Messages From the Server
    private func processJSONMessage(_ jsonString: String) {
        guard let data = jsonString.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let action = json["action"] as? String
        else {
            return
        }

        switch action {
        case "ping":
            sendJSON(["action": "pong"])

        case "pong":
            break

        case "sysinfo":
            let hash = json["hash"] as? String
            sendSystemInfo(hash: hash)

        case "netinfo":
            sendNetworkInfo(force: true)

        case "openUrl":
            if let urlString = json["url"] as? String, let url = URL(string: urlString) {
                DispatchQueue.main.async {
                    UIApplication.shared.open(url)
                }
            }

        case "msg":
            handleMessageCommand(json)

        case "getUserImage":
            handleUserImage(json)

        case "getServerImage", "serverInfo":
            handleServerImage(json)

        case "iplocation":
            break

        case "toast":
            // A short pop-up message.
            let message = json["value"] as? String ?? json["msg"] as? String ?? "Server message"
            DispatchQueue.main.async {
                NotificationManager.shared.showToast(message: message)
            }

        default:
            print("Unhandled action: \(action)")
        }
    }

    // MARK: - Session Requests and Alerts
    private func handleMessageCommand(_ json: [String: Any]) {
        guard let type = json["type"] as? String else { return }

        switch type {
        // The operator closed the viewer before sharing started.
        case "desktopRequestClosed":
            guard let relayID = json["relayid"] as? String, !relayID.isEmpty,
                let tunnel = tunnels.first(where: { tunnel in
                    tunnel.usage == 2 && URLComponents(url: tunnel.url, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "id" })?.value == relayID
                })
            else { return }
            tunnel.stop()

        case "console":
            if let value = json["value"] as? String,
                let sessionId = json["sessionid"] as? String
            {
                ConsoleHandler.shared.processCommand(value, sessionId: sessionId, agent: self)
            }

        case "tunnel":
            // No address means the server wants to close a session.
            if json["value"] == nil || json["value"] is NSNull || (json["value"] as? String)?.isEmpty == true {
                if let sessionId = json["sessionid"] as? String {
                    // Close the session it named.
                    if let tunnel = tunnels.first(where: { $0.metadata["sessionid"] as? String == sessionId }) {
                        print("MeshAgent: Server requested tunnel closure (sessionid: \(sessionId))")
                        tunnel.stop()
                    }
                } else {
                    // It didn't name one, so close every session of that type.
                    if let usage = json["usage"] as? Int {
                        let matchingTunnels = tunnels.filter { $0.usage == usage }
                        print("MeshAgent: Server requested closure of \(matchingTunnels.count) tunnel(s) with usage \(usage)")
                        matchingTunnels.forEach { $0.stop() }
                    }
                }
                return
            }
            
            if let urlString = json["value"] as? String {
                var finalUrl = urlString
                // */ stands for the server we are connected to.
                if urlString.hasPrefix("*/") {
                    let hostDns = host.components(separatedBy: "/").first ?? host
                    finalUrl = "wss://\(hostDns)\(urlString.dropFirst())"
                }

                guard let url = URL(string: finalUrl), url.scheme?.lowercased() == "wss",
                    url.host != nil, url.user == nil, url.password == nil
                else { return }

                guard !tunnels.contains(where: { $0.url == url }) else {
                    print("MeshAgent: Duplicate relay request ignored")
                    return
                }

                // The fingerprint the session's certificate should have.
                let relayFingerprint: Data?
                if let hex = json["servertlshash"] as? String, !hex.isEmpty {
                    relayFingerprint = MeshServerTrust.relayFingerprint(hex)
                } else if let control = URL(string: "wss://\(host)/agent.ashx"),
                    control.host?.lowercased() == url.host?.lowercased(),
                    (control.port ?? 443) == (url.port ?? 443)
                {
                    relayFingerprint = serverTlsCertHash
                } else {
                    relayFingerprint = nil
                }
                
                // Only one screen session at a time.
                let tunnel = MeshTunnel(url: url, metadata: json, agent: self, relayFingerprint: relayFingerprint)

                if tunnel.usage == 2, tunnels.contains(where: { $0.usage == 2 }) {
                    print("MeshAgent: ⚠️ Duplicate desktop tunnel request ignored.")
                    return
                }

                // Refuse it here if screen sharing is off, so it never shows on the home screen.
                if tunnel.usage == 2 && !AppState.shared.allowScreenSessions {
                    print("MeshAgent: Desktop session rejected (disabled in settings)")
                    DispatchQueue.main.async {
                        NotificationManager.shared.showNotification(
                            title: "Mesh Agent",
                            body: MeshIssueCode.sessionDisabled.message
                        )
                    }
                    return
                }

                tunnels.append(tunnel)
                delegate?.meshAgentDidCreateTunnel(tunnel)

                // Keep the connection busy during a session.
                if tunnels.count == 1 {
                    startForegroundKeepAliveTimer()
                }

                tunnel.start()
            }

        case "alertbox", "messagebox":
            // A message with a title.
            let message = json["value"] as? String ?? json["msg"] as? String ?? "Server message"
            let title = json["title"] as? String ?? "Alert"
            
            DispatchQueue.main.async {
                NotificationManager.shared.showAlert(title: title, message: message)
                NotificationManager.shared.showNotification(title: title, body: message)
            }

        case "toast":
            // A short pop-up message.
            let message = json["value"] as? String ?? json["msg"] as? String ?? "Server message"
            
            DispatchQueue.main.async {
                NotificationManager.shared.showToast(message: message)
            }

        default:
            print("Unhandled message type: \(type)")
        }
    }

    // MARK: - Names and Pictures
    // The operator's name and picture.
    private func handleUserImage(_ json: [String: Any]) {
        guard let userId = json["userid"] as? String else { return }

        let realName = json["realname"] as? String
        var userImage: UIImage? = nil

        if let imageString = json["image"] as? String,
            imageString.hasPrefix("data:image/jpeg;base64,")
        {
            let base64String = String(imageString.dropFirst(23))
            if let imageData = Data(base64Encoded: base64String) {
                userImage = UIImage(data: imageData)
            }
        }

        let userInfo = MeshUserInfo(userId: userId, realName: realName, image: userImage)
        delegate?.meshAgentDidReceiveUserInfo(userInfo)
    }

    // The server's name and picture.
    private func handleServerImage(_ json: [String: Any]) {
        let title = json["title"] as? String
        let subtitle = json["subtitle"] as? String
        var serverImage: UIImage? = nil

        if let imageString = json["image"] as? String,
            imageString.hasPrefix("data:image/jpeg;base64,")
        {
            let base64String = String(imageString.dropFirst(23))
            if let imageData = Data(base64Encoded: base64String) {
                serverImage = UIImage(data: imageData)
            }
        }

        delegate?.meshAgentDidReceiveServerInfo(
            title: title, subtitle: subtitle, image: serverImage)
        
        // Also show it as a notification.
        if let title = title, !title.isEmpty {
            let body = subtitle ?? "Server message"
            DispatchQueue.main.async {
                NotificationManager.shared.showNotification(title: title, body: body)
            }
        }
    }

    // MARK: - Removing a Session
    func removeTunnel(_ tunnel: MeshTunnel) {
        let wasRemoved = tunnels.contains { $0.id == tunnel.id }
        tunnels.removeAll { $0.id == tunnel.id }
        
        if wasRemoved {
            print("MeshAgent: Removed tunnel (usage: \(tunnel.usage), id: \(tunnel.id), remaining: \(tunnels.count))")
            delegate?.meshAgentDidRemoveTunnel(tunnel)
        } else {
            print("MeshAgent: ⚠️ Attempted to remove tunnel that wasn't in list (usage: \(tunnel.usage), id: \(tunnel.id))")
        }

        // No sessions left.
        if tunnels.isEmpty {
            stopForegroundKeepAliveTimer()
        }
    }

    // MARK: - Timers
    // Send something small every 30 seconds so the connection isn't closed for being quiet.
    private func startConnectionTimer() {
        connectionTimer?.invalidate()
        connectionTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) {
            [weak self] _ in
            guard let self = self else { return }
            self.agentSocket?.send(data: Data([0x00]))
            self.sendNetworkUpdate()
        }
    }
    
    private func startAuthenticationTimer() {
        stopAuthenticationTimer()
        authenticationTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: false) {
            [weak self] _ in
            guard let self = self else { return }
            // Give up if we aren't signed in after 10 seconds.
            if self.state == .authenticating || self.state == .connecting {
                print("MeshAgent: ⏱️ Authentication timeout (10s) - still authenticating, disconnecting")
                self.agentSocket?.record(self.state == .connecting ? .socketOpenTimedOut : .meshAuthenticationTimedOut)
                self.reportIssue(.authenticationTimedOut)
                self.stopAuthenticationTimer()
                self.shouldReconnect = false
                self.state = .disconnected
                self.disconnectAgentSocket()
                // Update the home screen.
                DispatchQueue.main.async {
                    self.delegate?.meshAgentDidDisconnect()
                }
            }
        }
    }
    
    private func stopAuthenticationTimer() {
        authenticationTimer?.invalidate()
        authenticationTimer = nil
    }
    
    @discardableResult
    private func sendNetworkUpdate() -> Bool {
        sendNetworkInfo()
        return true
    }

    // MARK: - Staying Connected in the Background
    private func installLifecycleObservers() {
        guard lifecycleObservers.isEmpty else { return }
        let center = NotificationCenter.default
        lifecycleObservers.append(
            center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.startBackgroundHold()
            })
        lifecycleObservers.append(
            center.addObserver(
                forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.stopBackgroundHold(reason: "foreground")
                self.invalidateSocketReplacedByBroadcast()
                self.attemptReconnectIfNeeded()
            })
    }

    private func startBackgroundHold() {
        // iOS only gives us a short time, so only ask for it during a session.
        let hasActiveTunnels = !tunnels.isEmpty
        let isBroadcasting = AppState.shared.isBroadcasting
        guard hasActiveTunnels || isBroadcasting else { return }
        guard backgroundTaskId == .invalid else { return }
        guard state == .connected || state == .authenticating || state == .connecting else {
            return
        }
        guard UIApplication.shared.applicationState != .active else { return }

        print(
            "MeshAgent: Starting background keep-alive task (tunnels:\(tunnels.count), broadcasting:\(isBroadcasting))"
        )
        backgroundTaskId = UIApplication.shared.beginBackgroundTask(withName: "MeshAgentKeepAlive")
        { [weak self] in
            self?.stopBackgroundHold(reason: "expired")
        }
        if backgroundTaskId != .invalid {
            startBackgroundKeepAliveTimer()
        }
    }

    private func stopBackgroundHold(reason: String) {
        backgroundKeepAliveTimer?.invalidate()
        backgroundKeepAliveTimer = nil
        guard backgroundTaskId != .invalid else { return }
        let taskId = backgroundTaskId
        backgroundTaskId = .invalid
        UIApplication.shared.endBackgroundTask(taskId)
        print("MeshAgent: Ended background task (\(reason))")
    }

    private func startForegroundKeepAliveTimer() {
        guard foregroundKeepAliveTimer == nil else { return }
        DispatchQueue.main.async { [self] in
            self.foregroundKeepAliveTimer = Timer.scheduledTimer(
                withTimeInterval: 15, repeats: true
            ) { [weak self] _ in
                self?.sendKeepAlive()
            }
        }
    }

    private func stopForegroundKeepAliveTimer() {
        foregroundKeepAliveTimer?.invalidate()
        foregroundKeepAliveTimer = nil
    }

    private func startBackgroundKeepAliveTimer() {
        let interval: TimeInterval = AppState.shared.isBroadcasting ? 10 : 20
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.sendKeepAlive()
        }
        backgroundKeepAliveTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: - Handing Over to the Extension
    // The extension updates this while it's connected. After 45 seconds without an update, we take over.
    private var broadcastOwnsAgentConnection: Bool {
        guard let defaults = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios"),
            let owner = defaults.dictionary(forKey: "broadcastAgentOwner"),
            let requestID = owner["id"] as? String,
            let updatedAt = owner["updatedAt"] as? Double,
            Date().timeIntervalSince1970 - updatedAt < 45
        else { return false }
        return defaults.dictionary(forKey: "broadcastRelayRequest")?["id"] as? String == requestID
    }

    // Our old connection stopped working when the extension took over, so close it.
    private func invalidateSocketReplacedByBroadcast() {
        guard let takeover = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios")?
            .string(forKey: "broadcastAgentLastTakeover"),
            takeover != lastBroadcastTakeover
        else { return }
        lastBroadcastTakeover = takeover
        waitingForBroadcastAgent = true
        disconnectAgentSocket()
        stopAuthenticationTimer()
        connectionTimer?.invalidate()
        connectionTimer = nil
        state = .disconnected
    }

    // Sharing has ended, so connect again.
    func resumeAfterBroadcastIfNeeded() {
        invalidateSocketReplacedByBroadcast()
        if broadcastOwnsAgentConnection {
            waitingForBroadcastAgent = true
            return
        }
        guard waitingForBroadcastAgent, UIApplication.shared.applicationState == .active
        else { return }
        waitingForBroadcastAgent = false
        attemptReconnectIfNeeded()
    }

    private func attemptReconnectIfNeeded() {
        guard shouldReconnect, state == .disconnected || state == .reconnecting else { return }
        start()
    }

    private func sendKeepAlive() {
        guard agentSocket != nil else { return }

        // One empty byte
        agentSocket?.send(data: Data([0x00]))

        // Send network details too during a session.
        if !tunnels.isEmpty {
            sendNetworkUpdate()
        }
    }
}

// MARK: - Server Connection
extension MeshAgent: WebSocketManagerDelegate {
    func webSocketDidConnect(tlsCertHash: Data?) {
        SupportLog.shared.record(.agentSocketOpened)
        print("MeshAgent: Control socket connected, TLS cert hash: \(tlsCertHash != nil ? "present" : "nil")")
        
        // Don't sign in twice.
        guard state == .connecting, nonce == nil else {
            print("MeshAgent: Already authenticating, ignoring duplicate connection notification")
            return
        }
        
        state = .authenticating
        startAuthenticationTimer()

        guard let certHash = tlsCertHash else {
            print("MeshAgent: No TLS cert hash, cannot authenticate")
            agentSocket?.record(.missingTLSHash)
            reportIssue(.serverAuthenticationFailed)
            stop(reason: "No TLS certificate hash")
            return
        }

        serverTlsCertHash = certHash
        nonce = Data.random(length: 48)

        // Command 1 starts the sign-in: certificate fingerprint and 48 random bytes.
        var authRequest = Data([0, 1])
        authRequest.append(certHash)
        authRequest.append(nonce!)
        print("MeshAgent: Sending authentication request (size: \(authRequest.count))")
        SupportLog.shared.record(.agentAuthRequestSent)
        agentSocket?.send(data: authRequest)
    }

    func webSocketDidDisconnect(error: Error?) {
        guard let socket = agentSocket else { return }
        let connectionID = socket.connectionID
        let endpoint = URL(string: "wss://\(host)/agent.ashx")
        SupportLog.shared.record(.agentDisconnected,
            issue: error.map { MeshIssueCode.connectionFailure($0, fallback: .agentConnectionFailed) })
        print("MeshAgent: Agent socket disconnected: \(error?.localizedDescription ?? "No error")")
        disconnectAgentSocket()
        stopAuthenticationTimer()
        connectionTimer?.invalidate()
        connectionTimer = nil
        // The extension is connected instead, so don't try again yet.
        if broadcastOwnsAgentConnection {
            state = .disconnected
            waitingForBroadcastAgent = true
            return
        }
        state = shouldReconnect ? .reconnecting : .disconnected

        if UIApplication.shared.applicationState == .active {
            reportIssue(.connectionFailure(error, fallback: .agentConnectionFailed))
        }

        let retryDelay: TimeInterval = 2
        if shouldReconnect {
            SupportLog.shared.recordConnection(.agent, .retryScheduled, id: connectionID,
                endpoint: endpoint, retryAt: Date().addingTimeInterval(retryDelay))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay) { [weak self] in
            guard let self, self.shouldReconnect,
                UIApplication.shared.applicationState != .background
            else { return }
            SupportLog.shared.recordConnection(.agent, .retryStarted, id: connectionID, endpoint: endpoint)
            self.start()
        }
    }

    private func reportIssue(_ issue: MeshIssueCode) {
        delegate?.meshAgent(self, didReportConnectionIssue: issue)
        guard issue != lastReportedIssue else { return }
        lastReportedIssue = issue
        SupportLog.shared.record(.agentIssue, issue: issue)
    }

    private func disconnectAgentSocket() {
        agentSocket?.delegate = nil
        agentSocket?.invalidate()
        agentSocket = nil
    }

    func webSocketDidReceiveData(_ data: Data) {
        guard data.count >= 2 else { return }

        // Messages start with a {. Only accept them once we are signed in.
        if data[0] == 0x7B {
            guard state == .connected else { return }
            if let jsonString = String(data: data, encoding: .utf8) {
                processJSONMessage(jsonString)
            }
            return
        }

        // Anything else starts with a command number.
        let command = Int(data[0]) << 8 | Int(data[1])

        switch command {
        case 1:  // The server's challenge
            guard state == .authenticating else { return }
            handleServerAuthRequest(data)

        case 2:  // The server's identity
            guard state == .authenticating else { return }
            handleServerCertificate(data)

        case 4:  // The server accepted this device
            guard state == .authenticating, verifiedServer else { return }
            print("MeshAgent: ✅ Authentication confirmed (command 4 received)")
            stopAuthenticationTimer()
            agentSocket?.record(.authenticationCompleted)
            SupportLog.shared.record(.agentAuthenticated)
            lastReportedIssue = nil
            state = .connected
            startConnectionTimer()
            sendCoreInfo()
            sendBatteryInfo()
            sendNetworkInfo()
            sendSystemInfo(hash: nil)
            requestServerInfo()

        default:
            print("Unknown command: \(command)")
        }
    }

    func webSocketDidReceiveText(_ text: String) {
        guard state == .connected else { return }
        processJSONMessage(text)
    }
}

// MARK: - Random Bytes
extension Data {
    static func random(length: Int) -> Data {
        var data = Data(count: length)
        _ = data.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, length, $0.baseAddress!)
        }
        return data
    }
}

// MARK: - SHA-384
extension String {
    func sha384() -> String {
        guard let data = self.data(using: .utf8) else { return "" }
        var hash = [UInt8](repeating: 0, count: Int(CC_SHA384_DIGEST_LENGTH))
        data.withUnsafeBytes {
            _ = CC_SHA384($0.baseAddress, CC_LONG(data.count), &hash)
        }
        return hash.map { String(format: "%02x", $0) }.joined()
    }
}

// The size of a SHA-384 hash in bytes.
private let CC_SHA384_DIGEST_LENGTH = 48
