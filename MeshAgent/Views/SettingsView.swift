import DeviceKit
import LocalAuthentication
import Network
import dnssd
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// The Settings screen.
struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) var dismiss
    @Environment(\.openURL) private var openURL
    @State private var checksForUpdates = false
    @State private var availableUpdate: AppStoreUpdate?
    @State private var updateStatus: String?
    @State private var showingFolderPicker: Bool = false
    @State private var showingWebView: Bool = false
    @State private var showingAbout: Bool = false
    @State private var showingScreenSharingGuide = false
    @State private var deviceCapabilities: [String: Bool]?
    @State private var storageSummary: StorageSummary?
    @State private var didLoadStorage = false
    let onEditDeviceName: () -> Void

    // MARK: - Support Log and Network Check
    @State private var showsSupportLogs = false
    @State private var supportSnapshot: SupportLog.Snapshot?
    @State private var confirmsLogExport = false
    @State private var supportExport: SupportLogShare?
    @State private var supportLogMessage: String?
    @State private var localNetworkCheck: NWBrowser?
    @State private var localNetworkStatus: LocalNetworkStatus?

    private enum LocalNetworkStatus: String {
        case checking = "Checking Local Network access…"
        case allowed = "Local Network access is available."
        case denied = "iOS is blocking Local Network access. Tap Allow if prompted, or turn on Local Network in Settings."
        case unavailable = "Couldn’t confirm Local Network access. Connect to Wi-Fi and try again."
    }

    private struct StorageSummary: Sendable {
        let total: Int64
        let free: Int64
        let used: Int64
    }

    // MARK: - Settings
    var body: some View {
        Form {
            Section(header: Text("Connection")) {
                NavigationLink(destination: ServerConfigurationView()) {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Server Configuration")
                            Text(appState.serverDisplayName ?? "No server configured")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "server.rack")
                    }
                }

                Toggle("Auto Connect", isOn: Binding(
                    get: { appState.autoConnect },
                    set: { newValue in
                        guard appState.managedConfiguration.autoConnect == nil else { return }
                        appState.autoConnect = newValue
                        appState.saveSettings()
                        if newValue && appState.meshAgent == nil && appState.serverLink != nil {
                            appState.connectAgent()
                        } else if !newValue {
                            appState.stopRetryTimer()
                        }
                    }))
                    .disabled(appState.managedConfiguration.autoConnect != nil)

                Text("Auto Connect: Automatically connect to the server when the app starts")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("Session Access")) {
                Toggle("Auto-Accept Sessions", isOn: $appState.autoConsent)
                    .disabled(appState.managedConfiguration.autoAcceptSessions != nil)
                    .onValueChange(of: appState.autoConsent) { _ in
                        appState.saveSettings()
                    }
                Toggle("Allow Screen Sharing Sessions", isOn: $appState.allowScreenSessions)
                    .disabled(appState.managedConfiguration.allowScreenSessions != nil)
                    .onValueChange(of: appState.allowScreenSessions) { _ in
                        appState.saveSettings()
                    }
                Toggle("Allow File Sessions", isOn: $appState.allowFilesSessions)
                    .disabled(appState.managedConfiguration.allowFileSessions != nil)
                    .onValueChange(of: appState.allowFilesSessions) { _ in
                        appState.saveSettings()
                    }

                Text(
                    "Disable 'Auto-Accept' to manually approve each file or desktop session request."
                )
                .font(.caption)
                .foregroundColor(.secondary)
            }

            Section(header: Text("Screen Sharing")) {
                Button {
                    showingScreenSharingGuide = true
                } label: {
                    Label("View Screen Sharing Guide", systemImage: "rectangle.on.rectangle")
                }

                if appState.managedConfiguration.showScreenSharingGuideOnLaunch {
                    InfoRow(label: "Show Guide on Launch", value: "Managed by organisation")
                }
            }

            Section(header: Text("File Access")) {
                if let url = appState.resolveUserFilesFolderURL() {
                    InfoRow(label: "User Files Folder", value: url.lastPathComponent)
                    Button(role: .destructive) {
                        appState.clearUserFilesFolder()
                    } label: {
                        Text("Clear Selected Folder")
                    }
                } else {
                    Text(
                        "Grant access to a specific folder to allow users to send and receive files."
                    )
                    .font(.caption)
                    .foregroundColor(.secondary)
                    Button {
                        showingFolderPicker = true
                    } label: {
                        Text("Choose Folder…")
                    }
                }
            }

            Section(header: Text("Device Information")) {
                if appState.canEditDeviceName {
                    Button(action: onEditDeviceName) {
                        VStack(alignment: .leading, spacing: 4) {
                            InfoRow(
                                label: "Device Name",
                                value: appState.deviceName ?? DeviceInfo.defaultAgentDeviceName)
                            Text("Tap to Edit")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the device name editor")
                } else {
                    InfoRow(label: "Device Name", value: appState.deviceName ?? DeviceInfo.defaultAgentDeviceName)
                }
                InfoRow(label: "Model", value: Device.current.description)
                InfoRow(
                    label: "Hardware Identifier", value: DeviceInfo.getDeviceModelName() ?? "Unknown")
                InfoRow(
                    label: "System",
                    value: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
                InfoRow(
                    label: "Total RAM",
                    value: ByteCountFormatter.string(
                        fromByteCount: Int64(ProcessInfo.processInfo.physicalMemory),
                        countStyle: .memory))
                InfoRow(label: "Battery", value: batteryDescription)

                if let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"]
                    as? String
                {
                    InfoRow(label: "App Version", value: appVersion)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 5) { showsSupportLogs = true }
                }
            }

            if showsSupportLogs {
                Section(header: Text("Support Logs")) {
                    Button("Export Recent Logs") { prepareSupportLogs() }
                    Button("Check Local Network Permission") { checkLocalNetworkPermission() }
                        .disabled(localNetworkStatus == .checking)
                    if let localNetworkStatus {
                        Text(localNetworkStatus.rawValue)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    if localNetworkStatus == .denied || localNetworkStatus == .unavailable {
                        Button("Open Mesh Agent Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        }
                    }
                    if let supportLogMessage {
                        Text(supportLogMessage)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
            }

            Section("Device Features") {
                if let deviceCapabilities {
                    CapabilityRow(label: "Camera", isAvailable: deviceCapabilities["hasCamera"] ?? false)
                    CapabilityRow(label: "Flash", isAvailable: deviceCapabilities["hasFlash"] ?? false)
                    CapabilityRow(label: "Phone Calls", isAvailable: deviceCapabilities["hasTelephony"] ?? false)
                    CapabilityRow(label: "Biometrics", isAvailable: deviceCapabilities["hasBiometrics"] ?? false)
                } else {
                    ProgressView("Checking device features")
                        .task {
                            await Task.yield()
                            guard !Task.isCancelled else { return }
                            deviceCapabilities = DeviceInfo.getDeviceCapabilities()
                        }
                }
            }

            Section("Storage") {
                if let storageSummary {
                    InfoRow(label: "Total Space", value: formatBytes(storageSummary.total))
                    InfoRow(label: "Available Space", value: formatBytes(storageSummary.free))
                    InfoRow(label: "Approx. Used Space", value: formatBytes(storageSummary.used))
                } else if didLoadStorage {
                    Text("Storage information unavailable")
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView("Checking storage")
                        .task {
                            let summary = await Task.detached(priority: .utility) { () -> StorageSummary? in
                                guard let info = DeviceInfo.getStorageInfo().first,
                                    let total = info["Size"] as? Int64,
                                    let free = info["FreeSpace"] as? Int64,
                                    let used = info["UsedSpace"] as? Int64
                                else { return nil }
                                return StorageSummary(total: total, free: free, used: used)
                            }.value
                            guard !Task.isCancelled else { return }
                            storageSummary = summary
                            didLoadStorage = true
                        }
                }
            }

            Section(header: Text("About")) {
                Button(action: {
                    showingWebView = true
                }) {
                    HStack {
                        Text("MeshCentral Website")
                        Spacer()
                        Image(systemName: "arrow.up.right.square")
                            .foregroundColor(.secondary)
                    }
                }

                Button(action: {
                    showingAbout = true
                }) {
                    Text("About Mesh Agent")
                }

                if appState.managedConfiguration.isManaged {
                    InfoRow(label: "App Updates", value: "Managed by organisation")
                } else {
                    Button {
                        updateStatus = nil
                        checksForUpdates = true
                    } label: {
                        if checksForUpdates {
                            ProgressView("Checking for updates")
                        } else {
                            Label("Check for Updates", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(checksForUpdates)

                    if let updateStatus {
                        Text(updateStatus)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }

        }
        .task(id: checksForUpdates) {
            guard checksForUpdates else { return }
            defer { checksForUpdates = false }
            appState.refreshManagedConfiguration()
            guard !appState.managedConfiguration.isManaged else { return }

            do {
                let update = try await AppStoreUpdate.check()
                guard !Task.isCancelled, !appState.managedConfiguration.isManaged else { return }
                if let update {
                    availableUpdate = update
                } else {
                    updateStatus = "No compatible update found."
                }
            } catch {
                guard !Task.isCancelled else { return }
                updateStatus = "Couldn’t check for updates. Try again later."
            }
        }
        .alert("Update Available", isPresented: Binding(
            get: { !appState.managedConfiguration.isManaged && availableUpdate != nil },
            set: { if !$0 { availableUpdate = nil } }
        ), presenting: availableUpdate) { _ in
            Button("Later", role: .cancel) {}
            Button("Open App Store") {
                appState.refreshManagedConfiguration()
                if !appState.managedConfiguration.isManaged {
                    openURL(AppStoreUpdate.productURL)
                }
            }
        } message: { update in
            Text("Mesh Agent \(update.version) is available.")
        }
        .sheet(isPresented: $showingScreenSharingGuide) {
            ScreenSharingLaunchGuide { showingScreenSharingGuide = false }
        }
        .confirmationDialog("Export Recent Logs", isPresented: $confirmsLogExport,
            titleVisibility: .visible, presenting: supportSnapshot
        ) { snapshot in
            Button("Share Encrypted Log") { exportSupportLogs(snapshot) }
        } message: { snapshot in
            if let first = snapshot.entries.first?.time, let last = snapshot.entries.last?.time {
                Text("Includes device details, server endpoints, and connection events from \(first.formatted()) to \(last.formatted()).")
            }
        }
        .sheet(item: $supportExport) { export in
            export
        }
        .sheet(isPresented: $showingFolderPicker) {
            FolderPickerView { pickedURL in
                _ = appState.setUserFilesFolder(url: pickedURL)
                showingFolderPicker = false
            } onCancel: {
                showingFolderPicker = false
            }
        }
        .sheet(isPresented: $showingWebView) {
            NavigationView {
                WebViewWrapper(url: URL(string: "https://meshcentral.com")!)
                    .navigationTitle("MeshCentral")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("Done") {
                                showingWebView = false
                            }
                        }
                    }
            }
        }
        .sheet(isPresented: $showingAbout) {
            NavigationView {
                AboutView()
                    .navigationTitle("About")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("Done") {
                                showingAbout = false
                            }
                        }
                    }
            }
        }
        .onDisappear {
            localNetworkCheck?.cancel()
            localNetworkCheck = nil
            localNetworkStatus = nil
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Done") {
                    appState.navigateToMain()
                }
            }
        }
    }

    // MARK: - Battery Text
    private var batteryDescription: String {
        let battery = DeviceInfo.batterySnapshot()
        let status: String
        switch battery.status {
        case "charging": status = "Charging"
        case "full": status = "Full"
        case "unplugged": status = "Unplugged"
        default: status = "Unknown"
        }
        return battery.level >= 0 ? "\(battery.level)% · \(status)" : status
    }

    // MARK: - Local Network Check
    private func checkLocalNetworkPermission() {
        localNetworkCheck?.cancel()
        localNetworkStatus = .checking
        SupportLog.shared.record(.localNetworkPermissionCheckStarted)

        // iOS only asks for permission when an app looks for something on the network, so do that here.
        let browser = NWBrowser(for: .bonjour(type: "_meshagent-check._tcp", domain: "local."), using: .tcp)
        localNetworkCheck = browser
        browser.stateUpdateHandler = { [weak browser] state in
            guard let browser, localNetworkCheck === browser else { return }
            switch state {
            case .ready:
                finishLocalNetworkCheck(.allowed)
            case .waiting(.dns(let code)) where code == kDNSServiceErr_PolicyDenied:
                // Keep going, in case the user taps Allow.
                if localNetworkStatus != .denied {
                    localNetworkStatus = .denied
                    SupportLog.shared.record(.localNetworkPermissionBlocked)
                }
            case .failed:
                finishLocalNetworkCheck(.unavailable)
            default:
                break
            }
        }
        browser.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak browser] in
            guard let browser, localNetworkCheck === browser else { return }
            finishLocalNetworkCheck(localNetworkStatus == .denied ? .denied : .unavailable)
        }
    }

    private func finishLocalNetworkCheck(_ status: LocalNetworkStatus) {
        localNetworkCheck?.cancel()
        localNetworkCheck = nil
        localNetworkStatus = status
        switch status {
        case .allowed:
            SupportLog.shared.record(.localNetworkPermissionAvailable)
        case .unavailable:
            SupportLog.shared.record(.localNetworkPermissionCheckInconclusive)
        case .checking, .denied:
            break
        }
    }

    // MARK: - Support Logs
    private func prepareSupportLogs() {
        supportLogMessage = nil
        do {
            let bundle = Bundle.main
            let battery = DeviceInfo.batterySnapshot()
            let storage = DeviceInfo.getStorageInfo().first
            let device = SupportLog.Device(
                modelIdentifier: DeviceInfo.getDeviceModelName(),
                modelName: Device.current.description,
                osBuild: DeviceInfo.getBuildID(),
                appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
                appBuild: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
                totalRAMBytes: ProcessInfo.processInfo.physicalMemory,
                batteryPercent: battery.level >= 0 ? battery.level : nil,
                batteryStatus: battery.status,
                totalStorageBytes: storage?["Size"] as? Int64,
                availableStorageBytes: storage?["FreeSpace"] as? Int64,
                approximateUsedStorageBytes: storage?["UsedSpace"] as? Int64
            )
            let snapshot = try SupportLog.shared.snapshot(device: device)
            guard !snapshot.entries.isEmpty else {
                supportLogMessage = "No recent logs are available."
                return
            }
            supportSnapshot = snapshot
            confirmsLogExport = true
        } catch {
            supportLogMessage = "Could not read recent logs."
        }
    }

    private func exportSupportLogs(_ snapshot: SupportLog.Snapshot) {
        do {
            supportExport = SupportLogShare(url: try SupportLog.export(snapshot))
        } catch {
            supportLogMessage = "Could not create the encrypted log."
        }
    }

    // MARK: - Sizes
    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useMB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}

// MARK: - Server Configuration
private struct ServerConfigurationView: View {
    @EnvironmentObject private var appState: AppState
    @State private var confirmsClearServer = false

    var body: some View {
        Form {
            Section("Configured Server") {
                if let server = appState.serverDisplayName {
                    Label {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(appState.managedConfiguration.managesServer ? "Configuration" : "Hostname")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text(server)
                                .font(.headline)
                                .textSelection(.enabled)
                        }
                    } icon: {
                        Image(systemName: "server.rack")
                    }
                    InfoRow(
                        label: "Status",
                        value: appState.serverLink == nil ? "Invalid managed configuration" : connectionStatusText
                    )
                } else {
                    Text("No server configured")
                        .foregroundStyle(.secondary)
                }
            }

            if appState.serverLink != nil && appState.canChangeServer {
                Section {
                    Button(role: .destructive) {
                        confirmsClearServer = true
                    } label: {
                        Label("Clear Server", systemImage: "trash")
                    }
                } header: {
                    Text("Server Management")
                } footer: {
                    Text("Remove the configured server from this device.")
                }
            }
        }
        .navigationTitle("Server Configuration")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Clear Server Configuration", isPresented: $confirmsClearServer) {
            Button("Cancel", role: .cancel) {}
            Button("Clear Server", role: .destructive) {
                appState.clearServerLink()
                appState.navigateToMain()
            }
        } message: {
            Text("This removes the server configuration and ends active sessions.")
        }
    }

    private var connectionStatusText: String {
        switch appState.displayedConnectionState {
        case .disconnected:
            return "Disconnected"
        case .connecting:
            return "Connecting..."
        case .reconnecting:
            return "Reconnecting…"
        case .authenticating:
            return "Authenticating..."
        case .connected:
            return "Connected"
        }
    }
}

// MARK: - Folder Picker
// Lets the user pick the folder that file sessions can use.
private struct FolderPickerView: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [UTType.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(
        _ uiViewController: UIDocumentPickerViewController, context: Context
    ) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        let onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(
            _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
        ) {
            guard let url = urls.first else { return }
            onPick(url)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}

// MARK: - Sharing the Support Log
private struct SupportLogShare: UIViewControllerRepresentable, Identifiable {
    let url: URL
    var id: URL { url }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: url)
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - Rows
struct InfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
        }
    }
}

struct CapabilityRow: View {
    let label: String
    let isAvailable: Bool

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Image(systemName: isAvailable ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundColor(isAvailable ? .green : .red)
        }
    }
}

// MARK: - About
struct AboutView: View {
    @State private var showingWebsite: Bool = false
    
    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("Mesh Agent for iOS")
                            Image(systemName: "arrow.up.right.square")
                                .foregroundColor(.secondary)
                        }
                        .font(.title2)
                    
                    if let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                        Text("Version \(appVersion)")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    
                    Text("This application provides remote management capabilities for iOS devices through self-hosted MeshCentral servers.")
                        .font(.body)
                        .padding(.top, 8)
                    
                    Button(action: {
                        showingWebsite = true
                    }) {
                        HStack {
                        }
                    }
                    .padding(.top, 8)
                    
                    Text("© 2026 TheDevRyan")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.top, 8)
                }
                .padding(.vertical, 8)
            }
        }
        .sheet(isPresented: $showingWebsite) {
            NavigationView {
                WebViewWrapper(url: URL(string: "https://thedevryan.net")!)
                    .navigationTitle("TheDevRyan")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("Done") {
                                showingWebsite = false
                            }
                        }
                    }
            }
        }
    }
}

// MARK: - Device Features
private extension DeviceInfo {
    static func getDeviceCapabilities() -> [String: Bool] {
        return [
            "hasCamera": UIImagePickerController.isSourceTypeAvailable(.camera),
            "hasFlash": UIImagePickerController.isFlashAvailable(for: .rear),
            "hasTelephony": canMakePhoneCalls(),
            "hasBiometrics": canUseBiometrics(),
        ]
    }

    private static func canMakePhoneCalls() -> Bool {
        guard let url = URL(string: "tel://") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    private static func canUseBiometrics() -> Bool {
        // Face ID or Touch ID
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }
}

// MARK: - Preview
struct SettingsView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationView {
            SettingsView(onEditDeviceName: {})
                .environmentObject(AppState.shared)
        }
    }
}
