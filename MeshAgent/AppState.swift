import AVFoundation
import Combine
import CoreFoundation
import ReplayKit
import SwiftUI

// MARK: - Connection States and Screens
enum ConnectionState: Int {
    case disconnected = 0
    case connecting = 1
    case authenticating = 2
    case connected = 3
    case reconnecting = 4
}

enum VisibleScreen: Int {
    case main = 1
    case scanner = 2
    case webView = 3
    case auth = 4
    case settings = 5
}

// MARK: - Pairing Link
// Checks a pairing link: mc://server,server certificate hash,device group
struct ServerPairingLink {
    let value: String
    let server: String

    init?(_ input: String) {
        let parts = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: ",")
        guard parts.count == 3, parts[0].lowercased().hasPrefix("mc://"),
            let endpoint = URLComponents(string: "wss://" + parts[0].dropFirst(5)),
            let host = endpoint.percentEncodedHost, !host.isEmpty,
            endpoint.user == nil, endpoint.password == nil,
            endpoint.query == nil, endpoint.fragment == nil,
            endpoint.port.map({ (1...65535).contains($0) }) ?? true,
            parts[1...2].allSatisfy({ value in
                // MeshCentral uses $ and @ in place of / and +.
                let decoded = (value.removingPercentEncoding ?? value)
                    .replacingOccurrences(of: "$", with: "/")
                    .replacingOccurrences(of: "@", with: "+")
                return Data(base64Encoded: decoded)?.count == 48
            })
        else { return nil }

        let server = String(parts[0].dropFirst(5))
            .replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        self.server = server
        value = "mc://\(server),\(parts[1]),\(parts[2])"
    }

    // Accepts mc://pair?link=... as well, which is safer to send in a message.
    init?(url: URL) {
        guard url.scheme?.lowercased() == "mc" else { return nil }
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.host?.lowercased() == "pair",
            components.path.isEmpty || components.path == "/",
            components.user == nil, components.password == nil, components.port == nil,
            components.fragment == nil, let items = components.queryItems,
            items.count == 1, items[0].name == "link", let link = items[0].value
        {
            self.init(link)
        } else {
            self.init(url.absoluteString)
        }
    }
}

// MARK: - Managed Settings
// Settings pushed to the device by an MDM. nil means the MDM didn't set it.
struct ManagedAppConfiguration: Equatable {
    let isManaged: Bool
    let managesServer: Bool
    let connectionString: String?
    let deviceName: String?
    let autoConnect: Bool?
    let autoAcceptSessions: Bool?
    let allowScreenSessions: Bool?
    let allowFileSessions: Bool?
    let showScreenSharingGuideOnLaunch: Bool

    init(_ values: [String: Any] = [:]) {
        isManaged = !values.isEmpty
        managesServer = values["ConnectionString"] != nil
        connectionString = (values["ConnectionString"] as? String)
            .flatMap { ServerPairingLink($0)?.value }
        deviceName = values["DeviceName"].map {
            ($0 as? String).flatMap(DeviceInfo.validatedAgentDeviceName) ?? DeviceInfo.defaultAgentDeviceName
        }
        autoConnect = Self.boolean(values["AutoConnect"])
        autoAcceptSessions = Self.boolean(values["AutoAcceptSessions"])
        allowScreenSessions = Self.boolean(values["AllowScreenSessions"])
        allowFileSessions = Self.boolean(values["AllowFileSessions"])
        showScreenSharingGuideOnLaunch = Self.boolean(values["ShowScreenSharingGuideOnLaunch"]) ?? false
    }

    // Only accept a real true or false, not a number.
    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return nil }
        return number.boolValue
    }
}

// Holds the settings and the connection, and tells the screens what to show.
class AppState: ObservableObject {
    static let shared = AppState()

    // MARK: - Connection State
    @Published var connectionState: ConnectionState = .disconnected
    @Published private(set) var connectionIssue: MeshIssueCode?
    @Published private var isBroadcastAgentConnected = false

    // The extension may be the one that is connected during a share.
    var canDisconnect: Bool { displayedConnectionState != .disconnected }

    var displayedConnectionState: ConnectionState {
        isBroadcastAgentConnected ? .connected : connectionState
    }
    @Published private(set) var serverLink: String? = nil
    @Published private(set) var managedConfiguration = ManagedAppConfiguration()
    var serverDisplayName: String? {
        if managedConfiguration.managesServer { return "Managed by organisation" }
        return serverLink?.components(separatedBy: ",").first?
            .replacingOccurrences(of: "mc://", with: "")
    }
    var canChangeServer: Bool { !managedConfiguration.managesServer && hardCodedServerLink == nil }
    var canEditDeviceName: Bool { managedConfiguration.deviceName == nil }
    @Published var meshAgent: MeshAgent? = nil
    @Published var currentScreen: VisibleScreen = .main
    @Published var isInBackground: Bool = false

    // The MDM setting comes first, then the one saved on this device.

    // MARK: - Settings
    @Published private var localDeviceName = DeviceInfo.customAgentDeviceName
    var deviceName: String? { managedConfiguration.deviceName ?? localDeviceName }
    @Published private var localAutoConnect = true
    @Published private var localAutoConsent = false
    @Published private var localAllowFilesSessions = true
    @Published private var localAllowScreenSessions = true
    var autoConnect: Bool {
        get { managedConfiguration.autoConnect ?? localAutoConnect }
        set { if managedConfiguration.autoConnect == nil { localAutoConnect = newValue } }
    }

    var autoConsent: Bool {
        get { managedConfiguration.autoAcceptSessions ?? localAutoConsent }
        set { if managedConfiguration.autoAcceptSessions == nil { localAutoConsent = newValue } }
    }

    var allowFilesSessions: Bool {
        get { managedConfiguration.allowFileSessions ?? localAllowFilesSessions }
        set { if managedConfiguration.allowFileSessions == nil { localAllowFilesSessions = newValue } }
    }

    var allowScreenSessions: Bool {
        get { managedConfiguration.allowScreenSessions ?? localAllowScreenSessions }
        set { if managedConfiguration.allowScreenSessions == nil { localAllowScreenSessions = newValue } }
    }

    @Published var userDisconnected: Bool = false

    // The folder the user picked for file sessions.
    @Published var userFilesBookmarkData: Data? = nil
    
    var auth2FAUrlString: String? = nil

    // MARK: - Permissions
    @Published var cameraPermissionStatus: AVAuthorizationStatus = .notDetermined
    @Published var screenPermissionStatus: Bool = false

    // MARK: - Server and Operator Details
    @Published var serverTitle: String? = nil
    @Published var serverSubtitle: String? = nil
    @Published var serverImage: UIImage? = nil

    // Names and pictures of operators.
    @Published var userInfoCache: [String: MeshUserInfo] = [:]

    // MARK: - Sessions
    @Published var activeTunnels: [MeshTunnel] = []

    // The screen session that shows the button to start sharing.
    @Published var primaryDesktopTunnelId: UUID? = nil

    // The file request waiting for an answer.
    struct FileSessionApprovalRequest: Identifiable {
        let id = UUID()
        let tunnel: MeshTunnel
        let remoteUser: String?
    }
    @Published var pendingFileSessionApproval: FileSessionApprovalRequest? = nil

    // MARK: - Push and Sign-In Requests
    var pushToken: String? = nil

    var auth2FAUrl: URL? = nil

    // MARK: - Timers
    private var retryTimer: Timer? = nil

    // Checks what the extension is doing.
    private var broadcastMonitorTimer: Timer?

    // MARK: - Startup
    // To build the app for one server, put its pairing link here. Users can't change it after that.
    // Example: "mc://mesh.example.com,SERVER_HASH,DEVICE_GROUP_ID"
    let hardCodedServerLink: String? = nil

    private init() {
        loadSettings()
        managedConfiguration = readManagedConfiguration()
        DeviceInfo.syncManagedDeviceName(managedConfiguration.deviceName)
        loadServerLink()
        reconcileBroadcastConfiguration()
        checkPermissions()
        startBroadcastMonitor()
    }

    func checkPermissions() {
        cameraPermissionStatus = AVCaptureDevice.authorizationStatus(for: .video)
        screenPermissionStatus = RPScreenRecorder.shared().isAvailable
    }

    private func showSettingsAlert(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(
            UIAlertAction(title: "Settings", style: .default) { _ in
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            })

        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
            let rootViewController = windowScene.windows.first?.rootViewController
        {
            rootViewController.present(alert, animated: true)
        }
    }

    // MARK: - Loading and Saving Settings
    func loadSettings() {
        localAutoConnect = UserDefaults.standard.bool(forKey: "autoConnect")
        localAutoConsent = UserDefaults.standard.bool(forKey: "autoConsent")

        // These two are on until the user turns them off.
        if UserDefaults.standard.object(forKey: "allowFilesSessions") == nil {
            localAllowFilesSessions = true
        } else {
            localAllowFilesSessions = UserDefaults.standard.bool(forKey: "allowFilesSessions")
        }

        if UserDefaults.standard.object(forKey: "allowScreenSessions") == nil {
            localAllowScreenSessions = true
        } else {
            localAllowScreenSessions = UserDefaults.standard.bool(forKey: "allowScreenSessions")
        }
        userFilesBookmarkData = UserDefaults.standard.data(forKey: "userFilesBookmarkData")
    }

    func saveSettings() {
        UserDefaults.standard.set(localAutoConnect, forKey: "autoConnect")
        UserDefaults.standard.set(localAutoConsent, forKey: "autoConsent")
        UserDefaults.standard.set(localAllowFilesSessions, forKey: "allowFilesSessions")
        UserDefaults.standard.set(localAllowScreenSessions, forKey: "allowScreenSessions")
        UserDefaults.standard.set(userFilesBookmarkData, forKey: "userFilesBookmarkData")
    }

    // MARK: - Device Name
    @discardableResult
    func saveDeviceName(_ input: String) -> Bool {
        guard canEditDeviceName, let name = DeviceInfo.saveAgentDeviceName(input) else { return false }
        let isFirstName = deviceName == nil
        localDeviceName = name
        if isFirstName && ((autoConnect && !userDisconnected) || auth2FAUrl != nil) {
            connectAgent()
        }
        return true
    }

    // MARK: - Shared Folder
    func setUserFilesFolder(url: URL) -> Bool {
        // iOS forgets the folder after a restart, so save a bookmark to it. It has to be made while we
        // still have access.
        let started = url.startAccessingSecurityScopedResource()
        print("AppState: setUserFilesFolder() scope started=\(started) url=\(url.path)")
        defer { if started { url.stopAccessingSecurityScopedResource() } }

        do {
            let data = try url.bookmarkData(
                options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
            userFilesBookmarkData = data
            saveSettings()
            return true
        } catch {
            print("AppState: Failed to create bookmark: \(error)")
            return false
        }
    }

    func clearUserFilesFolder() {
        userFilesBookmarkData = nil
        UserDefaults.standard.removeObject(forKey: "userFilesBookmarkData")
    }

    func resolveUserFilesFolderURL() -> URL? {
        guard let data = userFilesBookmarkData else { return nil }
        var stale = false
        do {
            let url = try URL(
                resolvingBookmarkData: data, options: [.withoutUI], bookmarkDataIsStale: &stale)
            if stale {
                _ = setUserFilesFolder(url: url)
            }
            return url
        } catch {
            print("AppState: Failed to resolve bookmark: \(error)")
            return nil
        }
    }

    // MARK: - Loading the Server Link
    // Use the managed link first, then the one built into the app, then the one the user saved.
    func loadServerLink() {
        if managedConfiguration.managesServer {
            serverLink = managedConfiguration.connectionString
        } else if let hardCoded = hardCodedServerLink {
            serverLink = hardCoded
        } else {
            serverLink = UserDefaults.standard.string(forKey: "serverLink")
        }
    }

    private func readManagedConfiguration() -> ManagedAppConfiguration {
        ManagedAppConfiguration(UserDefaults.standard.dictionary(forKey: "com.apple.configuration.managed") ?? [:])
    }

    // The extension has its own copy of the pairing. Remove it if it belongs to another server.
    private func reconcileBroadcastConfiguration() {
        guard let defaults = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios")
        else { return }
        let parts = serverLink?.components(separatedBy: ",") ?? []
        let matchesServer = parts.count >= 3
            && parts[0].replacingOccurrences(of: "mc://", with: "") == defaults.string(forKey: "serverHost")
            && (parts[1].removingPercentEncoding ?? parts[1]) == defaults.string(forKey: "serverCertHash")
            && (parts[2].removingPercentEncoding ?? parts[2]) == defaults.string(forKey: "deviceGroupId")
        if !matchesServer {
            for key in ["serverHost", "serverCertHash", "deviceGroupId"] {
                defaults.removeObject(forKey: key)
            }
        }
        if !matchesServer || !allowScreenSessions {
            defaults.removeObject(forKey: "broadcastRelayRequest")
        }
    }

    // MARK: - When Managed Settings Change
    func refreshManagedConfiguration() {
        let updated = readManagedConfiguration()
        guard updated != managedConfiguration else { return }

        let previousLink = serverLink
        let previousAutoConnect = autoConnect
        let nextLink = updated.managesServer ? updated.connectionString
            : (hardCodedServerLink ?? UserDefaults.standard.string(forKey: "serverLink"))
        let serverChanged = previousLink != nextLink

        if serverChanged { resetConnectionForServerChange() }

        DeviceInfo.syncManagedDeviceName(updated.deviceName)
        managedConfiguration = updated
        if serverChanged { serverLink = nextLink }
        reconcileBroadcastConfiguration()
        if !canChangeServer && currentScreen == .scanner { navigateToMain() }

        // End sessions that are no longer allowed.
        let blockedTunnels = activeTunnels.filter {
            ($0.usage == 2 && !allowScreenSessions) ||
            (($0.usage == 5 || $0.usage == 10) && !allowFilesSessions)
        }
        blockedTunnels.forEach { $0.stop() }
        if serverChanged || !allowScreenSessions { checkBroadcastStatus() }

        if !autoConnect {
            stopRetryTimer()
        } else if serverChanged || !previousAutoConnect || meshAgent == nil {
            if !userDisconnected { connectAgent() }
        }
    }

    private func resetConnectionForServerChange() {
        meshAgent?.delegate = nil
        disconnectAgent()
        activeTunnels = []
        pendingFileSessionApproval = nil
        primaryDesktopTunnelId = nil
        serverTitle = nil
        serverSubtitle = nil
        serverImage = nil
        userInfoCache = [:]
        auth2FAUrl = nil
        auth2FAUrlString = nil
        userDisconnected = false
    }

    // MARK: - Changing the Server
    func acceptPairingLink(_ link: ServerPairingLink) {
        refreshManagedConfiguration()
        guard canChangeServer else { return }
        if serverLink != link.value {
            resetConnectionForServerChange()
            saveServerLink(link.value)
            reconcileBroadcastConfiguration()
        }
        navigateToMain()
        connectAgent()
    }

    func saveServerLink(_ link: String?) {
        guard canChangeServer else { return }
        serverLink = link
        UserDefaults.standard.set(link, forKey: "serverLink")
    }

    func clearServerLink() {
        guard canChangeServer else { return }
        disconnectAgent()
        serverLink = nil
        UserDefaults.standard.removeObject(forKey: "serverLink")
    }

    // MARK: - Connecting and Disconnecting
    func connectAgent() {
        guard deviceName != nil, let link = serverLink else { return }
        checkBroadcastStatus()
        guard !isBroadcastAgentConnected else { return }

        if let meshAgent {
            guard displayedConnectionState == .disconnected else { return }
            userDisconnected = false
            meshAgent.start()
            return
        }

        // Forget the last share, so the extension doesn't join an old session.
        if let sharedDefaults = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios") {
            sharedDefaults.removeObject(forKey: "broadcastRelayRequest")
        }

        // The pairing link is mc://server,hash,group
        let components = link.components(separatedBy: ",")
        guard components.count >= 3 else {
            print("Invalid server link format")
            return
        }

        let host = components[0].replacingOccurrences(of: "mc://", with: "")

        // These can contain codes such as %40.
        let certHash = components[1].removingPercentEncoding ?? components[1]
        let groupId = components[2].removingPercentEncoding ?? components[2]

        if connectionState != .reconnecting {
            connectionState = .connecting
        }
        meshAgent = MeshAgent(host: host, certHash: certHash, deviceGroupId: groupId)
        meshAgent?.delegate = self
        meshAgent?.start()
        userDisconnected = false
    }

    func disconnectAgent() {
        connectionIssue = nil
        print("AppState: disconnectAgent() called - userDisconnected: \(userDisconnected)")
        let wasBroadcastAgentConnected = isBroadcastAgentConnected
        meshAgent?.stop(reason: "User disconnected")
        meshAgent = nil
        connectionState = .disconnected
        if wasBroadcastAgentConnected {
            UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios")?
                .removeObject(forKey: "broadcastRelayRequest")
            checkBroadcastStatus()
        }
        userDisconnected = true
        stopRetryTimer()
    }

    func toggleConnection(userInitiated: Bool = true) {
        if canDisconnect {
            disconnectAgent()
        } else if serverLink != nil {
            if userInitiated {
                connectionIssue = nil
                userDisconnected = false
            }
            connectAgent()
        }
    }

    // MARK: - Trying Again After a Lost Connection
    // Tries every 10 seconds.
    func startRetryTimer() {
        guard serverLink != nil else { return }
        if connectionState == .disconnected {
            connectionState = .reconnecting
        }
        guard retryTimer == nil else { return }
        let interval: TimeInterval = 10
        retryTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] timer in
            guard let self = self else { return }
            if self.meshAgent == nil && !self.userDisconnected && self.autoConnect {
                SupportLog.shared.recordConnection(.agent, .retryStarted, endpoint: self.retryEndpoint)
                self.connectAgent()
            }
            if timer.isValid {
                SupportLog.shared.recordConnection(.agent, .retryScheduled,
                    endpoint: self.retryEndpoint, retryAt: timer.fireDate)
            }
        }
        SupportLog.shared.recordConnection(.agent, .retryScheduled,
            endpoint: retryEndpoint, retryAt: retryTimer?.fireDate)
    }

    private var retryEndpoint: URL? {
        guard let serverLink, let pairing = ServerPairingLink(serverLink) else { return nil }
        return URL(string: "wss://\(pairing.server)/agent.ashx")
    }

    func stopRetryTimer() {
        let hadRetryTimer = retryTimer != nil
        retryTimer?.invalidate()
        retryTimer = nil
        if hadRetryTimer {
            SupportLog.shared.recordConnection(.agent, .retryCancelled, endpoint: retryEndpoint)
            if meshAgent == nil && connectionState == .reconnecting {
                connectionState = .disconnected
            }
        }
    }

    // MARK: - Sign-In Requests
    func handle2FAUrl(_ url: URL) {
        auth2FAUrl = url
        if meshAgent == nil && serverLink != nil {
            connectAgent()
        } else {
            currentScreen = .auth
        }
    }
    
    func handle2FAUrlString(_ urlString: String) {
        auth2FAUrlString = urlString
        
        // The screen needs an address to show, but iOS can't always read the real one.
        auth2FAUrl = URL(string: "http://2fa-placeholder")
        
        // Show the request right away.
        currentScreen = .auth
        
        // Connect in the meantime if needed.
        if meshAgent == nil && serverLink != nil {
            connectAgent()
        }
    }

    // MARK: - Operator Details
    func requestUserInfo(userId: String) {
        meshAgent?.requestUserInfo(userId: userId)
    }

    // MARK: - Moving Between Screens
    func navigateToMain() {
        currentScreen = .main
    }

    func navigateToScanner() {
        guard canChangeServer else { return }
        currentScreen = .scanner
    }

    func navigateToSettings() {
        currentScreen = .settings
    }

    func navigateToAuth() {
        currentScreen = .auth
    }

    // MARK: - Checking a Typed Link
    func isValidServerLink(_ link: String) -> Bool {
        guard link.hasPrefix("mc://") else { return false }
        let components = link.components(separatedBy: ",")
        guard components.count >= 3 else { return false }

        let host = components[0].replacingOccurrences(of: "mc://", with: "")
        guard host.count >= 8, host.contains(".") else { return false }
        guard components[1].count >= 3 else { return false }
        guard components[2].count >= 3 else { return false }

        return true
    }

    // MARK: - Following the Extension
    private func startBroadcastMonitor() {
        broadcastMonitorTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) {
            [weak self] _ in
            guard let self = self else { return }
            self.checkBroadcastStatus()
        }
    }

    @Published var isBroadcasting: Bool = false

    // The app isn't open any more, so the extension shouldn't send it console commands.
    func clearBroadcastConsolePresence() {
        UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios")?
            .removeObject(forKey: "broadcastConsoleForeground")
    }

    // Runs console commands that came in through the extension.
    private func processBroadcastConsole(requestID: String, defaults: UserDefaults) {
        guard UIApplication.shared.applicationState == .active else { return }
        defaults.set(
            ["id": requestID, "uptime": ProcessInfo.processInfo.systemUptime],
            forKey: "broadcastConsoleForeground"
        )
        guard let bridge = BroadcastConsoleBridge(requestID: requestID) else { return }
        for (id, command) in bridge.takeCommands() {
            guard command.expiresAt >= ProcessInfo.processInfo.systemUptime,
                defaults.dictionary(forKey: "broadcastRelayRequest")?["id"] as? String == requestID,
                defaults.dictionary(forKey: "broadcastAgentOwner")?["id"] as? String == requestID,
                UIApplication.shared.applicationState == .active
            else { continue }
            bridge.reply(ConsoleHandler.shared.response(to: command.text) ?? "", to: id)
        }
    }

    // Checks if the extension is sharing or connected, so the home screen shows the right thing.
    func checkBroadcastStatus() {
        guard let sharedDefaults = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios")
        else { return }

        let requestID = sharedDefaults.dictionary(forKey: "broadcastRelayRequest")?["id"] as? String
        let state = sharedDefaults.dictionary(forKey: "broadcastRelayState")
        let status = state?["status"] as? String
        let matchesRequest = requestID != nil && requestID == state?["id"] as? String
        let broadcasting = matchesRequest && status == "broadcasting"
        if isBroadcasting != broadcasting {
            isBroadcasting = broadcasting
        }

        let owner = sharedDefaults.dictionary(forKey: "broadcastAgentOwner")
        // No update for 45 seconds means the extension has stopped.
        let updatedAt = owner?["updatedAt"] as? Double ?? 0
        let connected = broadcasting && requestID == owner?["id"] as? String
            && owner?["authenticated"] as? Bool == true
            && Date().timeIntervalSince1970 - updatedAt < 45
        if isBroadcastAgentConnected != connected {
            isBroadcastAgentConnected = connected
        }
        if connected, let requestID {
            processBroadcastConsole(requestID: requestID, defaults: sharedDefaults)
        }

        // Sharing has ended, so close the session here too.
        if matchesRequest, status == "disconnected",
            let tunnel = meshAgent?.tunnels.first(where: { $0.id.uuidString == requestID })
        {
            tunnel.stop()
        }
        meshAgent?.resumeAfterBroadcastIfNeeded()
    }
}

// MARK: - Updates From the Agent
extension AppState: MeshAgentDelegate {
    func meshAgent(_ agent: MeshAgent, didReportConnectionIssue issue: MeshIssueCode) {
        DispatchQueue.main.async {
            guard self.meshAgent === agent, !self.userDisconnected else { return }
            self.connectionIssue = issue
        }
    }

    func meshAgentDidChangeState(_ state: ConnectionState) {
        DispatchQueue.main.async {
            if self.connectionState != .reconnecting || (state != .connecting && state != .authenticating) {
                self.connectionState = state
            }

            if state == .connected { self.connectionIssue = nil }

            // Try again if the connection was lost, unless the user disconnected.
            if state == .connected || self.userDisconnected || !self.autoConnect {
                self.stopRetryTimer()
            } else if self.meshAgent == nil && !self.userDisconnected && self.autoConnect {
                self.startRetryTimer()
            }
        }
    }

    func meshAgentDidDisconnect() {
        DispatchQueue.main.async {
            self.meshAgent = nil
            self.connectionState = .disconnected
            self.pendingFileSessionApproval = nil

            if !self.userDisconnected && self.autoConnect {
                self.startRetryTimer()
            }

            ScreenCaptureManager.shared.stopPlaceholderTimer()
        }
    }

    func meshAgentDidReceiveServerInfo(title: String?, subtitle: String?, image: UIImage?) {
        DispatchQueue.main.async {
            self.serverTitle = title
            self.serverSubtitle = subtitle
            self.serverImage = image
        }
    }

    func meshAgentDidReceiveUserInfo(_ userInfo: MeshUserInfo) {
        DispatchQueue.main.async {
            self.userInfoCache[userInfo.userId] = userInfo
        }
    }

    // MARK: - File Requests
    // Show the next request that is waiting.
    func refreshFileSessionApproval() {
        if pendingFileSessionApproval?.tunnel.awaitingFileApproval == true { return }
        pendingFileSessionApproval = activeTunnels.first(where: \.awaitingFileApproval).map {
            FileSessionApprovalRequest(tunnel: $0, remoteUser: $0.username ?? $0.userId ?? "Remote User")
        }
    }

    // MARK: - Sessions on the Home Screen
    // MeshCentral can open several connections for one files session. Show them as one.
    var displayedTunnels: [MeshTunnel] {
        let browsing = activeTunnels.filter { $0.usage == 5 }
        return activeTunnels.filter { tunnel in
            if tunnel.usage == 10 {
                return !browsing.contains { isFileTransfer(tunnel, attachedTo: $0) }
            }
            if tunnel.usage == 5 {
                let primary = browsing.first { $0.sharesFileSession(with: tunnel) }
                return primary == nil || primary?.id == tunnel.id
            }
            return true
        }
    }

    // Also stops the downloads that belong to it.
    func stopDisplayedTunnel(_ tunnel: MeshTunnel) {
        if tunnel.usage == 5 {
            for related in activeTunnels where related.id != tunnel.id
                && (related.sharesFileSession(with: tunnel) || isFileTransfer(related, attachedTo: tunnel))
            {
                related.stop()
            }
        }
        tunnel.stop()
    }

    private func isFileTransfer(_ transfer: MeshTunnel, attachedTo browser: MeshTunnel) -> Bool {
        guard transfer.usage == 10, browser.usage == 5, let user = transfer.userId, !user.isEmpty
        else { return false }
        guard !transfer.awaitingFileApproval, browser.userId == user else { return false }
        if let sessionID = transfer.sessionId, !sessionID.isEmpty {
            return browser.sessionId == sessionID
        }
        return activeTunnels.filter { $0.usage == 5 && $0.userId == user }.count == 1
    }

    // MARK: - Sessions Starting and Ending
    func meshAgentDidCreateTunnel(_ tunnel: MeshTunnel) {
        DispatchQueue.main.async {
            self.activeTunnels.append(tunnel)
            self.refreshFileSessionApproval()
            // The first screen session gets the button to start sharing.
            if tunnel.usage == 2, self.primaryDesktopTunnelId == nil {
                self.primaryDesktopTunnelId = tunnel.id
            }
            self.ensureBroadcastAlignedWithViewers()
        }
    }

    func meshAgentDidRemoveTunnel(_ tunnel: MeshTunnel) {
        DispatchQueue.main.async {
            let wasRemoved = self.activeTunnels.contains { $0.id == tunnel.id }
            self.activeTunnels.removeAll { $0.id == tunnel.id }
            
            if wasRemoved {
                print("AppState: Removed tunnel from active list (usage: \(tunnel.usage), remaining: \(self.activeTunnels.count))")
            } else {
                print("AppState: ⚠️ Attempted to remove tunnel not in active list (usage: \(tunnel.usage))")
            }

            // Show the next request, if there is one.
            self.refreshFileSessionApproval()

            // Give the button to the next screen session.
            if self.primaryDesktopTunnelId == tunnel.id {
                self.primaryDesktopTunnelId = self.activeTunnels.first(where: { $0.usage == 2 })?.id
            }
            self.ensureBroadcastAlignedWithViewers()
        }
    }

    // TODO: this does nothing now, because the extension decides when to stop. It can go.
    private func ensureBroadcastAlignedWithViewers() {
    }
}

// MARK: - Operator
struct MeshUserInfo: Identifiable {
    let id = UUID()
    let userId: String
    let realName: String?
    let image: UIImage?
}
