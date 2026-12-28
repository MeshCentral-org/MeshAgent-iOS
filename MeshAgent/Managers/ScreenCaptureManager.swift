import AVFoundation
import Combine
import Foundation
import ReplayKit
import UIKit

// Saves the picture settings that the screen sharing extension uses. The extension captures the screen
// and sends it. The capture and waiting picture code below is from before that, and isn't used now.
class ScreenCaptureManager: NSObject, ObservableObject {
    static let shared = ScreenCaptureManager()

    private let screenRecorder = RPScreenRecorder.shared()
    private let context = CIContext(options: [.useSoftwareRenderer: false])
    private var isCapturing = false
    private var isStarting = false
    private var lastFrameTime: TimeInterval = 0
    private var lastSampleBuffer: CMSampleBuffer?
    private var captureHandler: ((CMSampleBuffer, RPSampleBufferType) -> Void)?
    private var simulatorTimer: Timer?
    private var lastStopTime: Date?
    private let captureStartCooldown: TimeInterval = 2.0

    private var lastBroadcastFrameTime: Date?
    private var lastBroadcastJPEGData: Data?

    // The home screen updates when these change.
    @Published private(set) var isCaptureActiveUI: Bool = false
    @Published private(set) var isBroadcastingUI: Bool = false

    private struct PlaceholderCacheKey: Hashable {
        let message: String
        let width: Int
        let height: Int
        let quality: Int
    }
    private var placeholderCacheKey: PlaceholderCacheKey?
    private var placeholderCacheJPEG: Data?

    private var isBroadcastActive: Bool {
        // The extension does the sharing, so this is always false here.
        return false
    }

    // Repeats the waiting picture.
    private var placeholderTimer: Timer?
    private var lastPlaceholderWidth: Int?
    private var lastPlaceholderHeight: Int?

    // MARK: - Picture Settings
    // The extension reads these when sharing starts.
    var compressionLevel: Int = 10  // 1 to 100. Low, to keep pictures small.
    var imageType: Int = 3  // JPEG
    // 1024 is full size.
    var scalingLevel: Int = 1024
    var maxStreamDimension: Int = 0

    var frameRateInterval: TimeInterval {
        // 30 pictures a second at most.
        return 1.0 / 30.0
    }

    // Shares the settings with the extension.
    func saveSettingsToAppGroup() {
        guard let sharedDefaults = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios")
        else {
            print("ScreenCapture: ❌ Failed to access App Group")
            return
        }

        sharedDefaults.set(compressionLevel, forKey: "compressionLevel")
        sharedDefaults.set(scalingLevel, forKey: "scalingLevel")
        sharedDefaults.set(frameRateInterval, forKey: "frameRateInterval")
        sharedDefaults.set(maxStreamDimension, forKey: "maxStreamDimension")

        let fps = Int(1.0 / frameRateInterval)
        let scalePct = Int(scalingLevel * 100 / 1024)
        print(
            "ScreenCapture: 💾 Saved to AppGroup → quality=\(compressionLevel)%, scale=\(scalePct)%, fps=\(fps), maxDim=\(maxStreamDimension)"
        )
    }
    var targetWidth: CGFloat = 400  // In pixels. Small, to keep pictures small.

    private override init() {
        super.init()
        // Save the settings now, so they are ready before sharing starts.
        saveSettingsToAppGroup()
        updateUIState()
    }

    // MARK: - Updating the Home Screen
    private func updateUIState() {
        // The home screen can only be updated from the main thread.
        let active = isCapturing
        let broadcasting = false  // The extension does the sharing.
        if Thread.isMainThread {
            isCaptureActiveUI = active
            isBroadcastingUI = broadcasting
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isCaptureActiveUI = active
                self.isBroadcastingUI = broadcasting
            }
        }
    }

    // MARK: - Capturing This App
    func startCapture(handler: ((CMSampleBuffer, RPSampleBufferType) -> Void)? = nil) {
        // Don't start twice.
        guard !isCapturing && !isStarting else {
            print("ScreenCapture: Already capturing or starting capture")
            if isCapturing {
                sendCurrentFrame()
            }
            return
        }

        // iOS needs a moment after stopping before it can start again.
        if let lastStop = lastStopTime {
            let timeSinceStop = Date().timeIntervalSince(lastStop)
            if timeSinceStop < captureStartCooldown {
                let waitTime = captureStartCooldown - timeSinceStop
                print(
                    "ScreenCapture: Cooldown active, waiting \(String(format: "%.1f", waitTime))s before starting"
                )

                // Try again after that.
                DispatchQueue.main.asyncAfter(deadline: .now() + waitTime) { [weak self] in
                    self?.startCapture(handler: handler)
                }
                return
            }
        }

        // Something else is still recording.
        if screenRecorder.isRecording {
            print("ScreenCapture: Screen recorder is currently recording, waiting...")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.startCapture(handler: handler)
            }
            return
        }

        // The Simulator can't record the screen, but it can still draw it.
        #if !targetEnvironment(simulator)
            guard screenRecorder.isAvailable else {
                print("ScreenCapture: Screen recording not available")
                NotificationManager.shared.showToast(
                    message: MeshIssueCode.captureUnavailable.message)
                return
            }
        #endif

        isStarting = true
        captureHandler = handler

        screenRecorder.isMicrophoneEnabled = false
        screenRecorder.isCameraEnabled = false

        print("ScreenCapture: Attempting to start capture...")

        // This has to run on the main thread.
        DispatchQueue.main.async { [self] in
            self.screenRecorder.startCapture(handler: {
                [weak self] (sampleBuffer, bufferType, error) in
                guard let self = self else { return }

                if let error = error {
                    print("ScreenCapture: Error during streaming - \(error.localizedDescription)")
                    return
                }

                if bufferType == .video {
                    if self.lastSampleBuffer == nil {
                        print("ScreenCapture: Received first video frame!")
                    }
                    self.lastSampleBuffer = sampleBuffer
                    self.processSampleBuffer(sampleBuffer)
                }

                self.captureHandler?(sampleBuffer, bufferType)

            }) { [weak self] error in
                guard let self = self else { return }

                self.isStarting = false

                if let error = error {
                    print("ScreenCapture: Failed to start - \(error.localizedDescription)")
                    let nsError = error as NSError
                    if nsError.code == -5801 {
                        NotificationManager.shared.showToast(
                            message: MeshIssueCode.captureDenied.message)
                    } else if nsError.code == -5803 {
                        // Something else is recording, so try again soon.
                        NotificationManager.shared.showToast(
                            message: MeshIssueCode.captureUnavailable.message)
                        print("ScreenCapture: Error -5803 (busy), scheduling retry in 2 seconds")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            self.startCapture(handler: handler)
                        }
                    } else {
                        NotificationManager.shared.showToast(
                            message: MeshIssueCode.captureStartFailed.message)
                    }
                    self.isCapturing = false
                } else {
                    print("ScreenCapture: Started successfully")
                    self.isCapturing = true
                    self.updateUIState()
                    NotificationManager.shared.showToast(message: "Screen sharing active")

                    #if targetEnvironment(simulator)
                        print("ScreenCapture: Simulator detected, starting manual refresh timer")
                        self.startSimulatorTimer()
                    #endif
                }
            }
        }
    }

    private func startSimulatorTimer() {
        simulatorTimer?.invalidate()
        simulatorTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) {
            [weak self] _ in
            guard let self = self else { return }
            print("ScreenCapture: Simulator refresh...")
            DispatchQueue.main.async {
                if let image = self.captureSimulatorScreen() {
                    let quality = CGFloat(self.compressionLevel) / 100.0
                    if let data = image.jpegData(compressionQuality: quality) {
                        self.sendFrameToTunnel(data)
                    }
                }
            }
        }
    }

    // MARK: - Handling Each Picture
    func sendCurrentFrame() {
        #if targetEnvironment(simulator)
            DispatchQueue.main.async {
                if let image = self.captureSimulatorScreen() {
                    let quality = CGFloat(self.compressionLevel) / 100.0
                    if let data = image.jpegData(compressionQuality: quality) {
                        self.sendFrameToTunnel(data)
                    }
                }
            }
        #else
            guard let buffer = lastSampleBuffer else { return }
            processSampleBuffer(buffer, force: true)
        #endif
    }

    private func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, force: Bool = false) {
        let currentTime = CACurrentMediaTime()

        // Send at most 30 pictures a second.
        if !force {
            guard currentTime - lastFrameTime > 0.033 else { return }
            lastFrameTime = currentTime
        }

        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            // The Simulator has no picture from the screen, so draw it.
            #if targetEnvironment(simulator)
                DispatchQueue.main.async {
                    if let image = self.captureSimulatorScreen() {
                        let quality = CGFloat(self.compressionLevel) / 100.0
                        if let data = image.jpegData(compressionQuality: quality) {
                            self.sendFrameToTunnel(data)
                        }
                    }
                }
            #endif
            return
        }

        var ciImage = CIImage(cvPixelBuffer: imageBuffer)

        // Use the size the viewer asked for.
        let width = ciImage.extent.width
        var scale = CGFloat(scalingLevel) / 1024.0

        // Keep it below the maximum width too.
        if width * scale > targetWidth {
            scale = targetWidth / width
        }

        if scale < 0.99 {
            ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let quality = CGFloat(compressionLevel) / 100.0

        let options: [CIImageRepresentationOption: Any] = [
            kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: quality
        ]

        // Make the image on another thread, so capture doesn't slow down.
        DispatchQueue.global(qos: .userInteractive).async {
            if let jpegData = self.context.jpegRepresentation(
                of: ciImage, colorSpace: colorSpace, options: options)
            {
                if force {
                    print("ScreenCapture: Sending forced frame, size: \(jpegData.count) bytes")
                } else {
                    // Log about every 5 seconds.
                    if Int(currentTime) % 5 == 0 && self.lastFrameTime == currentTime {
                        print("ScreenCapture: Streaming frame, size: \(jpegData.count) bytes")
                    }
                }
                self.sendFrameToTunnel(jpegData)
            }
        }
    }

    // MARK: - Drawing the Simulator Screen
    private func captureSimulatorScreen() -> UIImage? {
        var window: UIWindow?

        if #available(iOS 13.0, *) {
            window =
                UIApplication.shared.connectedScenes
                .filter({ $0.activationState == .foregroundActive })
                .map({ $0 as? UIWindowScene })
                .compactMap({ $0 })
                .first?.windows
                .filter({ $0.isKeyWindow }).first
        }

        if window == nil {
            if let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })
            {
                window = scene.windows.first(where: { $0.isKeyWindow })
            }
        }

        guard let layer = window?.layer else {
            print("ScreenCapture: Failed to find window layer for simulator capture")
            return nil
        }

        let renderer = UIGraphicsImageRenderer(size: layer.bounds.size)
        return renderer.image { context in
            layer.render(in: context.cgContext)
        }
    }

    // MARK: - Building the Picture Message
    private func compressImage(_ image: UIImage, quality: CGFloat) -> Data? {
        return image.jpegData(compressionQuality: quality)
    }

    private var isSendingFrame = false

    private func buildDesktopImagePacket(_ frameData: Data) -> Data {
        // Command 27, with a picture (command 3) inside:
        // 27, header size 8, size of the rest, 3, 0, x, y, then the JPEG
        var packet = Data()
        packet.append(contentsOf: [0x00, 0x1B])  // Command 27
        packet.append(contentsOf: [0x00, 0x08])  // Header size

        let payloadSize = UInt32(frameData.count + 8)  // Picture header and JPEG
        packet.append(contentsOf: [
            UInt8((payloadSize >> 24) & 0xFF),
            UInt8((payloadSize >> 16) & 0xFF),
            UInt8((payloadSize >> 8) & 0xFF),
            UInt8(payloadSize & 0xFF),
        ])

        packet.append(contentsOf: [0x00, 0x03])  // Command 3
        packet.append(contentsOf: [0x00, 0x00])  // Size is 0, because command 27 already has it
        packet.append(contentsOf: [0x00, 0x00])  // X
        packet.append(contentsOf: [0x00, 0x00])  // Y
        packet.append(frameData)
        return packet
    }

    // MARK: - Sending Pictures
    func sendBestCurrentFrame(to tunnel: MeshTunnel) {
        // Use the picture of the whole screen if there is one.
        if let jpeg = lastBroadcastJPEGData {
            sendFrameToSpecificTunnels(jpeg, tunnels: [tunnel])
        } else {
            sendCurrentFrame()
        }
    }

    private func sendFrameToSpecificTunnels(_ frameData: Data, tunnels: [MeshTunnel]) {
        guard !tunnels.isEmpty else { return }
        let packet = buildDesktopImagePacket(frameData)
        for t in tunnels {
            t.sendData(packet)
        }
    }

    private func sendFrameToTunnel(_ frameData: Data) {
        guard !isSendingFrame else { return }
        isSendingFrame = true

        defer {
            isSendingFrame = false
        }

        // Send it to everyone who is watching.
        let desktopTunnels = AppState.shared.activeTunnels.filter {
            $0.usage == 2 && $0.isReadyForData
        }
        guard !desktopTunnels.isEmpty else {
            // Nobody is watching.
            return
        }

        let packet = buildDesktopImagePacket(frameData)
        for tunnel in desktopTunnels {
            tunnel.sendData(packet)
        }
    }

    // MARK: - Permission and Stopping
    func requestPermission(completion: @escaping (Bool) -> Void) {
        completion(screenRecorder.isAvailable)
    }

    func isAvailable() -> Bool {
        return screenRecorder.isAvailable
    }

    func stopCapture() {
        guard isCapturing else { return }

        simulatorTimer?.invalidate()
        simulatorTimer = nil

        print("ScreenCapture: Stopping capture...")
        screenRecorder.stopCapture { [weak self] error in
            if let error = error {
                print("ScreenCapture: Failed to stop - \(error.localizedDescription)")
            } else {
                print("ScreenCapture: Stopped successfully")
            }

            self?.isCapturing = false
            self?.isStarting = false
            self?.captureHandler = nil
            self?.lastSampleBuffer = nil
            self?.lastStopTime = Date()
            self?.updateUIState()

            print("ScreenCapture: Cooldown period started (\(self?.captureStartCooldown ?? 2.0)s)")
        }
    }

    var isCaptureActive: Bool {
        return isCapturing || isBroadcastActive
    }

    // MARK: - Waiting Picture
    func startSendingPlaceholder(
        message: String = "Waiting for broadcast...", width: Int? = nil, height: Int? = nil
    ) {
        // Don't cover the real screen.
        if isBroadcastActive {
            print("ScreenCapture: ⏭️ Not starting placeholder (broadcast active)")
            return
        }
        lastPlaceholderWidth = width
        lastPlaceholderHeight = height
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stopPlaceholderTimer()

            // Send the first one now.
            self.sendPlaceholderImage(message: message, width: width, height: height)

            // Send it again every 2 seconds.
            self.placeholderTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) {
                [weak self] _ in
                self?.sendPlaceholderImage(message: message, width: width, height: height)
            }

            print("ScreenCapture: Started sending placeholder images: \(message)")
        }
    }

    func stopPlaceholderTimer() {
        placeholderTimer?.invalidate()
        placeholderTimer = nil
    }

    private func sendPlaceholderImage(message: String, width: Int? = nil, height: Int? = nil) {
        // Don't cover the real screen.
        if isBroadcastActive {
            print("ScreenCapture: ⏭️ Skipping placeholder (broadcast active)")
            return
        }

        // Use the size the viewer expects.
        let finalWidthInt: Int
        let finalHeightInt: Int
        if let w = width, let h = height, w > 0, h > 0 {
            finalWidthInt = w
            finalHeightInt = h
            print("ScreenCapture: 📐 Placeholder using provided size: \(w)x\(h)")
        } else {
            // Otherwise work it out from the screen.
            let screenScale = UIScreen.main.scale
            let baseWidth = UIScreen.main.bounds.width * screenScale
            let baseHeight = UIScreen.main.bounds.height * screenScale
            let scaling = CGFloat(self.scalingLevel) / 1024.0
            finalWidthInt = max(1, Int(baseWidth * scaling))
            finalHeightInt = max(1, Int(baseHeight * scaling))
            print("ScreenCapture: 📐 Base screen: \(Int(baseWidth))x\(Int(baseHeight))")
            print(
                "ScreenCapture: 📐 Server scaling: \(self.scalingLevel)/1024 (\(Int(scaling * 100))%)"
            )
            print("ScreenCapture: 📐 Final size: \(finalWidthInt)x\(finalHeightInt)")
        }

        let key = PlaceholderCacheKey(
            message: message,
            width: finalWidthInt,
            height: finalHeightInt,
            quality: compressionLevel
        )
        if placeholderCacheKey == key, let cached = placeholderCacheJPEG {
            // Nothing changed, so send the same picture again.
            sendFrameToTunnel(cached)
            return
        }

        // These sizes are already in pixels. Without a scale of 1, iOS would draw it two or three times
        // bigger and the viewer would only show the top left corner.
        let size = CGSize(width: CGFloat(finalWidthInt), height: CGFloat(finalHeightInt))
        print(
            "ScreenCapture: 🖼️ Creating placeholder image at size: \(Int(size.width))x\(Int(size.height)) (px)"
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        let image = renderer.image { context in
            // Background
            let colors = [
                UIColor(red: 0.1, green: 0.1, blue: 0.2, alpha: 1.0).cgColor,
                UIColor(red: 0.05, green: 0.05, blue: 0.15, alpha: 1.0).cgColor,
            ]
            let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: colors as CFArray,
                locations: [0.0, 1.0])!
            context.cgContext.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: 0, y: size.height),
                options: [])

            // A thin border, which makes it easy to see if the viewer cuts off the edges.
            context.cgContext.setStrokeColor(UIColor.white.withAlphaComponent(0.18).cgColor)
            context.cgContext.setLineWidth(max(2, 4 * (min(size.width, size.height) / 1600.0)))
            context.cgContext.stroke(
                CGRect(x: 0, y: 0, width: size.width, height: size.height).insetBy(dx: 1, dy: 1))

            // Keep everything in the middle, away from the edges.
            let insetRect = CGRect(x: 0, y: 0, width: size.width, height: size.height)
                .insetBy(dx: size.width * 0.08, dy: size.height * 0.08)

            // Scale the text and icon to fit the picture.
            let scale = min(insetRect.width / 900.0, insetRect.height / 1600.0)

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byWordWrapping

            // Icon
            let iconSize: CGFloat = 140 * scale
            let iconCenterY = insetRect.minY + insetRect.height * 0.32
            let iconRect = CGRect(
                x: insetRect.midX - iconSize / 2,
                y: iconCenterY - iconSize / 2,
                width: iconSize,
                height: iconSize
            )

            UIColor.white.withAlphaComponent(0.22).setStroke()
            UIColor.clear.setFill()
            let phone = UIBezierPath(
                roundedRect: iconRect.insetBy(dx: iconSize * 0.18, dy: iconSize * 0.14),
                cornerRadius: iconSize * 0.16)
            phone.lineWidth = max(2, 4 * scale)
            phone.stroke()

            for i in 1...3 {
                let o = CGFloat(i) * (iconSize * 0.12)
                let r = iconRect.insetBy(dx: -o, dy: -o)
                let ring = UIBezierPath(roundedRect: r, cornerRadius: (iconSize * 0.22) + o * 0.5)
                UIColor.white.withAlphaComponent(0.10 / CGFloat(i)).setStroke()
                ring.lineWidth = max(1, 2 * scale)
                ring.stroke()
            }

            // Title and message
            let title = "Mesh Agent"
            let titleFont = UIFont.systemFont(ofSize: 54 * scale, weight: .bold)
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: titleFont,
                .foregroundColor: UIColor.white.withAlphaComponent(0.92),
                .paragraphStyle: paragraph,
            ]
            let titleBox = CGRect(
                x: insetRect.minX, y: insetRect.minY + insetRect.height * 0.52,
                width: insetRect.width, height: insetRect.height * 0.12)
            (title as NSString).draw(in: titleBox, withAttributes: titleAttrs)

            let messageFont = UIFont.systemFont(ofSize: 34 * scale, weight: .semibold)
            let msgAttrs: [NSAttributedString.Key: Any] = [
                .font: messageFont,
                .foregroundColor: UIColor.white.withAlphaComponent(0.78),
                .paragraphStyle: paragraph,
            ]
            let msgBox = CGRect(
                x: insetRect.minX, y: titleBox.maxY + (14 * scale),
                width: insetRect.width, height: insetRect.height * 0.12)
            (message as NSString).draw(in: msgBox, withAttributes: msgAttrs)

            // What to do, near the bottom
            let instruction = "Tap the blue button on your iPhone"
            let instructionFont = UIFont.systemFont(ofSize: 26 * scale, weight: .regular)
            let instAttrs: [NSAttributedString.Key: Any] = [
                .font: instructionFont,
                .foregroundColor: UIColor.white.withAlphaComponent(0.55),
                .paragraphStyle: paragraph,
            ]
            let instBox = CGRect(
                x: insetRect.minX,
                y: insetRect.maxY - (80 * scale),
                width: insetRect.width,
                height: 70 * scale)
            (instruction as NSString).draw(in: instBox, withAttributes: instAttrs)
        }

        // JPEG at the chosen quality
        let quality = CGFloat(self.compressionLevel) / 100.0

        if let jpegData = image.jpegData(compressionQuality: quality) {
            print(
                "ScreenCapture: 📤 Placeholder: \(jpegData.count) bytes (JPEG, q:\(self.compressionLevel)%)"
            )
            placeholderCacheKey = key
            placeholderCacheJPEG = jpegData
            sendFrameToTunnel(jpegData)
        } else {
            print("ScreenCapture: ❌ Failed to create placeholder JPEG")
        }
    }
}
