import Foundation
import Security
import UserNotifications
import os.log

// Keeps the device connected to MeshCentral while the screen is shared. iOS can pause the app
// then, so the extension takes over the connection until sharing ends.
final class BroadcastAgentConnection: BroadcastWebSocketDelegate {
    private let config: BroadcastMeshAuth.BroadcastConfig
    private let socket: BroadcastWebSocket
    private let requestID: String
    private let defaults: UserDefaults
    private let agentCertificate: Data
    private let groupID: Data
    private let logger = OSLog(
        subsystem: "com.thedevryan.meshagent.ios.BroadcastExtension", category: "ControlSocket")
    private var clientNonce: Data?
    private var serverNonce: Data?
    private var tlsHash: Data?
    private var sentIdentity = false
    private var authenticated = false
    private var keepAlive: DispatchSourceTimer?
    private var active = false

    private let queue = DispatchQueue(label: "com.thedevryan.meshagent.broadcast-control")
    private let bridge: BroadcastConsoleBridge?
    private var consoleTimer: DispatchSourceTimer?
    private var consoleBridgeReady = false
    private var pendingConsole: [UUID: (sessionID: String, expiresAt: TimeInterval)] = [:]

    init?(requestID: String) {
        guard let config = BroadcastMeshAuth.BroadcastConfig.load(),
            let defaults = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios"),
            let url = URL(string: "wss://\(config.serverHost)/agent.ashx"),
            url.host != nil,
            let certificate = BroadcastMeshAuth.getAgentCertificate(),
            certificate.count <= Int(UInt16.max),
            BroadcastMeshAuth.getPrivateKey() != nil,
            let groupID = Data(base64Encoded: config.deviceGroupId
                .replacingOccurrences(of: "$", with: "/")
                .replacingOccurrences(of: "@", with: "+")),
            groupID.count == 48
        else { return nil }

        self.config = config
        self.requestID = requestID
        bridge = BroadcastConsoleBridge(requestID: requestID)
        self.defaults = defaults
        self.agentCertificate = certificate
        self.groupID = groupID
        socket = BroadcastWebSocket(url: url, connection: .broadcastAgent)
        socket.delegate = self
    }

    // MARK: - Starting and Stopping
    func start() {
        queue.async { self.startConnection() }
    }

    private func startConnection() {
        guard defaults.dictionary(forKey: "broadcastRelayRequest")?["id"] as? String == requestID
        else { return }
        active = true
        renewOwnership()
        socket.connect()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 12, repeating: .seconds(20))
        timer.setEventHandler { [weak self] in
            guard let self, self.active else { return }
            if self.authenticated {
                self.renewOwnership()
                self.socket.send(data: Data([0]))
            } else {
                os_log("Broadcast: Control authentication timed out", log: self.logger, type: .error)
                self.stopConnection()
            }
        }
        keepAlive = timer
        timer.resume()
    }

    func stop() {
        queue.async { self.stopConnection() }
    }

    private func stopConnection() {
        guard active else { return }
        active = false
        keepAlive?.cancel()
        keepAlive = nil
        consoleTimer?.cancel()
        consoleTimer = nil
        consoleBridgeReady = false
        pendingConsole.removeAll()
        bridge?.remove()
        socket.delegate = nil
        socket.disconnect()
        if defaults.dictionary(forKey: "broadcastAgentOwner")?["id"] as? String == requestID {
            defaults.removeObject(forKey: "broadcastAgentOwner")
        }
    }

    // MARK: - Who Owns the Connection
    // Tells the app that the extension is connected, so they don't both connect.
    private func renewOwnership() {
        guard defaults.dictionary(forKey: "broadcastRelayRequest")?["id"] as? String == requestID
        else { return }
        defaults.set(
            ["id": requestID, "updatedAt": Date().timeIntervalSince1970, "authenticated": authenticated],
            forKey: "broadcastAgentOwner"
        )
    }

    // MARK: - Signing In
    func webSocketDidConnect(tlsCertHash: Data?) {
        queue.async { [weak self] in self?.handleOpen(tlsCertHash: tlsCertHash) }
    }

    // Send the server's certificate fingerprint and 48 random bytes.
    private func handleOpen(tlsCertHash: Data?) {
        guard active else { return }
        guard let tlsCertHash else {
            socket.record(.missingTLSHash)
            stopConnection()
            return
        }
        let nonce = Data.random(length: 48)
        tlsHash = tlsCertHash
        clientNonce = nonce
        var request = Data([0, 1])
        request.append(tlsCertHash)
        request.append(nonce)
        socket.send(data: request)
    }

    func webSocketDidDisconnect(error: Error?) {
        queue.async { [weak self] in
            guard let self, self.active else { return }
            SupportLog.shared.record(.broadcastAgentDisconnected,
                issue: error.map { MeshIssueCode.connectionFailure($0, fallback: .agentConnectionFailed) },
                session: UUID(uuidString: self.requestID))
            let code = (error as NSError?)?.code ?? 0
            os_log("Broadcast: Control socket closed (%ld)", log: self.logger, type: .default, code)
            self.stopConnection()
        }
    }

    func webSocketDidReceiveData(_ data: Data) {
        queue.async { [weak self] in self?.handleData(data) }
    }

    private func handleData(_ data: Data) {
        guard active, data.count >= 2 else { return }
        if data.first == UInt8(ascii: "{"), let text = String(data: data, encoding: .utf8) {
            handleText(text)
            return
        }
        switch (Int(data[0]) << 8) | Int(data[1]) {
        // The server's challenge. The fingerprint must match the certificate we saw.
        case 1:
            guard data.count == 98 else {
                socket.record(.malformedAuthChallenge)
                stopConnection()
                return
            }
            guard data.subdata(in: 2..<50) == tlsHash else {
                socket.record(.tlsHashMismatch)
                stopConnection()
                return
            }
            serverNonce = data.subdata(in: 50..<98)
        // The server's identity.
        case 2:
            sendIdentity(afterVerifying: data)
        // The server accepted this device.
        case 4:
            guard sentIdentity else {
                socket.record(.unexpectedAuthenticationConfirmation)
                stopConnection()
                return
            }
            guard !authenticated else { return }
            authenticated = true
            socket.record(.authenticationCompleted)
            SupportLog.shared.record(.broadcastAgentAuthenticated, session: UUID(uuidString: requestID))
            startConsoleBridge()
            renewOwnership()
            if defaults.dictionary(forKey: "broadcastRelayRequest")?["id"] as? String == requestID {
                // Keep this after sharing ends. The app checks it when it opens again, so it
                // knows its old connection was replaced.
                defaults.set(requestID, forKey: "broadcastAgentLastTakeover")
            }
            os_log("Broadcast: ReplayKit agent authenticated", log: logger, type: .default)
        default:
            break
        }
    }

    // MARK: - Messages From the Server
    func webSocketDidReceiveText(_ text: String) {
        queue.async { [weak self] in self?.handleText(text) }
    }

    private var ownsAuthenticatedConnection: Bool {
        active && authenticated
            && defaults.dictionary(forKey: "broadcastRelayRequest")?["id"] as? String == requestID
            && defaults.dictionary(forKey: "broadcastAgentOwner")?["id"] as? String == requestID
    }

    private func handleText(_ text: String) {
        guard ownsAuthenticatedConnection,
            let data = text.data(using: .utf8),
            let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let action = message["action"] as? String
        else { return }

        if action == "ping" {
            sendJSON(["action": "pong"])
            return
        }

        let type = action == "msg" ? message["type"] as? String : action
        switch type {
        case "alertbox", "messagebox", "toast":
            if let body = message["value"] as? String ?? message["msg"] as? String {
                notify(title: message["title"] as? String ?? "Mesh Agent", body: body)
            }
        case "openUrl":
            // The extension can't open a page itself, so ask the user to tap a notification.
            if let value = message["url"] as? String,
                let url = ConsoleCommand.allowedURL(value, command: "openurl")
            {
                let request = ConsoleCommand.linkRequest(for: url, sender: message["username"] as? String)
                notify(title: request.title, body: request.body, action: ("openurl", value))
            }
        case "console" where action == "msg":
            guard let command = message["value"] as? String,
                let sessionID = message["sessionid"] as? String
            else { return }
            handleConsole(command, sessionID: sessionID)
        default:
            break
        }
    }

    // MARK: - Console Commands
    private func startConsoleBridge() {
        guard let bridge else { return }
        do {
            try bridge.prepare()
            consoleBridgeReady = true
        } catch {
            os_log("Broadcast: Console bridge could not start", log: logger, type: .error)
        }
    }

    // Only check for replies while a command is waiting.
    private func startReplyTimerIfNeeded() {
        guard consoleTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250), leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.collectConsoleReplies() }
        consoleTimer = timer
        timer.resume()
    }

    // Runs what it can here. The rest goes to the app if it's open.
    private func handleConsole(_ command: String, sessionID: String) {
        guard command.utf8.count <= 8192 else {
            sendConsole("Command is too long.", sessionID: sessionID)
            return
        }

        let args = ConsoleCommand.arguments(command)
        guard let name = args.first?.lowercased() else { return }
        if name == "help" {
            sendConsole(ConsoleCommand.helpText, sessionID: sessionID)
            return
        }
        if let diagnostic = DeviceInfo.consoleResponse(for: name) {
            sendConsole(diagnostic, sessionID: sessionID)
            return
        }
        if name == "alert" || name == "toast" {
            guard args.count >= 2 else {
                sendConsole("Usage: \(name) \"Message\"", sessionID: sessionID)
                return
            }
            let title = name == "alert" && args.count > 2 ? args[2] : "Mesh Agent"
            notify(title: title, body: args[1], sessionID: sessionID)
            return
        }

        // The app updates this while it's open, so an old time means it is in the background.
        let now = ProcessInfo.processInfo.systemUptime
        let foreground = defaults.dictionary(forKey: "broadcastConsoleForeground")
        let seenAt = foreground?["uptime"] as? Double ?? 0
        guard foreground?["id"] as? String == requestID, seenAt > 0, now - seenAt < 2.5 else {
            handleBackgroundConsole(name: name, arguments: args, sessionID: sessionID)
            return
        }
        guard consoleBridgeReady, let bridge, pendingConsole.count < 16 else {
            sendConsole("Mesh Agent console is unavailable or busy.", sessionID: sessionID)
            return
        }

        let id = UUID()
        let expiresAt = now + 4
        do {
            try bridge.submit(.init(text: command, expiresAt: expiresAt), id: id)
            pendingConsole[id] = (sessionID, expiresAt)
            startReplyTimerIfNeeded()
        } catch {
            sendConsole("Could not deliver the command to Mesh Agent.", sessionID: sessionID)
        }
    }

    // Sends the app's answers to the operator, or an error if the app took too long.
    private func collectConsoleReplies() {
        guard ownsAuthenticatedConnection, let bridge else { return }
        let now = ProcessInfo.processInfo.systemUptime
        for (id, pending) in pendingConsole {
            if let reply = bridge.takeReply(for: id) {
                pendingConsole.removeValue(forKey: id)
                if !reply.isEmpty {
                    sendConsole(reply, sessionID: pending.sessionID)
                }
            } else if now >= pending.expiresAt {
                pendingConsole.removeValue(forKey: id)
                bridge.discard(id)
                sendConsole("Mesh Agent did not respond in time. Open the app before retrying.",
                    sessionID: pending.sessionID)
            }
        }
        if pendingConsole.isEmpty {
            consoleTimer?.cancel()
            consoleTimer = nil
        }
    }

    // These need the app open, so ask the user to tap a notification instead.
    private func handleBackgroundConsole(name: String, arguments: [String], sessionID: String) {
        switch name {
        case "openbrowser", "openurl", "dial":
            guard arguments.count >= 2,
                let url = ConsoleCommand.allowedURL(arguments[1], command: name)
            else {
                sendConsole(name == "dial" ? "Enter a valid phone number." : "Enter a valid HTTP or HTTPS URL.",
                    sessionID: sessionID)
                return
            }
            let title = name == "dial" ? "Call requested" : "Link requested"
            let target = name == "dial" ? String(url.absoluteString.dropFirst(4)) : url.host ?? ""
            notify(title: title, body: "Tap to \(name == "dial" ? "call" : "open") \(target).",
                sessionID: sessionID, action: (name, arguments[1]))
        case "uistate":
            sendConsole("Mesh Agent is in the background. Screen sharing is active.", sessionID: sessionID)
        default:
            sendConsole("Open Mesh Agent to run this command during screen sharing.", sessionID: sessionID)
        }
    }

    // MARK: - Notifications
    private func notify(title: String, body: String, sessionID: String? = nil,
        action: (command: String, value: String)? = nil
    ) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let action {
            content.userInfo = [
                "broadcastCommand": action.command,
                "broadcastValue": action.value,
                "broadcastRequestID": requestID,
                "broadcastActionExpiresAt": ProcessInfo.processInfo.systemUptime + 60,
            ]
        }
        let center = UNUserNotificationCenter.current()
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.2, repeats: false)
        let notification = UNNotificationRequest(
            identifier: UUID().uuidString, content: content, trigger: trigger)
        center.add(notification) { [weak self] error in
            guard let self else { return }
            if let error = error as NSError? {
                self.queue.async {
                    os_log("Broadcast: Notification rejected: %{public}@ (%ld)",
                        log: self.logger, type: .error, error.domain, error.code)
                    if let sessionID {
                        self.sendConsole("iOS rejected the notification (\(error.domain) \(error.code)).",
                            sessionID: sessionID)
                    }
                }
                return
            }

            self.queue.asyncAfter(deadline: .now() + 2) {
                guard self.ownsAuthenticatedConnection else { return }
                self.checkNotificationDelivery(
                    center: center, identifier: notification.identifier, title: title,
                    sessionID: sessionID, requiresTap: action != nil)
            }
        }
    }

    // Tell the operator if the notification really arrived.
    private func checkNotificationDelivery(
        center: UNUserNotificationCenter, identifier: String, title: String,
        sessionID: String?, requiresTap: Bool
    ) {
        center.getDeliveredNotifications { [weak self] notifications in
            guard let self else { return }
            let delivered = notifications.contains { $0.request.identifier == identifier }
            center.getNotificationSettings { settings in
                self.queue.async {
                    let status = settings.authorizationStatus.rawValue
                    let alerts = settings.alertSetting.rawValue
                    os_log("Broadcast: Notification delivery confirmed=%{public}@ authorization=%ld alerts=%ld",
                        log: self.logger, type: delivered ? .default : .error,
                        delivered ? "yes" : "no", status, alerts)
                    guard let sessionID else { return }
                    if delivered {
                        self.sendConsole(requiresTap ? "\(title). The user needs to tap the notification."
                            : "iOS reported the alert in Notification Center.", sessionID: sessionID)
                    } else if settings.authorizationStatus == .denied {
                        self.sendConsole("Notifications are disabled for Mesh Agent on the iPhone.",
                            sessionID: sessionID)
                    } else {
                        self.sendConsole("iOS accepted the request but did not confirm delivery.",
                            sessionID: sessionID)
                    }
                }
            }
        }
    }

    // MARK: - Sending Messages
    private func sendConsole(_ text: String, sessionID: String) {
        sendJSON(["action": "msg", "type": "console", "value": text, "sessionid": sessionID])
    }

    private func sendJSON(_ message: [String: Any]) {
        guard ownsAuthenticatedConnection,
            let data = try? JSONSerialization.data(withJSONObject: message)
        else { return }
        socket.send(data: data)
    }

    // MARK: - Sending This Device's Identity
    // Only sent after the server has passed every check.
    private func sendIdentity(afterVerifying data: Data) {
        guard !sentIdentity, data.count > 4, let tlsHash, let clientNonce, let serverNonce
        else {
            socket.record(.malformedServerIdentity)
            stopConnection()
            return
        }
        let certificateEnd = 4 + (Int(data[2]) << 8) + Int(data[3])
        guard certificateEnd < data.count else {
            socket.record(.malformedServerIdentity)
            stopConnection()
            return
        }
        guard MeshServerTrust.verifyIdentity(
            certificate: data.subdata(in: 4..<certificateEnd), expectedPin: config.serverCertHash,
            signature: data.subdata(in: certificateEnd..<data.count), tlsHash: tlsHash,
            clientNonce: clientNonce, serverNonce: serverNonce)
        else {
            socket.record(.serverIdentityRejected)
            stopConnection()
            return
        }
        guard let signature = BroadcastMeshAuth.signAuthData(
            serverCertHash: tlsHash, serverNonce: serverNonce, clientNonce: clientNonce)
        else {
            socket.record(.agentSigningFailed)
            stopConnection()
            return
        }

        let certificateLength = agentCertificate.count
        var response = Data([0, 2, UInt8(certificateLength >> 8), UInt8(certificateLength & 0xFF)])
        response.append(agentCertificate)
        response.append(signature)
        socket.send(data: response)

        // Command 3 tells the server about this device. 46 is Apple iOS and 3 is a mobile device.
        var identity = Data([0, 3, 0, 0, 0, 1, 0, 0, 0, 46, 0, 0, 0, 0, 0, 0, 0, 3])
        identity.append(groupID)
        // What the agent supports, added together: 4 = Files, 8 = Console
        identity.append(contentsOf: [0, 0, 0, 12])
        let name = Data(config.deviceName.utf8.prefix(Int(UInt16.max)))
        identity.append(contentsOf: [UInt8(name.count >> 8), UInt8(name.count & 0xFF)])
        identity.append(name)
        sentIdentity = true
        socket.send(data: identity)
    }
}
