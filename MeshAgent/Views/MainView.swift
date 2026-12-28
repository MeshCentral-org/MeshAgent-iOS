import AVFoundation
import DeviceKit
import ReplayKit
import SwiftUI

// The home screen. Shows the connection, this device and any sessions.
struct MainView: View {
    @EnvironmentObject var appState: AppState

    @ObservedObject private var screenCapture = ScreenCaptureManager.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isSharing: Bool {
        appState.isBroadcasting || screenCapture.isCaptureActiveUI
    }

    var body: some View {
        let tunnels = appState.displayedTunnels
        let desktopTunnels = tunnels.filter { $0.usage == 2 }
        let prioritisesSessions = !tunnels.isEmpty || isSharing

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                connectionCard(compact: prioritisesSessions)

                if tunnels.isEmpty {
                    deviceCard
                } else {
                    sessionList(
                        desktopTunnels + tunnels.filter { $0.usage != 2 },
                        primaryDesktopID: desktopTunnels.first {
                            $0.id == appState.primaryDesktopTunnelId
                        }?.id ?? desktopTunnels.first?.id
                    )
                }
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            connectionActions
                .frame(maxWidth: 560)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(.regularMaterial)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Mesh Agent")
        .navigationBarTitleDisplayMode(prioritisesSessions ? .inline : .large)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    appState.navigateToSettings()
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }
        }
    }

    // MARK: - Connection Text and Color
    private var connectionStatus: String {
        switch appState.displayedConnectionState {
        case .disconnected: return "Disconnected"
        case .connecting: return "Connecting…"
        case .reconnecting: return "Reconnecting…"
        case .authenticating: return "Authenticating…"
        case .connected: return "Connected"
        }
    }

    private var connectionDetail: String? {
        switch appState.displayedConnectionState {
        case .disconnected:
            if appState.serverLink != nil { return nil }
            return appState.canChangeServer ? "Pair with a MeshCentral server to connect." : "Managed server configuration needed."
        case .connecting: return "Establishing a server connection."
        case .reconnecting: return "Trying to restore the connection."
        case .authenticating: return "Verifying the MeshCentral server."
        case .connected: return "Waiting for a support request."
        }
    }

    private var isConnectionInProgress: Bool {
        switch appState.displayedConnectionState {
        case .connecting, .authenticating, .reconnecting: return true
        case .disconnected, .connected: return false
        }
    }

    private var connectionColor: Color {
        switch appState.displayedConnectionState {
        case .disconnected: return .red
        case .connecting, .authenticating, .reconnecting: return .blue
        case .connected: return .green
        }
    }

    // MARK: - Connection and Device Cards
    private func connectionCard(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 20) {
            if compact {
                HStack(spacing: 12) {
                    connectionIcon(size: 44)
                    Text(connectionStatus)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    connectionIndicator
                }
            } else {
                HStack {
                    Text("Connection status")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Spacer()
                    connectionIndicator
                }

                VStack(spacing: 12) {
                    connectionIcon(size: 88)
                    Text(connectionStatus)
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    if let connectionDetail {
                        Text(connectionDetail)
                            .foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }

            if let issue = appState.connectionIssue, appState.displayedConnectionState != .connected {
                connectionIssueBanner(issue)
            }

            if let server = appState.serverDisplayName {
                Divider()
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(appState.serverTitle ?? "Server")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if !compact, let subtitle = appState.serverSubtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(server)
                            .font(.subheadline.weight(.semibold))
                            .textSelection(.enabled)
                    }
                } icon: {
                    Image(systemName: "server.rack")
                        .foregroundStyle(Color.blue)
                }
            }
        }
        .padding(compact ? 14 : 18)
        .meshCard()
    }

    private func connectionIcon(size: CGFloat) -> some View {
        ZStack {
            Circle().fill(connectionColor.opacity(0.10))
            Circle()
                .strokeBorder(connectionColor.opacity(0.25), lineWidth: 1)
                .padding(5)

            if let serverImage = appState.serverImage {
                Image(uiImage: serverImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.65, height: size * 0.65)
            } else {
                Image(systemName: "globe")
                    .font(.system(size: size * 0.55, weight: .medium))
                    .foregroundStyle(connectionColor)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var connectionIndicator: some View {
        Group {
            if isConnectionInProgress {
                ProgressView()
                    .controlSize(.small)
                    .tint(connectionColor)
            } else {
                Circle()
                    .fill(connectionColor)
                    .frame(width: 9, height: 9)
            }
        }
        .accessibilityHidden(true)
    }

    private var deviceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Device information")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(appState.deviceName ?? DeviceInfo.defaultAgentDeviceName)
                            .font(.headline)
                        Text(Device.current.description)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Divider()
                deviceDetail("Hardware identifier", value: DeviceInfo.getDeviceModelName() ?? "Unknown")
                Divider()
                deviceDetail("Operating system", value: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
            }
            .padding(16)
            .meshCard()
        }
    }

    private func deviceDetail(_ title: String, value: String) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).foregroundStyle(.secondary)
                    Text(value)
                }
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    Text(value).multilineTextAlignment(.trailing)
                }
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Sessions
    private func sessionList(_ tunnels: [MeshTunnel], primaryDesktopID: UUID?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sessions")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            ForEach(tunnels) { tunnel in
                TunnelRow(tunnel: tunnel, isPrimaryDesktop: tunnel.id == primaryDesktopID)
            }
        }
    }

    private var connectionActions: some View {
        VStack(spacing: 8) {
            if appState.serverLink == nil && appState.canChangeServer {
                Button(action: handleScanQRCode) {
                    actionLabel("Scan QR Code", icon: "qrcode.viewfinder")
                        .foregroundStyle(.white)
                        .background(Color.blue, in: RoundedRectangle(cornerRadius: 16))
                }
                Button(action: showManualEntry) {
                    actionLabel("Manual Entry", icon: "keyboard")
                        .foregroundStyle(Color.accentColor)
                }
            } else {
                Button {
                    appState.toggleConnection(userInitiated: true)
                } label: {
                    if isConnectionInProgress {
                        actionLabel("Cancel", icon: "xmark")
                            .foregroundStyle(.primary)
                            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 16))
                    } else if appState.canDisconnect {
                        actionLabel("Disconnect", icon: "stop")
                            .foregroundStyle(isSharing ? Color.red : Color.white)
                            .background(
                                isSharing ? Color.red.opacity(0.12) : Color.red,
                                in: RoundedRectangle(cornerRadius: 16)
                            )
                    } else {
                        actionLabel("Connect", icon: "power")
                            .foregroundStyle(.white)
                            .background(Color.blue, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                .disabled(appState.serverLink == nil)
                .opacity(appState.serverLink == nil ? 0.5 : 1)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Buttons and Errors
    private func actionLabel(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.headline)
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 52)
            .contentShape(Rectangle())
    }

    private func connectionIssueBanner(_ issue: MeshIssueCode) -> some View {
        Label {
            Text(issue.message)
                .font(.subheadline.bold())
                .foregroundStyle(.primary)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color(uiColor: .systemRed))
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color(uiColor: .systemRed).opacity(0.7))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Pairing
    private func handleScanQRCode() {
        let authStatus = appState.cameraPermissionStatus
        
        switch authStatus {
        case .authorized:
            appState.navigateToScanner()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    appState.checkPermissions()
                    if granted {
                        appState.navigateToScanner()
                    }
                }
            }
        case .denied, .restricted:
            NotificationManager.shared.showAlert(
                title: "Camera Access Required",
                message: "Please enable camera access in Settings to scan QR codes."
            )
        @unknown default:
            break
        }
    }

    // Enter the pairing link by hand.
    private func showManualEntry() {
        let alert = UIAlertController(
            title: "Server Pairing Link", message: "Enter the server pairing link",
            preferredStyle: .alert)

        alert.addTextField { textField in
            textField.placeholder = "mc://server.com,hash,groupId"
            textField.autocapitalizationType = .none
            textField.autocorrectionType = .no
        }

        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(
            UIAlertAction(title: "OK", style: .default) { _ in
                if let text = alert.textFields?.first?.text, !text.isEmpty {
                    if appState.isValidServerLink(text) {
                        appState.saveServerLink(text)
                        appState.connectAgent()
                    } else {
                        NotificationManager.shared.showAlert(
                            title: "Invalid Link", message: "The server pairing link is invalid")
                    }
                }
            })

        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
            let rootViewController = windowScene.windows.first?.rootViewController
        {
            rootViewController.present(alert, animated: true)
        }
    }

}

// MARK: - Card Style
private extension View {
    func meshCard() -> some View {
        background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
            .overlay {
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(Color(uiColor: .separator).opacity(0.45))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

// MARK: - One Session
// Swipe left to disconnect. Swipe right on a screen session to give it the sharing button.
struct TunnelRow: View {
    let tunnel: MeshTunnel
    let isPrimaryDesktop: Bool
    @ObservedObject private var screenCapture = ScreenCaptureManager.shared
    @EnvironmentObject private var appState: AppState

    @State private var revealedEdge: HorizontalEdge?

    var body: some View {
        VStack(spacing: 4) {
            swipeableSession

            if isPrimaryDesktop && isPendingDesktop {
                ScreenSharingHelp(viewerName: tunnel.username)
            }
        }
    }

    private var swipeableSession: some View {
        ZStack(alignment: revealedEdge == .leading ? .leading : .trailing) {
            if let revealedEdge {
                Group {
                    if revealedEdge == .leading {
                        makePrimaryButton
                    } else {
                        disconnectButton
                    }
                }
                .labelStyle(SessionSwipeLabelStyle(color: revealedEdge == .leading ? .blue : .red))
                .buttonStyle(.plain)
                .frame(width: swipeActionWidth)
            }

            sessionCard
                .offset(x: cardOffset)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 24)
                        .onEnded { drag in
                            let horizontal = drag.translation.width
                            guard abs(horizontal) > abs(drag.translation.height) else { return }

                            withAnimation(.easeInOut(duration: 0.2)) {
                                if horizontal < -44 {
                                    revealedEdge = revealedEdge == .leading ? nil : .trailing
                                } else if horizontal > 44 {
                                    revealedEdge = revealedEdge == .trailing || tunnel.usage != 2
                                        ? nil : .leading
                                }
                            }
                        }
                )
        }
        .clipped()
        .contextMenu {
            if tunnel.usage == 2 {
                makePrimaryButton
            }
            disconnectButton
        }
    }

    private let swipeActionWidth: CGFloat = 96

    // MARK: - Swipe Buttons
    private var cardOffset: CGFloat {
        switch revealedEdge {
        case .leading: return swipeActionWidth
        case .trailing: return -swipeActionWidth
        case nil: return 0
        }
    }

    private var makePrimaryButton: some View {
        Button {
            appState.primaryDesktopTunnelId = tunnel.id
            revealedEdge = nil
        } label: {
            Label("Make Primary", systemImage: "pin.fill")
        }
    }

    private var disconnectButton: some View {
        Button(role: .destructive) {
            if isPendingDesktop {
                tunnel.rejectPendingDesktopSession()
            } else {
                appState.stopDisplayedTunnel(tunnel)
            }
        } label: {
            Label(disconnectTitle, systemImage: "xmark.circle.fill")
        }
    }

    // MARK: - Session Card
    private var isSharing: Bool {
        screenCapture.isCaptureActiveUI || appState.isBroadcasting
    }

    private var isPendingDesktop: Bool {
        tunnel.usage == 2 && !isSharing
    }

    private var isPendingFile: Bool {
        appState.pendingFileSessionApproval?.tunnel.id == tunnel.id
    }

    private var disconnectTitle: String {
        isPendingFile || isPendingDesktop ? "Reject" : "Disconnect"
    }

    private var sessionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: tunnelIcon)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.blue)
                    .frame(width: 44, height: 44)
                    .background(Color.blue.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(tunnelType)
                        .font(.headline)
                    if let username = tunnel.username {
                        Text(username)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                Circle()
                    .fill(isPendingDesktop || isPendingFile ? Color.blue : Color.green)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
            }

            if tunnel.usage == 2 {
                if isSharing {
                    if isPrimaryDesktop {
                        sessionStatus("Screen sharing active", icon: "rectangle.on.rectangle", color: .red)
                        BroadcastPickerView(title: "Stop Screen Sharing", labelColor: .systemRed)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(Color.red.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
                    } else {
                        sessionStatus("Viewing your screen", icon: "eye", color: .green)
                    }
                } else {
                    sessionStatus("Waiting to start screen sharing", icon: "clock", color: .secondary)
                    if isPrimaryDesktop {
                        BroadcastPickerView(title: "Start Screen Sharing")
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(Color.blue, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            } else if isPendingFile {
                sessionStatus("Waiting for approval", icon: "clock", color: .secondary)
            } else {
                sessionStatus("Active", icon: "checkmark.circle", color: .secondary)
            }
        }
        .padding(14)
        .meshCard()
    }

    private func sessionStatus(_ title: String, icon: String, color: Color) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline)
            .foregroundStyle(color)
    }

    private var tunnelType: String {
        switch tunnel.usage {
        case 1:
            return "Terminal Session"
        case 2:
            return "Desktop Session"
        case 5:
            return "Files Session"
        case 10:
            return "File Transfer"
        default:
            return "Unknown Session"
        }
    }

    private var tunnelIcon: String {
        switch tunnel.usage {
        case 1:
            return "terminal"
        case 2:
            return "display"
        case 5, 10:
            return "folder"
        default:
            return "link"
        }
    }
}

// MARK: - Screen Sharing Guide
private struct ScreenSharingHelp: View {
    let viewerName: String?

    @State private var showsTutorial = false

    var body: some View {
        VStack(spacing: 4) {
            Button {
                showsTutorial.toggle()
            } label: {
                Label(
                    "How to share your screen",
                    systemImage: showsTutorial ? "chevron.up" : "chevron.down"
                )
                .font(.subheadline)
                .frame(minHeight: 44)
            }

            if showsTutorial {
                ScreenSharingTutorial(viewerName: viewerName) {
                    showsTutorial = false
                }
            }
        }
    }
}

// The guide on its own, opened from Settings or when the app starts.
struct ScreenSharingLaunchGuide: View {
    let onClose: () -> Void

    var body: some View {
        ScrollView {
            ScreenSharingTutorial(viewerName: nil, isLaunchGuide: true, onClose: onClose)
                .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .accessibilityAddTraits(.isModal)
    }
}

// The steps themselves.
private struct ScreenSharingTutorial: View {
    let viewerName: String?
    var isLaunchGuide = false
    let onClose: () -> Void

    @Environment(\.layoutDirection) private var layoutDirection
    @State private var step = Step.intro

    private enum Step: Int, CaseIterable {
        case intro, selectAgent, startBroadcast

        var title: String {
            switch self {
            case .intro: return "Share your screen"
            case .selectAgent: return "Select Mesh Agent"
            case .startBroadcast: return "Start the broadcast"
            }
        }

        var detail: String {
            switch self {
            case .intro: return "The remote viewer can see your iPhone’s display in real time."
            case .selectAgent: return "Open Start Screen Sharing. In the iOS picker, select Mesh Agent if it isn’t already selected."
            case .startBroadcast: return "Tap Start Broadcast in the iOS picker and wait for the countdown to finish."
            }
        }

        var buttonTitle: String {
            switch self {
            case .intro: return "Continue"
            case .selectAgent: return "Next"
            case .startBroadcast: return "Got It"
            }
        }
    }

    // MARK: - Guide Page
    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Text("Step \(step.rawValue + 1) of \(Step.allCases.count)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark.circle")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel("Close tutorial")
            }

            if step == .intro {
                Image(systemName: "rectangle.inset.filled.and.person.filled")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(Color.blue)
                    .frame(width: 76, height: 76)
                    .background(Color.blue.opacity(0.15), in: RoundedRectangle(cornerRadius: 22))
                    .accessibilityHidden(true)
            }

            Text(step.title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text(isLaunchGuide && step == .intro
                 ? "When your IT team requests a screen share, tap Start Screen Sharing on the desktop session."
                 : step.detail)
                .foregroundStyle(.secondary)

            if step == .intro {
                sharingDetails
            } else {
                pickerIllustration
            }

            HStack(spacing: 8) {
                ForEach(Step.allCases, id: \.self) { page in
                    Capsule()
                        .fill(page == step ? Color.blue : Color.secondary.opacity(0.35))
                        .frame(width: page == step ? 22 : 7, height: 7)
                }
            }
            .accessibilityHidden(true)

            Button {
                if let next = Step(rawValue: step.rawValue + 1) {
                    step = next
                } else {
                    onClose()
                }
            } label: {
                HStack(spacing: 10) {
                    Text(isLaunchGuide && step == .startBroadcast ? "Done" : step.buttonTitle)
                        .font(.headline)
                    if step != .startBroadcast {
                        Image(systemName: "arrow.right")
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 54)
                .padding(.horizontal, 12)
                .foregroundStyle(.white)
                .background(Color.blue, in: RoundedRectangle(cornerRadius: 16))
            }
            .buttonStyle(.plain)

            if step != .intro {
                Button("Back") {
                    if let previous = Step(rawValue: step.rawValue - 1) {
                        step = previous
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 480)
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { drag in
                    let horizontal = drag.translation.width
                    let vertical = drag.translation.height
                    guard abs(horizontal) >= 44, abs(horizontal) > 1.5 * abs(vertical) else {
                        return
                    }

                    let forward = layoutDirection == .leftToRight ? horizontal < 0 : horizontal > 0
                    let offset = forward ? 1 : -1
                    if let destination = Step(rawValue: step.rawValue + offset) {
                        step = destination
                    }
                }
        )
    }

    // MARK: - Guide Pictures
    private var sharingDetails: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label {
                if let viewerName, !viewerName.isEmpty {
                    Text("Your screen will be visible to \(viewerName).")
                } else {
                    Text("Your screen will be visible to the remote viewer.")
                }
            } icon: {
                Image(systemName: "eye").foregroundStyle(Color.blue)
            }
            Divider()
            Label {
                Text("You can stop sharing at any time.")
            } icon: {
                Image(systemName: "hand.raised").foregroundStyle(Color.blue)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private var pickerIllustration: some View {
        VStack(spacing: 10) {
            VStack(spacing: 12) {
                Text("Picker preview")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Image(systemName: "record.circle")
                    .font(.title2)
                Text("Screen Broadcast").font(.headline)
                HStack(spacing: 10) {
                    Image(systemName: "globe").foregroundStyle(Color.blue)
                    Text("Mesh Agent").font(.headline)
                    Spacer()
                    Image(systemName: "checkmark.circle").foregroundStyle(Color.blue)
                }
                .padding(12)
                .background {
                    if step == .selectAgent {
                        pickerHighlight
                    }
                }
                Text("Start Broadcast")
                    .fontWeight(step == .startBroadcast ? .semibold : .regular)
                    .frame(maxWidth: .infinity)
                    .padding(12)
                    .background {
                        if step == .startBroadcast {
                            pickerHighlight
                        }
                    }
            }
            .padding(16)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))

            Label(
                step == .selectAgent ? "Make sure Mesh Agent is selected" : "Start Broadcast begins sharing",
                systemImage: "arrow.up"
            )
            .font(.subheadline)
            .foregroundStyle(Color.blue)
        }
        .accessibilityHidden(true)
    }

    private var pickerHighlight: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(Color.blue.opacity(0.15))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.blue, lineWidth: 2)
            }
    }
}

// MARK: - Swipe Button Style
private struct SessionSwipeLabelStyle: LabelStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 4) {
            configuration.icon
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 78, height: 44)
                .background(color, in: Capsule())

            configuration.title
                .font(.footnote)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }
}

// MARK: - Preview
struct MainView_Previews: PreviewProvider {
    static var previews: some View {
        MainView()
            .environmentObject(AppState.shared)
    }
}

// MARK: - Start and Stop Sharing Button
// iOS only lets its own button start sharing, so we put our text on top of it.
struct BroadcastPickerView: UIViewRepresentable {
    let title: String
    var labelColor: UIColor = .white

    private static let labelTag = 987654
    private static let buttonTag = 987655

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear

        let picker = RPSystemBroadcastPickerView(frame: .zero)
        picker.translatesAutoresizingMaskIntoConstraints = false
        picker.preferredExtension = "com.thedevryan.meshagent.ios.BroadcastExtension"
        picker.showsMicrophoneButton = false
        container.addSubview(picker)

        NSLayoutConstraint.activate([
            picker.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            picker.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            picker.topAnchor.constraint(equalTo: container.topAnchor),
            picker.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        // Our own text, so it stays in the middle. iOS adds its own space inside its button.
        let label = UILabel()
        label.tag = Self.labelTag
        label.text = title
        label.textColor = labelColor
        label.font = UIFontMetrics(forTextStyle: .headline)
            .scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        label.isAccessibilityElement = false
        label.textAlignment = .center
        label.numberOfLines = 1
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        label.lineBreakMode = .byClipping
        label.isUserInteractionEnabled = false  // Let taps go through to the button.
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])

        // Make iOS's button as big as ours, so a tap anywhere on it works.
        for view in picker.subviews {
            if let button = view as? UIButton {
                button.tag = Self.buttonTag
                button.accessibilityLabel = title
                button.setImage(nil, for: .normal)
                button.setTitle(nil, for: .normal)
                button.backgroundColor = .clear
                button.contentHorizontalAlignment = .fill
                button.contentVerticalAlignment = .fill
                button.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    button.leadingAnchor.constraint(equalTo: picker.leadingAnchor),
                    button.trailingAnchor.constraint(equalTo: picker.trailingAnchor),
                    button.topAnchor.constraint(equalTo: picker.topAnchor),
                    button.bottomAnchor.constraint(equalTo: picker.bottomAnchor),
                ])
            }
        }

        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        // The text changes between start and stop.
        if let label = uiView.viewWithTag(Self.labelTag) as? UILabel {
            label.text = title
            label.textColor = labelColor
        }
        uiView.viewWithTag(Self.buttonTag)?.accessibilityLabel = title
    }
}
