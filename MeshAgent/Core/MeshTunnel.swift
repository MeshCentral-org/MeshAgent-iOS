import CryptoKit
import Foundation
import UIKit

// Every screen, files or download session has its own MeshTunnel. Screen sharing itself runs in the
// extension, so for those this only passes on the request.
class MeshTunnel: NSObject, Identifiable {
    let id = UUID()
    let url: URL
    let metadata: [String: Any]
    private let relayFingerprint: Data?
    weak var agent: MeshAgent?

    private var webSocketManager: WebSocketManager?
    private var isActive = false
    private var handshakeState = 0  // 0 = Waiting, 1 = Operator is there, 2 = Connected
    private var keepAliveTimer: Timer?
    private var tunnelUsage: Int = 0
    private var overrideDesktopPixelSize: (width: Int, height: Int)?
    private var tunnelOptions: [String: Any]? = nil  // For a download: which file to send
    private var lastFilesDirRequest: [String: Any]? = nil  // So we can refresh the folder after a delete

    // MARK: - File Approval
    private var queuedFileCommands: [[String: Any]] = []
    private var fileAccessApproved = false
    private weak var transferConsentSource: MeshTunnel?
    private var deviceFileStarted = false
    private(set) var awaitingFileApproval = false

    // MARK: - Uploads and Downloads
    private struct UploadContext {
        let reqid: AnyHashable
        let expectedSize: Int?
        var bytesWritten: Int
        let fileURL: URL
        let temporaryURL: URL
        let handle: FileHandle
        let scope: URL?
    }
    private struct DownloadContext {
        let id: AnyHashable
        let handle: FileHandle
        let scope: URL?
        var started = false
    }
    private var currentUpload: UploadContext?
    private var currentDownload: DownloadContext?

    // MARK: - Session Details
    // 1 = Terminal, 2 = Desktop, 5 = Files, 10 = File download
    var usage: Int {
        if tunnelUsage > 0 { return tunnelUsage }
        if let requested = metadata["usage"] as? Int { return requested }
        if url.lastPathComponent == "devicefile.ashx" { return 10 }
        return 0
    }

    var isReadyForData: Bool {
        return isActive && handshakeState == 2
    }

    var sessionId: String? {
        return metadata["sessionid"] as? String
    }

    var userId: String? {
        return metadata["userid"] as? String
    }

    var username: String? {
        return metadata["username"] as? String
    }

    var rights: Int {
        return metadata["rights"] as? Int ?? 0
    }

    var consent: Int {
        return metadata["consent"] as? Int ?? 0
    }

    // MARK: - Approving File Access
    // MeshCentral can open more than one connection for the same files session. One answer covers them all.
    func approveFileSession() {
        guard isActive, awaitingFileApproval else { return }
        SupportLog.shared.record(.fileApproved, session: id)
        let related = agent?.tunnels.filter {
            $0.id != id && $0.awaitingFileApproval && sharesFileSession(with: $0)
        } ?? []
        grantFileAccess()
        for tunnel in related {
            tunnel.grantFileAccess()
        }
        AppState.shared.refreshFileSessionApproval()
    }

    // Run the requests that were waiting for an answer.
    private func grantFileAccess() {
        guard isActive else { return }
        fileAccessApproved = true
        awaitingFileApproval = false

        let commands = queuedFileCommands
        queuedFileCommands.removeAll()
        for json in commands where isActive {
            handleFilesCommand(json)
        }
        if usage == 10 {
            startDeviceFileTransferIfPossible()
        }
    }

    func denyFileSession() {
        SupportLog.shared.record(.fileDeclined, session: id)
        stop()
    }

    // Is this the same files session, from the same person?
    func sharesFileSession(with other: MeshTunnel) -> Bool {
        guard usage == 5, other.usage == 5,
            let sessionId, !sessionId.isEmpty, sessionId == other.sessionId,
            userId == other.userId
        else { return false }
        return true
    }

    // Has the user allowed this? If not, ask and return false.
    private func hasFileAccessConsent(for action: String? = nil) -> Bool {
        if fileAccessApproved || AppState.shared.autoConsent {
            fileAccessApproved = true
            return true
        }
        if agent?.tunnels.contains(where: {
            $0.isActive && $0.fileAccessApproved && sharesFileSession(with: $0)
        }) == true {
            fileAccessApproved = true
            return true
        }
        // A download is covered by the files session it came from.
        if usage == 10, let userId, !userId.isEmpty,
            agent?.tunnels.contains(where: {
                $0.usage == 5 && $0.isActive && $0.fileAccessApproved && $0.userId == userId
            }) == true
        {
            fileAccessApproved = true
            return true
        }

        // So are transfers from the same person while their files session is open.
        if usage == 5, !awaitingFileApproval, let userId, !userId.isEmpty,
            let action, ["download", "uploadhash", "upload", "uploadcancel", "uploaddone"].contains(action),
            let source = agent?.tunnels.first(where: {
                $0.usage == 5 && $0.isActive && $0.fileAccessApproved && $0.userId == userId
            })
        {
            transferConsentSource = source
            return true
        }

        if !awaitingFileApproval {
            SupportLog.shared.record(.fileApprovalRequested, session: id)
        }
        awaitingFileApproval = true
        AppState.shared.refreshFileSessionApproval()
        return false
    }

    init(url: URL, metadata: [String: Any], agent: MeshAgent, relayFingerprint: Data?) {
        self.url = url
        self.metadata = metadata
        self.relayFingerprint = relayFingerprint
        self.agent = agent
        super.init()
    }

    // MARK: - Starting and Stopping
    func start() {
        print("MeshTunnel: Starting tunnel for usage \(usage)")

        if usage == 2 {
            // Is screen sharing turned on?
            let permission = sessionPermissionAllowed()
            guard permission.0 else {
                print("MeshTunnel: Desktop session blocked - \(permission.1)")
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    NotificationManager.shared.showNotification(
                        title: "Mesh Agent",
                        body: MeshIssueCode.sessionDisabled.message
                    )
                    self.agent?.removeTunnel(self)
                }
                return
            }
            
            print("MeshTunnel: Usage 2 (Desktop) -> Delegating to Broadcast Extension")
            // The extension reads this when the user starts sharing.
            if let defaults = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios") {
                defaults.set(false, forKey: "broadcastKillSwitch")
                var request: [String: Any] = ["id": id.uuidString, "url": url.absoluteString]
                request["relayFingerprint"] = relayFingerprint
                defaults.set(request, forKey: "broadcastRelayRequest")
            }
            isActive = true

            // Tell the user someone is waiting.
            DispatchQueue.main.async {
                NotificationManager.shared.showNotification(
                    title: "Desktop Session Started",
                    body: "A screen sharing session is active. Use the broadcast picker to start sharing."
                )
                NotificationManager.shared.showToast(
                    message: "Desktop Session Ready: Start Broadcast")
            }
            return
        }

        handshakeState = 0
        let connection: SupportLog.Connection = usage == 2 ? .desktopRelay : (usage == 5 ? .fileRelay : .relay)
        webSocketManager = WebSocketManager(url: url, connection: connection, relayFingerprint: relayFingerprint, callbackQueue: .main)
        webSocketManager?.delegate = self
        webSocketManager?.connect()
        isActive = true
    }

    // The operator is still waiting, so tell them before closing.
    func rejectPendingDesktopSession() {
        guard usage == 2, isActive else { return }
        let rejection = DesktopRelayRejection(url: url, relayFingerprint: relayFingerprint)
        rejection.connect()
        stop()
    }

    func stop() {
        guard isActive else { 
            print("MeshTunnel: Stop called but tunnel already inactive (usage: \(usage))")
            return 
        }
        print("MeshTunnel: Stopping tunnel (usage: \(usage), id: \(id))")
        isActive = false
        if usage == 5 || usage == 10 {
            SupportLog.shared.record(.fileTunnelClosed, session: id)
        }
        awaitingFileApproval = false
        queuedFileCommands.removeAll()

        if usage == 2,
            let defaults = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios"),
            defaults.dictionary(forKey: "broadcastRelayRequest")?["id"] as? String == id.uuidString
        {
            defaults.removeObject(forKey: "broadcastRelayRequest")
        }

        stopKeepAliveTimer()
        closeDownload()
        finishUpload(commit: false)
        webSocketManager?.delegate = nil
        webSocketManager?.invalidate()
        webSocketManager = nil
        agent?.removeTunnel(self)
    }

    // MARK: - Keeping the Session Open
    private func startKeepAliveTimer() {
        stopKeepAliveTimer()
        DispatchQueue.main.async { [self] in
            self.keepAliveTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) {
                [weak self] _ in
                // One empty byte
                self?.webSocketManager?.send(data: Data([0x00]))
            }
        }
    }

    private func stopKeepAliveTimer() {
        keepAliveTimer?.invalidate()
        keepAliveTimer = nil
    }

    // MARK: - Sending
    func sendData(_ data: Data) {
        guard isActive else { return }
        webSocketManager?.send(data: data)
    }

    func sendText(_ text: String) {
        guard isActive else { return }
        webSocketManager?.send(text: text)
    }

    func sendCtrlResponse(_ json: [String: Any]) {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: json),
            let jsonString = String(data: jsonData, encoding: .utf8)
        else {
            return
        }
        // The viewer expects these as text.
        sendText(jsonString)
    }

    fileprivate func sendBinaryJSON(_ dictionary: [String: Any]) {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: dictionary),
            let jsonString = String(data: jsonData, encoding: .utf8)
        else {
            return
        }
        sendText(jsonString)
    }

    // MARK: - Screen Size
    // TODO: nothing calls this since the extension started sending the screen itself.
    func updateDesktopSizeFromBroadcast(width: Int, height: Int) {
        guard usage == 2 else { return }
        let w = max(1, min(width, height))
        let h = max(1, max(width, height))
        overrideDesktopPixelSize = (w, h)
        print("MeshTunnel: 📐 Override desktop size from broadcast: \(w)x\(h)")
        sendDisplaySize()
    }

    private func getPreferredDesktopPixelSize() -> (width: Int, height: Int, source: String) {
        if let overrideDesktopPixelSize {
            return (
                overrideDesktopPixelSize.width, overrideDesktopPixelSize.height,
                "override_broadcast"
            )
        }
        if let shared = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios") {
            let w = shared.integer(forKey: "lastBroadcastWidth")
            let h = shared.integer(forKey: "lastBroadcastHeight")
            if w > 0, h > 0 {
                return (min(w, h), max(w, h), "cached_broadcast")
            }
        }

        // Otherwise use the size of the screen.
        let native = UIScreen.main.nativeBounds
        return (
            Int(min(native.width, native.height)), Int(max(native.width, native.height)),
            "native_bounds"
        )
    }

    private func applyFitCap(width: Int, height: Int) -> (width: Int, height: Int, didCap: Bool) {
        let maxDim = 2048  // Longest side in pixels
        let maxSide = max(width, height)
        guard maxSide > maxDim else { return (width, height, false) }
        let factor = Double(maxDim) / Double(maxSide)
        return (max(1, Int(Double(width) * factor)), max(1, Int(Double(height) * factor)), true)
    }

    private func sendDisplaySize() {
        print("MeshTunnel: Sending display size")
        // Command 7 tells the viewer the size of the screen.
        // Command, message length, width, height. Each is two bytes.
        var data = Data()
        data.append(contentsOf: [0x00, 0x07])  // Command 7
        data.append(contentsOf: [0x00, 0x08])  // Message length

        let bounds = UIScreen.main.bounds
        let scale = UIScreen.main.scale
        let native = UIScreen.main.nativeBounds

        let base = getPreferredDesktopPixelSize()
        print(
            "MeshTunnel: 📐 UIScreen.bounds=\(bounds.size.width)x\(bounds.size.height) scale=\(scale) native=\(Int(native.width))x\(Int(native.height))"
        )
        print("MeshTunnel: 📐 Desktop base size=\(base.width)x\(base.height) (\(base.source))")

        var width = base.width
        var height = base.height

        // Half size. 1024 would be full size.
        let scaling = 512
        width = (width * scaling) / 1024
        height = (height * scaling) / 1024

        let capped = applyFitCap(width: width, height: height)
        if capped.didCap {
            print(
                "MeshTunnel: 📐 Fit cap applied → \(width)x\(height) → \(capped.width)x\(capped.height)"
            )
            width = capped.width
            height = capped.height
        }

        print("MeshTunnel: Reporting display size \(width)x\(height) (scaling \(scaling))")

        let w16 = UInt16(clamping: width)
        let h16 = UInt16(clamping: height)

        data.append(contentsOf: [UInt8(w16 >> 8), UInt8(w16 & 0xFF)])
        data.append(contentsOf: [UInt8(h16 >> 8), UInt8(h16 & 0xFF)])

        sendData(data)
    }

    // MARK: - Screen Commands
    // iOS doesn't let an app control the device, so mouse and keyboard are ignored.
    private func handleDesktopCommand(_ json: [String: Any]) {
        if let type = json["type"] as? String {
            switch type {
            case "options":
                // Picture settings
                break
            case "mouse":
                // Mouse
                break
            case "keyboard":
                // Keyboard
                break
            default:
                break
            }
        }
    }

    // MARK: - File Requests
    private func handleFilesCommand(_ json: [String: Any]) {
        guard let action = json["action"] as? String else { return }

        if !AppState.shared.allowFilesSessions {
            print("MeshTunnel: File session rejected (disabled in settings)")
            var response = json
            response["error"] = "disabled_by_user"
            sendBinaryJSON(response)
            DispatchQueue.main.async { [weak self] in
                self?.stop()
            }
            return
        }

        // Keep the first few requests until the user decides.
        guard hasFileAccessConsent(for: action) else {
            if queuedFileCommands.count < 32 {
                queuedFileCommands.append(json)
            }
            return
        }

        // These arrive for every part of a file, so don't log them.
        if action == "download", json["sub"] as? String == "ack" {
            handleDownload(json)
            return
        }
        if let data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]),
            let payload = String(data: data, encoding: .utf8)
        {
            print("MeshTunnel: Files command payload: \(payload)")
        } else {
            print("MeshTunnel: Files command '\(action)' path=\(json["path"] ?? "nil")")
        }

        switch action {
        case "ls":
            handleLS(json)
        case "download":
            handleDownload(json)
        case "upload":
            handleUploadRequest(json)
        case "uploadhash":
            handleUploadHash(json)
        case "rename", "mkdir":
            handleFileMutation(json, action: action)
        case "uploadcancel", "uploaddone":
            guard let reqid = transferID(json["reqid"]), reqid == currentUpload?.reqid else { return }
            finishUpload(commit: action == "uploaddone", reply: true)
        case "rm":
            handleRM(json)
        default:
            print("MeshTunnel: Unhandled files action: \(action)")
            break
        }
    }

    // MARK: - Upload Check
    // Sends the hash of a file that is about to be replaced, so MeshCentral can skip it if it hasn't changed.
    private func handleUploadHash(_ json: [String: Any]) {
        SupportLog.shared.record(.fileHashRequested, session: id)
        guard let reqid = transferID(json["reqid"]), let path = json["path"] as? String
        else { return }

        var reply: [String: Any] = [
            "action": "uploadhash", "reqid": reqid.base, "path": path, "hash": NSNull(),
        ]
        reply["name"] = json["name"]
        reply["tag"] = json["tag"]
        var filePath = path
        if let name = json["name"] as? String, !name.isEmpty {
            guard Self.isFileName(name) else {
                sendBinaryJSON(reply)
                return
            }
            filePath += "/" + name
        }
        guard let source = resolveDownloadFile(filePath) else {
            sendBinaryJSON(reply)
            return
        }

        let response = reply
        DispatchQueue.global(qos: .utility).async { [weak self] in
            defer {
                try? source.handle.close()
                source.scope?.stopAccessingSecurityScopedResource()
            }
            var result = response
            do {
                var hash = SHA384()
                while let bytes = try source.handle.read(upToCount: 65_536), !bytes.isEmpty {
                    hash.update(data: bytes)
                }
                result["hash"] = hash.finalize().map { String(format: "%02x", $0) }.joined()
            } catch {
                print("MeshTunnel: Upload hash could not be read")
            }
            let completed = result
            DispatchQueue.main.async { [weak self] in
                self?.sendBinaryJSON(completed)
            }
        }
    }

    // MARK: - File Names and Folders
    // A plain name, so it can't point to another folder.
    private static func isFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".."
            && !name.contains("/") && !name.contains("\\") && !name.utf8.contains(0)
    }

    // Finds a file or folder inside the shared one. Returns nil for anything outside it.
    private static func selectedFolderEntry(_ path: String, in folder: URL) -> URL? {
        let components = path.split(separator: "/").map(String.init)
        guard components.count >= 2,
            components.first?.lowercased() == folder.lastPathComponent.lowercased(),
            components.allSatisfy(isFileName), let name = components.last
        else { return nil }

        let base = folder.resolvingSymlinksInPath().standardizedFileURL
        let parent = components.dropFirst().dropLast().reduce(base) { $0.appendingPathComponent($1) }
            .resolvingSymlinksInPath().standardizedFileURL
        guard parent.path == base.path || parent.path.hasPrefix(base.path + "/") else { return nil }
        return parent.appendingPathComponent(name)
    }

    // MARK: - Rename and New Folder
    private func handleFileMutation(_ json: [String: Any], action: String) {
        var reply: [String: Any] = ["action": action]
        reply["reqid"] = json["reqid"]
        SupportLog.shared.record(action == "mkdir" ? .fileFolderCreationRequested : .fileRenameRequested, session: id)
        defer {
            SupportLog.shared.record(reply["error"] == nil ? .fileMutationCompleted : .fileMutationFailed, session: id)
            sendBinaryJSON(reply)
        }
        guard let path = json["path"] as? String,
            let folder = AppState.shared.resolveUserFilesFolderURL()
        else {
            reply["error"] = "invalid_path"
            return
        }

        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        if action == "mkdir" {
            guard let target = Self.selectedFolderEntry(path, in: folder) else {
                reply["error"] = "invalid_path"
                return
            }
            do {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                reply["ok"] = 1
            } catch {
                reply["error"] = "mkdir_failed"
            }
            return
        }

        guard let oldName = json["oldname"] as? String, let newName = json["newname"] as? String else {
            reply["error"] = "invalid_path"
            return
        }
        // At the top level, only the shared folder itself is listed.
        let atVirtualRoot = path.split(separator: "/").isEmpty
        guard atVirtualRoot || (Self.isFileName(oldName) && Self.isFileName(newName)),
            let source = Self.selectedFolderEntry(atVirtualRoot ? oldName : path + "/" + oldName, in: folder),
            let destination = Self.selectedFolderEntry(atVirtualRoot ? newName : path + "/" + newName, in: folder),
            source.deletingLastPathComponent() == destination.deletingLastPathComponent()
        else {
            reply["error"] = "invalid_path"
            return
        }

        do {
            if source.path != destination.path {
                try FileManager.default.moveItem(at: source, to: destination)
            // The name is the same, so just check that it exists.
            } else {
                _ = try source.resourceValues(forKeys: [.isDirectoryKey])
            }
            reply["ok"] = 1
        } catch {
            reply["error"] = "rename_failed"
        }
    }

    // The viewer sends this as text or as a number.
    private func transferID(_ value: Any?) -> AnyHashable? {
        if let text = value as? String { return AnyHashable(text) }
        if let number = value as? NSNumber { return AnyHashable(number) }
        return nil
    }

    // MARK: - Downloads
    private func handleDownload(_ json: [String: Any]) {
        guard let id = transferID(json["id"]), let sub = json["sub"] as? String else { return }
        if sub == "start" {
            SupportLog.shared.record(.fileDownloadStarted, session: self.id)
            // Only one download at a time, so cancel the earlier one.
            if let previous = currentDownload?.id {
                closeDownload()
                sendBinaryJSON(["action": "download", "sub": "cancel", "id": previous.base])
            }
            guard let path = json["path"] as? String, let source = resolveDownloadFile(path) else {
                SupportLog.shared.record(.fileDownloadFailed, session: self.id)
                sendBinaryJSON(["action": "download", "sub": "cancel", "id": id.base])
                return
            }
            currentDownload = DownloadContext(id: id, handle: source.handle, scope: source.scope)
            sendBinaryJSON(["action": "download", "sub": "start", "id": id.base])
            return
        }

        guard var download = currentDownload, download.id == id else { return }
        if sub == "stop" || sub == "cancel" {
            SupportLog.shared.record(.fileDownloadCancelled, session: self.id)
            closeDownload()
            return
        }
        let blocks: Int
        // Send up to 8 parts at first, then one more each time the viewer confirms one.
        switch sub {
        case "startack" where !download.started:
            download.started = true
            currentDownload = download
            blocks = min(max(json["ack"] as? Int ?? 8, 1), 8)
        case "ack" where download.started:
            blocks = 1
        default:
            return
        }

        do {
            for _ in 0..<blocks {
                let packet = try Self.readDownloadPacket(from: download.handle)
                sendData(packet)
                if packet[3] == 1 {
                    SupportLog.shared.record(.fileDownloadCompleted, session: self.id)
                    closeDownload()
                    break
                }
            }
        } catch {
            SupportLog.shared.record(.fileDownloadFailed, session: self.id)
            closeDownload()
            sendBinaryJSON(["action": "download", "sub": "cancel", "id": id.base])
        }
    }

    // Each part starts with 4 bytes. The last of them is 1 when the file is finished.
    private static func readDownloadPacket(from handle: FileHandle) throws -> Data {
        let packetSize = 16_384
        var packet = Data([1, 0, 0, 0])
        while packet.count < packetSize {
            guard let bytes = try handle.read(upToCount: packetSize - packet.count), !bytes.isEmpty else {
                packet[3] = 1
                break
            }
            packet.append(bytes)
        }
        return packet
    }

    // Opens a file in the shared folder. Returns nil for anything outside it.
    private func resolveDownloadFile(_ path: String) -> (handle: FileHandle, scope: URL?)? {
        guard let folder = AppState.shared.resolveUserFilesFolderURL() else { return nil }
        let components = path.split(separator: "/").map(String.init)
        guard components.count > 1, components.first?.lowercased() == folder.lastPathComponent.lowercased(),
            !components.contains("."), !components.contains("..")
        else { return nil }

        let scoped = folder.startAccessingSecurityScopedResource()
        let base = folder.resolvingSymlinksInPath().standardizedFileURL
        let target = components.dropFirst().reduce(base) { $0.appendingPathComponent($1) }
            .resolvingSymlinksInPath().standardizedFileURL
        guard target.path.hasPrefix(base.path + "/"),
            (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
            let handle = try? FileHandle(forReadingFrom: target)
        else {
            if scoped { folder.stopAccessingSecurityScopedResource() }
            return nil
        }
        return (handle, scoped ? folder : nil)
    }

    private func closeDownload() {
        guard let download = currentDownload else { return }
        currentDownload = nil
        try? download.handle.close()
        download.scope?.stopAccessingSecurityScopedResource()
    }

    // MARK: - Uploads
    // The file is saved under a temporary name first, so a failed upload never leaves half a file.
    private func finishUpload(commit: Bool, reply: Bool = false) {
        guard let upload = currentUpload else { return }
        currentUpload = nil
        defer {
            try? FileManager.default.removeItem(at: upload.temporaryURL)
            upload.scope?.stopAccessingSecurityScopedResource()
        }

        do {
            try upload.handle.close()
            if commit {
                if let expected = upload.expectedSize, upload.bytesWritten != expected {
                    throw CocoaError(.fileWriteUnknown)
                }
                if FileManager.default.fileExists(atPath: upload.fileURL.path) {
                    _ = try FileManager.default.replaceItemAt(upload.fileURL, withItemAt: upload.temporaryURL)
                } else {
                    try FileManager.default.moveItem(at: upload.temporaryURL, to: upload.fileURL)
                }
            }
            SupportLog.shared.record(commit ? .fileUploadCompleted : .fileUploadCancelled, session: id)
            if reply {
                sendBinaryJSON(["action": commit ? "uploaddone" : "uploadcancel", "reqid": upload.reqid.base])
            }
        } catch {
            SupportLog.shared.record(.fileUploadFailed, session: id)
            if reply { sendBinaryJSON(["action": "uploaderror", "reqid": upload.reqid.base]) }
        }
    }

    // Saves the next part of the file.
    private func writeUploadChunk(_ data: Data) {
        guard var upload = currentUpload else { return }
        guard AppState.shared.allowFilesSessions,
            fileAccessApproved || transferConsentSource?.isActive == true
        else {
            SupportLog.shared.record(.fileUploadFailed, session: id)
            finishUpload(commit: false)
            sendBinaryJSON(["action": "uploaderror", "reqid": upload.reqid.base])
            return
        }
        // A leading zero marks file data that could look like JSON, so skip it.
        let payload = data.first == 0 ? data.dropFirst() : data
        do {
            if let expectedSize = upload.expectedSize,
                payload.count > expectedSize - upload.bytesWritten
            {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try upload.handle.write(contentsOf: payload)
            upload.bytesWritten += payload.count
            currentUpload = upload
            sendBinaryJSON(["action": "uploadack", "reqid": upload.reqid.base])
        } catch {
            SupportLog.shared.record(.fileUploadFailed, session: id)
            finishUpload(commit: false)
            sendBinaryJSON(["action": "uploaderror", "reqid": upload.reqid.base])
        }
    }

    // MARK: - Deleting
    private func handleRM(_ json: [String: Any]) {
        let path = (json["path"] as? String) ?? ""
        let delFiles = (json["delfiles"] as? [String]) ?? []
        let rec = (json["rec"] as? Bool) ?? false

        if AppState.shared.resolveUserFilesFolderURL() == nil {
            var response = json
            response["error"] = "no_folder_selected"
            sendBinaryJSON(response)
            return
        }

        var scopeURLToStop: URL?
        var didStartScope = false
        guard let resolved = resolveFilesDirectoryURL(meshPath: path),
            let dirURL = resolved.url
        else {
            var response = json
            response["error"] = "invalid_path"
            sendBinaryJSON(response)
            return
        }
        scopeURLToStop = resolved.securityScopedURL
        didStartScope = resolved.didStartSecurityScope
        defer {
            if didStartScope, let u = scopeURLToStop {
                u.stopAccessingSecurityScopedResource()
            }
        }

        var deleted: [String] = []
        for name in delFiles {
            let target = dirURL.appendingPathComponent(name)
            do {
                if rec {
                    // Delete folders and everything in them.
                    try FileManager.default.removeItem(at: target)
                } else {
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir),
                        !isDir.boolValue
                    {
                        try FileManager.default.removeItem(at: target)
                    } else {
                        continue
                    }
                }
                deleted.append(name)
            } catch {
                // Skip this one and keep going. The viewer is told which ones worked.
                print("MeshTunnel: RM failed for \(name): \(error)")
            }
        }

        var response = json
        response["ok"] = 1
        response["result"] = 1
        response["deleted"] = deleted
        response["success"] = !deleted.isEmpty
        sendBinaryJSON(response)

        // Send the folder again so the viewer stays in it.
        if !deleted.isEmpty,
            let lastReq = lastFilesDirRequest,
            (lastReq["path"] as? String) == path
        {
            var refresh = lastReq
            refresh["action"] = "ls"

            if let resolved2 = resolveFilesDirectoryURL(meshPath: path),
                let dirURL2 = resolved2.url
            {
                // iOS needs to be asked for access to this folder again.
                if resolved2.didStartSecurityScope == false, let scope = resolved2.securityScopedURL
                {
                    _ = scope.startAccessingSecurityScopedResource()
                }
                defer {
                    if let scope = resolved2.securityScopedURL {
                        scope.stopAccessingSecurityScopedResource()
                    }
                }

                do {
                    let urls = try FileManager.default.contentsOfDirectory(
                        at: dirURL2,
                        includingPropertiesForKeys: [
                            .isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
                        ],
                        options: [.skipsHiddenFiles]
                    )
                    let items: [[String: Any]] = urls.map { url in
                        let values = try? url.resourceValues(forKeys: [
                            .isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
                        ])
                        let isDir = values?.isDirectory ?? false
                        return [
                            "n": url.lastPathComponent,
                            "t": isDir ? 2 : 3,
                            "s": values?.fileSize ?? 0,
                            "d": Int(
                                values?.contentModificationDate?.timeIntervalSince1970 ?? 0
                            ),
                        ]
                    }
                    refresh["dir"] = items
                } catch {
                    print("MeshTunnel: Refresh ls failed for \(dirURL2.path): \(error)")
                    refresh["dir"] = []
                }
            } else {
                refresh["dir"] = []
            }

            sendBinaryJSON(refresh)
        }
    }

    // MARK: - Starting an Upload
    private func handleUploadRequest(_ json: [String: Any]) {
        guard let reqid = transferID(json["reqid"]) else { return }
        func reject() {
            SupportLog.shared.record(.fileUploadFailed, session: id)
            sendBinaryJSON(["action": "uploaderror", "reqid": reqid.base])
        }

        guard currentUpload == nil, let path = json["path"] as? String,
            let folder = AppState.shared.resolveUserFilesFolderURL()
        else { reject(); return }

        var components = path.split(separator: "/").map(String.init)
        let name = (json["name"] as? String) ?? components.popLast() ?? ""
        let size = json["size"] as? Int
        guard !name.isEmpty, !name.contains("/"), !name.contains("\\"),
            name != ".", name != "..", size.map({ $0 >= 0 }) ?? true,
            components.first?.lowercased() == folder.lastPathComponent.lowercased(),
            !components.contains("."), !components.contains("..")
        else { reject(); return }

        let scoped = folder.startAccessingSecurityScopedResource()
        let base = folder.resolvingSymlinksInPath().standardizedFileURL
        let directory = components.dropFirst().reduce(base) { $0.appendingPathComponent($1) }
            .resolvingSymlinksInPath().standardizedFileURL
        guard directory.path == base.path || directory.path.hasPrefix(base.path + "/") else {
            if scoped { folder.stopAccessingSecurityScopedResource() }
            reject()
            return
        }

        let file = directory.appendingPathComponent(name)
        let temporary = directory.appendingPathComponent(".mesh-upload-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let values = try? file.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                values.isDirectory == true || values.isSymbolicLink == true
            {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let handle = try FileHandle(forWritingTo: temporary)
            currentUpload = UploadContext(reqid: reqid, expectedSize: size, bytesWritten: 0,
                fileURL: file, temporaryURL: temporary, handle: handle, scope: scoped ? folder : nil)
            SupportLog.shared.record(.fileUploadPrepared, session: id)
            sendBinaryJSON(["action": "uploadstart", "reqid": reqid.base])
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            if scoped { folder.stopAccessingSecurityScopedResource() }
            reject()
        }
    }

    // MARK: - Listing a Folder
    private func handleLS(_ json: [String: Any]) {
        let path = json["path"] as? String ?? ""
        var response = json
        var listingFailed = false
        defer {
            let failed = listingFailed || response["error"] != nil
            SupportLog.shared.record(failed ? .fileListingFailed : .fileListingCompleted, session: id)
        }

        // Lists the folder the user picked in Settings. The other names below are the app's own folders,
        // but listing those is refused further down.
        func makeDirEntry(name: String) -> [String: Any] { ["n": name, "t": 2] }

        func listDirectory(_ dirURL: URL) -> [[String: Any]] {
            let urls: [URL]
            do {
                urls = try FileManager.default.contentsOfDirectory(
                    at: dirURL,
                    includingPropertiesForKeys: [
                        .isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
                    ],
                    options: [.skipsHiddenFiles]
                )
            } catch {
                listingFailed = true
                print("MeshTunnel: LS failed for \(dirURL.path): \(error)")
                return []
            }

            var items: [[String: Any]] = []
            items.reserveCapacity(urls.count)
            for url in urls {
                let values = try? url.resourceValues(forKeys: [
                    .isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
                ])
                let isDir = values?.isDirectory ?? false
                items.append([
                    "n": url.lastPathComponent,
                    "t": isDir ? 2 : 3,
                    "s": values?.fileSize ?? 0,
                    "d": Int(values?.contentModificationDate?.timeIntervalSince1970 ?? 0),
                ])
            }
            return items
        }

        func baseURL(forRoot root: String) -> URL? {
            let fm = FileManager.default
            switch root.lowercased() {
            case "files", "documents":
                return fm.urls(for: .documentDirectory, in: .userDomainMask).first
            case "app support", "appsupport":
                return fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            case "caches", "cache":
                return fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            case "temp", "tmp":
                return fm.temporaryDirectory
            default:
                // The folder the user picked, by its real name.
                if let userFolderName, root.lowercased() == userFolderName.lowercased() {
                    return userFolderURL
                }
                return nil
            }
        }

        func safeChildURL(base: URL, relativeComponents: [String]) -> URL? {
            // Don't let the path lead outside this folder.
            let candidate = relativeComponents.reduce(base) { $0.appendingPathComponent($1) }
                .standardizedFileURL
            let baseStd = base.standardizedFileURL
            if candidate.path == baseStd.path || candidate.path.hasPrefix(baseStd.path + "/") {
                return candidate
            }
            return nil
        }

        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let userFolderURL = AppState.shared.resolveUserFilesFolderURL()
        let userFolderName = userFolderURL?.lastPathComponent

        guard let userFolderURL, let userFolderName else {
            response["dir"] = []
            response["error"] = "no_folder_selected"
            sendBinaryJSON(response)
            return
        }

        if trimmed.isEmpty || trimmed == "/" {
            // The viewer asks for the top level after a change, so stay in the open folder.
            if let lastReq = lastFilesDirRequest, (lastReq["path"] as? String) == userFolderName {
                var isDir: ObjCBool = false
                let started = userFolderURL.startAccessingSecurityScopedResource()
                defer { if started { userFolderURL.stopAccessingSecurityScopedResource() } }
                if FileManager.default.fileExists(atPath: userFolderURL.path, isDirectory: &isDir),
                    isDir.boolValue
                {
                    response["path"] = userFolderName
                    response["dir"] = listDirectory(userFolderURL)
                    print("MeshTunnel: Root ls redirected to '\(userFolderName)' (stay in folder)")
                } else {
                    response["dir"] = [makeDirEntry(name: userFolderName)]
                }
            } else {
                // The top level only shows the folder the user picked.
                response["dir"] = [makeDirEntry(name: userFolderName)]
            }
        } else {
            lastFilesDirRequest = json

            // The first part of the path is the top folder.
            let comps = trimmed.split(separator: "/").map(String.init)
            guard let root = comps.first, let base = baseURL(forRoot: root) else {
                response["dir"] = []
                response["error"] = "invalid_root"
                sendBinaryJSON(response)
                return
            }

            if root.lowercased() == "app support" || root.lowercased() == "appsupport" {
                try? FileManager.default.createDirectory(
                    at: base, withIntermediateDirectories: true)
            }

            let rel = Array(comps.dropFirst())
            guard let target = safeChildURL(base: base, relativeComponents: rel) else {
                listingFailed = true
                response["dir"] = []
                sendBinaryJSON(response)
                return
            }

            var isDir: ObjCBool = false
            let isUserSelectedRoot: Bool = root.lowercased() == userFolderName.lowercased()

            if isUserSelectedRoot {
                let started = userFolderURL.startAccessingSecurityScopedResource()
                print(
                    "MeshTunnel: User Files scope started=\(started) base=\(userFolderURL.path) target=\(target.path)"
                )
                defer { if started { userFolderURL.stopAccessingSecurityScopedResource() } }
                if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir),
                    isDir.boolValue
                {
                    response["dir"] = listDirectory(target)
                } else {
                    listingFailed = true
                    response["dir"] = []
                }
            } else {
                response["dir"] = []
                response["error"] = "invalid_root"
            }
        }

        sendBinaryJSON(response)
    }

    // Finds the real folder for a path from the viewer. The caller has to end access when it is done.
    private func resolveFilesDirectoryURL(meshPath: String) -> (
        url: URL?, securityScopedURL: URL?, didStartSecurityScope: Bool
    )? {
        let trimmed = meshPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "/" { return (nil, nil, false) }
        let userFolderURL = AppState.shared.resolveUserFilesFolderURL()
        let userFolderName = userFolderURL?.lastPathComponent

        func baseURL(forRoot root: String) -> URL? {
            let fm = FileManager.default
            switch root.lowercased() {
            case "files", "documents":
                return fm.urls(for: .documentDirectory, in: .userDomainMask).first
            case "app support", "appsupport":
                return fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            case "caches", "cache":
                return fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            case "temp", "tmp":
                return fm.temporaryDirectory
            default:
                if let userFolderName, root.lowercased() == userFolderName.lowercased() {
                    return userFolderURL
                }
                return nil
            }
        }

        func safeChildURL(base: URL, relativeComponents: [String]) -> URL? {
            let candidate = relativeComponents.reduce(base) { $0.appendingPathComponent($1) }
                .standardizedFileURL
            let baseStd = base.standardizedFileURL
            if candidate.path == baseStd.path || candidate.path.hasPrefix(baseStd.path + "/") {
                return candidate
            }
            return nil
        }

        let comps = trimmed.split(separator: "/").map(String.init)
        guard let root = comps.first, let base = baseURL(forRoot: root) else { return nil }

        var startedScope = false
        var scopeURL: URL? = nil
        if let userFolderName, root.lowercased() == userFolderName.lowercased() {
            scopeURL = base
            if let scopeURL {
                startedScope = scopeURL.startAccessingSecurityScopedResource()
            }
        }

        if root.lowercased() == "app support" || root.lowercased() == "appsupport" {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        }
        let rel = Array(comps.dropFirst())
        let url = safeChildURL(base: base, relativeComponents: rel)
        return (url, scopeURL, startedScope)
    }

    // MARK: - Terminal
    // iOS doesn't allow a terminal, so these are ignored.
    private func handleTerminalCommand(_ json: [String: Any]) {
        if let action = json["action"] as? String {
            switch action {
            case "start":
                // Start
                break
            case "stdin":
                // Typed text
                break
            default:
                break
            }
        }
    }
}

// MARK: - Session Connection
extension MeshTunnel: WebSocketManagerDelegate {
    func webSocketDidConnect(tlsCertHash: Data?) {
        if usage == 5 || usage == 10 {
            SupportLog.shared.record(.fileRelaySocketOpened, session: id)
        }
        print("MeshTunnel: WebSocket connected, waiting for handshake...")
    }

    func webSocketDidDisconnect(error: Error?) {
        let errorDesc = error?.localizedDescription ?? "No error"
        print("MeshTunnel: Disconnected - \(errorDesc)")
        
        if isActive, error != nil || handshakeState != 2 {
            let issue = MeshIssueCode.connectionFailure(
                error, fallback: handshakeState == 2 ? .tunnelLost : .tunnelUnavailable
            )
            if usage == 5 || usage == 10 {
                SupportLog.shared.record(.fileTunnelIssue, issue: issue, session: id)
            }
            NotificationManager.shared.showToast(message: issue.message)
        } else if isActive && usage == 2 {
            NotificationManager.shared.showNotification(
                title: "Mesh Agent", body: MeshIssueCode.streamEnded.message)
        }

        stop()
    }

    // A file part, a picture command or a message.
    func webSocketDidReceiveData(_ data: Data) {
        if handshakeState < 2 {
            if let text = String(data: data, encoding: .utf8) {
                webSocketDidReceiveText(text)
            }
            return
        }

        if data.first == 0x7B, let text = String(data: data, encoding: .utf8) {
            processJSONMessage(text)
        } else if usage == 2 {
            processBinaryDesktopCommand(data)
        } else if usage == 5 {
            writeUploadChunk(data)
        }
    }

    // MARK: - Picture Settings From the Viewer
    private func processBinaryDesktopCommand(_ data: Data) {
        guard data.count >= 2 else { return }
        let command = Int(data[0]) << 8 | Int(data[1])

        switch command {
        case 5:  // Picture settings
            // Show the first bytes in the debug log.
            let hexString = data.prefix(min(data.count, 16)).map { String(format: "%02X", $0) }
                .joined(separator: " ")
            print("MeshTunnel: 📦 Desktop settings packet (\(data.count) bytes)")
            print("MeshTunnel: 📦 HEX: \(hexString)")

            if data.count >= 6 {
                // Command, message length, then:
                // 1 = JPEG, 2 = PNG, 3 = TIFF, 4 = WebP
                // Quality from 0 to 100
                // Scaling, where 1024 is full size

                let imageType = Int(data[4])
                let quality = Int(data[5])
                let imageTypeStr = ["Unknown", "PNG", "TIFF", "JPEG", "WEBP"][min(imageType, 4)]
                print("MeshTunnel: 📊 Byte[4]=\(data[4]) → ImageType=\(imageType)(\(imageTypeStr))")
                print("MeshTunnel: 📊 Byte[5]=\(data[5]) → Quality=\(quality)%")

                // Older viewers don't send the scaling.
                var scaling = 1024
                if data.count >= 8 {
                    scaling = (Int(data[6]) << 8) | Int(data[7])
                    print(
                        "MeshTunnel: 📊 Byte[6-7]=\(data[6]) \(data[7]) → Scaling=\(scaling)/1024 (\(Int(scaling * 100 / 1024))%)"
                    )
                }

                // TODO: these are only logged. The extension uses the settings from ScreenCaptureManager.
                let mobileQuality: Int
                if quality >= 80 {
                    mobileQuality = 50
                } else if quality >= 60 {
                    mobileQuality = 40
                } else if quality >= 40 {
                    mobileQuality = 30
                } else if quality >= 20 {
                    mobileQuality = 20
                } else {
                    mobileQuality = 10
                }

                print(
                    "MeshTunnel: 🎚️  Quality remapped: Server \(quality)% → Device \(mobileQuality)% (mobile optimized)"
                )

            }
            sendDisplaySize()

        case 6:  // Send the full picture again
            print("MeshTunnel: Received desktop refresh request")
            // The picture comes from the extension, so ask the user to start sharing.
            print(
                "MeshTunnel: No active broadcast. User must start broadcast picker for full-screen capture."
            )
            NotificationManager.shared.showToast(
                message: "Tap 'Start Full Screen' button to share screen")
        default:
            break
        }
    }

    // MARK: - Messages From the Viewer
    private func processJSONMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            // Not JSON, so it can only be part of a file.
            if usage == 5, currentUpload != nil {
                writeUploadChunk(Data(text.utf8))
            }
            return
        }

        switch usage {
        case 1:  // Terminal
            handleTerminalCommand(json)
        case 2:  // Desktop
            handleDesktopCommand(json)
        case 5:  // Files
            handleFilesCommand(json)
        case 10:  // File download
            if let data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]),
                let payload = String(data: data, encoding: .utf8)
            {
                print("MeshTunnel: DeviceFile(10) JSON payload: \(payload)")
            } else {
                print("MeshTunnel: DeviceFile(10) JSON received")
            }
        default:
            break
        }
    }

    // MARK: - Joining the Session
    // First c or cr when the operator is there, then the session type.
    func webSocketDidReceiveText(_ text: String) {
        if handshakeState == 0 {
            if text == "c" || text == "cr" {
                print("MeshTunnel: Handshake started")
                handshakeState = 1
                if usage == 5 || usage == 10 {
                    SupportLog.shared.record(.fileRelayHandshakeStarted, session: id)
                }
            }
            return
        }

        if handshakeState == 1 {
            if text.hasPrefix("{") {
                // Example: {"type":"options","file":"Images/photo.jpg"}
                if let data = text.data(using: .utf8),
                    let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                    let type = json["type"] as? String,
                    type == "options"
                {
                    tunnelOptions = json
                    if usage == 5 || usage == 10 {
                        SupportLog.shared.record(.fileRelayOptionsReceived, session: id)
                    }
                    print("MeshTunnel: Tunnel options received: \(json)")
                    return
                }
                processJSONMessage(text)
                return
            }

            if let xusage = Int(text) {
                print("MeshTunnel: Handshake complete, usage: \(xusage)")
                self.tunnelUsage = xusage
                handshakeState = 2

                let allowedUsages: Set<Int> = [1, 2, 5, 10]
                if !allowedUsages.contains(xusage) {
                    print("MeshTunnel: Unknown/blocked tunnel usage: \(xusage). Closing.")
                    sendBinaryJSON(["error": "tunnel_type_blocked"])
                    stop()
                    return
                }

                if xusage != 10 {
                    startKeepAliveTimer()
                }

                // Everything is ready.
                handleTunnelConnected()
            }
            return
        }

        processJSONMessage(text)
    }

    // Is this type of session turned on in Settings?
    private func sessionPermissionAllowed() -> (Bool, String) {
        switch usage {
        case 2:
            let allowed = AppState.shared.allowScreenSessions
            return (allowed, allowed ? "" : "Screen sharing sessions disabled in settings")
        case 5, 10:
            let allowed = AppState.shared.allowFilesSessions
            return (allowed, allowed ? "" : "File sessions disabled in settings")
        default:
            return (true, "")
        }
    }

    // MARK: - When a Session Is Ready
    private func notifySessionWaiting(title: String, body: String) {
        DispatchQueue.main.async {
            NotificationManager.shared.showNotification(title: title, body: body)
        }
    }

    private func handleTunnelConnected() {
        let permission = sessionPermissionAllowed()
        guard permission.0 else {
            print("MeshTunnel: Session blocked - \(permission.1)")
            sendBinaryJSON(["error": permission.1])
            NotificationManager.shared.showNotification(
                title: "Mesh Agent", body: MeshIssueCode.sessionDisabled.message)
            stop()
            return
        }

        switch usage {
        case 1:  // Terminal
            print("Terminal tunnel active")
        case 2:  // Desktop
            print("Desktop tunnel active")
            sendDisplaySize()
            // The user has to start sharing. iOS doesn't let the app do it.
            print(
                "MeshTunnel: Desktop session ready. Use broadcast picker to start full-screen capture."
            )
            
            // Tell the user someone is waiting.
            DispatchQueue.main.async {
                NotificationManager.shared.showNotification(
                    title: "Desktop Session Started",
                    body: "A screen sharing session is active. Use the broadcast picker to start sharing."
                )
            }

            // TODO: width and height aren't used any more, so this can go.
            let base = getPreferredDesktopPixelSize()
            var width = base.width
            var height = base.height

            let capped = applyFitCap(width: width, height: height)
            if capped.didCap {
                width = capped.width
                height = capped.height
            }

        case 5:  // Files
            SupportLog.shared.record(.fileTunnelOpened, session: id)
            print("Files tunnel active")
            SupportLog.shared.record(.fileBrowserProtocolReady, session: id)
            // The viewer asks for the list of files next.
            if AppState.shared.displayedTunnels.contains(where: { $0.id == id }) {
                notifySessionWaiting(title: "File Session", body: "A file session is active.")
            }
        case 10:  // File download
            SupportLog.shared.record(.fileTunnelOpened, session: id)
            print("DeviceFile tunnel active (usage 10)")
            SupportLog.shared.record(.deviceFileProtocolReady, session: id)
            startDeviceFileTransferIfPossible()
        default:
            print("Unknown tunnel usage: \(usage)")
        }
    }

    // MARK: - Sending a Download
    private func startDeviceFileTransferIfPossible() {
        // Only files in the folder the user picked can be sent.
        guard AppState.shared.resolveUserFilesFolderURL() != nil else {
            print("MeshTunnel: DeviceFile(10) no folder selected, closing")
            stop()
            return
        }
        if !AppState.shared.allowFilesSessions {
            print("MeshTunnel: DeviceFile(10) blocked by user settings")
            stop()
            return
        }

        guard !deviceFileStarted, hasFileAccessConsent() else { return }

        guard let file = tunnelOptions?["file"] as? String,
            let source = resolveDownloadFile(file), let socket = webSocketManager
        else {
            stop()
            return
        }

        deviceFileStarted = true
        let logSession = id
        SupportLog.shared.record(.fileDownloadStarted, session: logSession)
        if AppState.shared.displayedTunnels.contains(where: { $0.id == id }) {
            notifySessionWaiting(title: "File Transfer", body: "A file download is in progress.")
        }
        Task.detached(priority: .utility) { [weak self] in
            defer {
                try? source.handle.close()
                source.scope?.stopAccessingSecurityScopedResource()
            }
            do {
                while let chunk = try source.handle.read(upToCount: 65_535), !chunk.isEmpty {
                    try await socket.sendAndWait(data: chunk)
                }
                SupportLog.shared.record(.fileDownloadCompleted, session: logSession)
            } catch {
                SupportLog.shared.record(.fileDownloadFailed, session: logSession)
                print("MeshTunnel: DeviceFile download interrupted")
            }
            await MainActor.run { [weak self] in self?.stop() }
        }
    }
}

// MARK: - Rejecting a Screen Request
// Joins the waiting operator for a moment, so MeshCentral can tell them the session was closed.
private final class DesktopRelayRejection: WebSocketManagerDelegate {
    private let socket: WebSocketManager

    init(url: URL, relayFingerprint: Data?) {
        socket = WebSocketManager(url: url, connection: .fileTransfer, relayFingerprint: relayFingerprint, callbackQueue: .main)
        socket.delegate = self
    }

    func connect() {
        socket.connect()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            self.close()
        }
    }

    private func close() {
        socket.delegate = nil
        socket.invalidate()
    }

    func webSocketDidConnect(tlsCertHash: Data?) {}

    func webSocketDidDisconnect(error: Error?) {
        close()
    }

    func webSocketDidReceiveData(_ data: Data) {
        if let text = String(data: data, encoding: .utf8) {
            webSocketDidReceiveText(text)
        }
    }

    func webSocketDidReceiveText(_ text: String) {
        if text == "c" || text == "cr" {
            close()
        }
    }
}
