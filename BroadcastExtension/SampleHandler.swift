import ReplayKit
import UIKit
import VideoToolbox
import os.log

// The screen sharing extension. iOS sends it the screen, and it sends that to the operator.
class SampleHandler: RPBroadcastSampleHandler {
    private var webSocket: BroadcastWebSocket?
    private var agentConnection: BroadcastAgentConnection?
    private let context = CIContext(options: [.useSoftwareRenderer: false])
    private var lastFrameTime: TimeInterval = 0
    private let logger = OSLog(
        subsystem: "com.thedevryan.meshagent.ios.BroadcastExtension", category: "Broadcast")

    // Settings shared by the app.
    private var compressionQuality: CGFloat = 0.20
    private var scalingLevel: Int = 768
    private var frameRateInterval: TimeInterval = 1.0 / 15.0
    private var maxStreamDimension: Int = 1280
    private var didLogFirstFrameDimensions: Bool = false

    // The session with the operator.
    private var isAuthenticated: Bool = false
    private var pendingDisplaySize: (Int, Int)?
    private var lastHeartbeatTime: TimeInterval = 0
    private var lastKillCheckTime: TimeInterval = 0
    private var relayRetries = 0

    private var relayRequestID: String?

    override init() {
        super.init()
        os_log("Broadcast: 🔧 SampleHandler initialized", log: logger, type: .default)
    }

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        SupportLog.shared.record(.broadcastStarted)
        os_log("Broadcast: 🎬 STARTING", log: logger, type: .default)
        startBroadcastLogic()
    }

    // MARK: - Starting
    private func startBroadcastLogic() {
        os_log("Broadcast: 🚀 executing startBroadcastLogic...", log: logger, type: .default)

        // Load the settings and the session to join.
        if let sharedDefaults = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios") {
            let quality = sharedDefaults.integer(forKey: "compressionLevel")
            let scale = sharedDefaults.integer(forKey: "scalingLevel")
            let fps = sharedDefaults.double(forKey: "frameRateInterval")
            let maxDim = sharedDefaults.integer(forKey: "maxStreamDimension")

            compressionQuality = quality > 0 ? CGFloat(quality) / 100.0 : 0.25
            scalingLevel = scale > 0 ? scale : 1024
            frameRateInterval = fps > 0 ? fps : (1.0 / 15.0)
            if maxDim > 0 { maxStreamDimension = maxDim }

            if let request = sharedDefaults.dictionary(forKey: "broadcastRelayRequest"),
                let requestID = request["id"] as? String,
                let relayURL = request["url"] as? String,
                let url = URL(string: relayURL)
            {
                os_log("Broadcast: 🔗 RELAY MODE DETECTED", log: logger, type: .default)
                relayRequestID = requestID

                // Connect to the operator's session.
                webSocket = BroadcastWebSocket(url: url, connection: .broadcastRelay, relayFingerprint: request["relayFingerprint"] as? Data)
                webSocket?.delegate = self
                webSocket?.connect()
                return
            }
        }

        // The request can arrive just after the user starts sharing, so wait up to 6 seconds.
        if relayRetries < 12 {
            relayRetries += 1
            os_log(
                "Broadcast: ⏳ Relay URL not found, waiting (attempt %d/12)...", log: logger,
                type: .default, relayRetries)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.startBroadcastLogic()
            }
            return
        }

        SupportLog.shared.record(.broadcastEnded, issue: .noDesktopRequest)
        finishBroadcastWithError(MeshIssueCode.noDesktopRequest.broadcastError)
    }

    // MARK: - Pausing and Stopping
    override func broadcastPaused() {
        os_log("Broadcast: ⏸️ Paused", log: logger, type: .default)
    }

    override func broadcastResumed() {
        os_log("Broadcast: ▶️ Resumed", log: logger, type: .default)
    }

    override func broadcastFinished() {
        os_log("Broadcast: 🛑 FINISHED", log: logger, type: .default)
        guard webSocket != nil else { return }
        SupportLog.shared.record(.broadcastEnded, session: relayRequestID.flatMap(UUID.init(uuidString:)))
        closeSocket()
        updateStatus(status: "disconnected", error: MeshIssueCode.streamEnded.message)
    }

    // MARK: - Handling Each Picture
    // Only one picture is sent at a time, so a slow connection skips pictures instead of falling behind.
    private let frameSendLock = NSLock()
    private var isSendingFrame = false
    private var didSendFirstFrame = false

    override func processSampleBuffer(
        _ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType
    ) {
        switch sampleBufferType {
        case .video:
            if !didLogFirstFrameDimensions,
                let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
            {
                didLogFirstFrameDimensions = true
                let w = CVPixelBufferGetWidth(imageBuffer)
                let h = CVPixelBufferGetHeight(imageBuffer)
                os_log(
                    "Broadcast: 📐 First frame pixel buffer: %dx%d - Sending Resolution",
                    log: logger, type: .default, w, h
                )

                let scale = frameScale(width: CGFloat(w), height: CGFloat(h))
                let scaledW = Int(ceil(CGFloat(w) * scale))
                let scaledH = Int(ceil(CGFloat(h) * scale))

                if isAuthenticated {
                    sendDisplaySize(width: scaledW, height: scaledH)
                } else {
                    pendingDisplaySize = (scaledW, scaledH)
                    os_log(
                        "Broadcast: ⏳ Queued Display Size: %dx%d (waiting for auth)", log: logger,
                        type: .default, scaledW, scaledH)
                }
            }

            let now = Date().timeIntervalSince1970

            // Once a second, check if the app asked us to stop or the session changed.
            if now - lastKillCheckTime > 1.0 {
                lastKillCheckTime = now
                if let defaults = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios") {
                    let currentID = defaults.dictionary(forKey: "broadcastRelayRequest")?["id"] as? String
                    if defaults.bool(forKey: "broadcastKillSwitch")
                        || (relayRequestID != nil && currentID != relayRequestID)
                    {
                        endBroadcast(.streamEnded)
                        return
                    }
                }
            }

            // Show that sharing is still running.
            if now - lastHeartbeatTime > 2.0 {
                lastHeartbeatTime = now
                if let defaults = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios") {
                    defaults.set(now, forKey: "broadcastHeartbeat")
                }
            }

            // Wait until the operator is connected.
            guard isAuthenticated else { return }

            // Don't send more pictures than the frame rate allows.
            let currentTime = CACurrentMediaTime()
            let elapsed = currentTime - lastFrameTime

            // Send the first one right away.
            if lastFrameTime > 0 && elapsed < frameRateInterval { return }
            frameSendLock.lock()
            let canSendFrame = !isSendingFrame
            if canSendFrame { isSendingFrame = true }
            frameSendLock.unlock()
            guard canSendFrame else { return }

            lastFrameTime = currentTime

            // Shrink the picture and send it.
            if let imageData = encodeImage(sampleBuffer) {
                sendFrameToMeshCentral(imageData)
            } else {
                finishSendingFrame()
                os_log("Broadcast: ❌ Failed to encode frame", log: logger, type: .error)
            }
        default:
            break
        }
    }

    // MARK: - Picture Size and Quality
    private func finishSendingFrame() {
        frameSendLock.lock()
        isSendingFrame = false
        frameSendLock.unlock()
    }

    private func frameScale(width: CGFloat, height: CGFloat) -> CGFloat {
        min(CGFloat(scalingLevel) / 1024, CGFloat(maxStreamDimension) / max(width, height))
    }

    private func encodeImage(_ sampleBuffer: CMSampleBuffer) -> Data? {
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        let source = CIImage(cvPixelBuffer: imageBuffer)
        let scale = frameScale(width: source.extent.width, height: source.extent.height)
        let ciImage = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        // Go straight to JPEG to save memory. Extensions don't get much.
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let options: [CIImageRepresentationOption: Any] = [
            kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption:
                compressionQuality
        ]

        return context.jpegRepresentation(of: ciImage, colorSpace: colorSpace, options: options)
    }

    // MARK: - Sending Pictures
    // Command 3 is a picture. Its size only fits in two bytes, so bigger ones go in command 27.
    private func sendFrameToMeshCentral(_ frameData: Data) {
        let packetSize = frameData.count + 8
        if packetSize > Int(UInt16.max) {
            sendJumboFrame(frameData)
            return
        }

        var packet = Data([0, 3])
        packet.append(Data([UInt8(packetSize >> 8), UInt8(packetSize & 0xFF)]))
        packet.append(Data([0, 0, 0, 0]))
        packet.append(frameData)

        sendFramePacket(packet)
    }

    // Command 27 wraps a big picture and gives its size in four bytes.
    private func sendJumboFrame(_ frameData: Data) {
        var packet = Data()
        packet.append(contentsOf: [0x00, 0x1B])
        packet.append(contentsOf: [0x00, 0x08])

        let payloadSize = UInt32(frameData.count + 8)
        packet.append(contentsOf: [
            UInt8((payloadSize >> 24) & 0xFF),
            UInt8((payloadSize >> 16) & 0xFF),
            UInt8((payloadSize >> 8) & 0xFF),
            UInt8(payloadSize & 0xFF),
        ])

        packet.append(contentsOf: [0x00, 0x03])
        packet.append(contentsOf: [0x00, 0x00])
        packet.append(contentsOf: [0x00, 0x00])
        packet.append(contentsOf: [0x00, 0x00])
        packet.append(frameData)

        sendFramePacket(packet)
    }

    private func sendFramePacket(_ packet: Data) {
        guard let webSocket else {
            finishSendingFrame()
            return
        }
        webSocket.send(data: packet) { [weak self] error in
            guard let self else { return }
            if error == nil, !self.didSendFirstFrame {
                self.didSendFirstFrame = true
                SupportLog.shared.record(.broadcastFirstFrameSent,
                    session: self.relayRequestID.flatMap(UUID.init(uuidString:)))
                os_log("Broadcast: First desktop frame sent (%d bytes)", log: self.logger,
                    type: .default, packet.count)
            }
            self.finishSendingFrame()
        }
    }

    // Command 7 tells the viewer the size of the screen.
    private func sendDisplaySize(width: Int, height: Int) {
        var data = Data([0x00, 0x07])
        data.append(Data([0x00, 0x08]))
        let w16 = UInt16(min(max(width, 1), 65535))
        let h16 = UInt16(min(max(height, 1), 65535))
        data.append(Data([UInt8(w16 >> 8), UInt8(w16 & 0xFF)]))
        data.append(Data([UInt8(h16 >> 8), UInt8(h16 & 0xFF)]))

        webSocket?.send(data: data)
        os_log("Broadcast: 📤 Sent Display Size: %dx%d", log: logger, type: .default, width, height)
    }

    // MARK: - Ending the Session
    private func closeSocket() {
        agentConnection?.stop()
        agentConnection = nil
        isAuthenticated = false
        webSocket?.delegate = nil
        webSocket?.disconnect()
        webSocket = nil
    }

    private func endBroadcast(_ issue: MeshIssueCode) {
        guard webSocket != nil else { return }
        SupportLog.shared.record(.broadcastEnded, issue: issue, session: relayRequestID.flatMap(UUID.init(uuidString:)))
        closeSocket()
        updateStatus(status: "disconnected", error: issue.message)
        finishBroadcastWithError(issue.broadcastError)
    }

    // Saves the status, so the app can show it.
    private func updateStatus(status: String, error: String?) {
        guard let relayRequestID,
            let defaults = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios"),
            defaults.dictionary(forKey: "broadcastRelayRequest")?["id"] as? String == relayRequestID
        else { return }
        var state = ["id": relayRequestID, "status": status]
        state["error"] = error
        defaults.set(state, forKey: "broadcastRelayState")
    }

    // MARK: - Messages From the Viewer
    fileprivate func processJSONMessage(_ jsonString: String) {
        guard let data = jsonString.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let action = json["action"] as? String
        else { return }

        if action == "ping" {
            sendJSON(["action": "pong"])
        }
    }

    fileprivate func sendJSON(_ dictionary: [String: Any]) {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: dictionary) else { return }
        webSocket?.send(data: jsonData)
    }
}

// MARK: - Session Connection
extension SampleHandler: BroadcastWebSocketDelegate {
    func webSocketDidConnect(tlsCertHash: Data?) {
        os_log("Broadcast: 🟢 WebSocket connected", log: logger, type: .default)

        updateStatus(status: "connecting", error: nil)
    }

    func webSocketDidDisconnect(error: Error?) {
        os_log(
            "Broadcast: 🔴 WebSocket disconnected: %{public}@", log: logger, type: .default,
            error?.localizedDescription ?? "No error")
        if isAuthenticated && error == nil {
            endBroadcast(.streamEnded)
        } else {
            endBroadcast(.connectionFailure(
                error, fallback: isAuthenticated ? .tunnelLost : .tunnelUnavailable
            ))
        }
    }

    func webSocketDidReceiveData(_ data: Data) {
        guard let text = String(data: data, encoding: .utf8) else { return }
        webSocketDidReceiveText(text)
    }

    // c or cr means the operator is there. 2 means this is a screen session, so start sending.
    func webSocketDidReceiveText(_ text: String) {
        if text == "c" || text == "cr" {
            os_log("Broadcast: Relay paired with viewer", log: logger, type: .default)
        } else if text == "2" {
            SupportLog.shared.record(.broadcastRelayReady, session: relayRequestID.flatMap(UUID.init(uuidString:)))
            os_log("Broadcast: Desktop relay handshake complete", log: logger, type: .default)
            isAuthenticated = true
            updateStatus(status: "broadcasting", error: nil)
            if agentConnection == nil, let relayRequestID {
                agentConnection = BroadcastAgentConnection(requestID: relayRequestID)
                agentConnection?.start()
                if agentConnection == nil {
                    os_log("Broadcast: Shared agent identity unavailable", log: logger, type: .error)
                }
            }
            if let size = pendingDisplaySize {
                sendDisplaySize(width: size.0, height: size.1)
                pendingDisplaySize = nil
            }
        } else if text.hasPrefix("{") {
            processJSONMessage(text)
        }
    }
}
