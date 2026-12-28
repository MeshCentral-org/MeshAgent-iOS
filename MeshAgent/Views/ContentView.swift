import SwiftUI

// Shows the right screen, and the requests and messages on top of it.
struct ContentView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var didCheckForUpdate = false
    @State private var availableUpdate: AppStoreUpdate?
    @State private var showingDeviceNameEditor = false
    @State private var pairingPrompt: PairingPrompt?
    @State private var finishedLaunchGuide = false

    // MARK: - Pairing Messages
    private enum PairingPrompt {
        case confirm(ServerPairingLink)
        case invalid
        case managed

        var title: String {
            switch self {
            case .confirm: return "Connect to MeshCentral?"
            case .invalid: return "Invalid Pairing Link"
            case .managed: return "Managed by Organisation"
            }
        }
    }

    private var hasScreenSharingSession: Bool {
        appState.isBroadcasting || appState.activeTunnels.contains { $0.usage == 2 }
    }

    // MARK: - When to Show the Guide and Updates
    private var showsLaunchGuide: Bool {
        appState.managedConfiguration.showScreenSharingGuideOnLaunch
            && appState.allowScreenSessions
            && appState.currentScreen == .main
            && !finishedLaunchGuide
            && !hasScreenSharingSession
            && appState.deviceName != nil
            && !showingDeviceNameEditor
            && pairingPrompt == nil
            && appState.pendingFileSessionApproval == nil
    }

    // Don't interrupt a session or a question with an update.
    private var canShowUpdatePrompt: Bool {
        scenePhase == .active
            && !appState.managedConfiguration.isManaged
            && appState.currentScreen == .main
            && appState.deviceName != nil
            && !showingDeviceNameEditor
            && pairingPrompt == nil
            && appState.activeTunnels.isEmpty
            && appState.pendingFileSessionApproval == nil
            && !hasScreenSharingSession
    }

    // MARK: - Screen
    var body: some View {
        NavigationView {
            ZStack {
                switch appState.currentScreen {
                case .main:
                    MainView()
                case .scanner:
                    QRScannerView()
                case .webView:
                    Text("Web View")
                        .navigationTitle("Browser")
                case .auth:
                    AuthView()
                case .settings:
                    SettingsView(onEditDeviceName: { showingDeviceNameEditor = true })
                }

                if let request = appState.pendingFileSessionApproval {
                    ZStack {
                        Color.black.opacity(0.4)
                            .edgesIgnoringSafeArea(.all)
                            .transition(.opacity)

                        VStack(spacing: 20) {
                            Image(systemName: "folder.badge.person.crop")
                                .font(.system(size: 50))
                                .foregroundColor(.blue)

                            VStack(spacing: 8) {
                                Text("File Session Request")
                                    .font(.headline)

                                Text(
                                    "\(request.remoteUser ?? "Someone") wants to access your files."
                                )
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                            }

                            HStack(spacing: 16) {
                                Button(action: {
                                    withAnimation {
                                        request.tunnel.denyFileSession()
                                    }
                                }) {
                                    Text("Deny")
                                        .fontWeight(.semibold)
                                        .frame(maxWidth: .infinity)
                                        .padding()
                                        .background(Color.red.opacity(0.1))
                                        .foregroundColor(.red)
                                        .cornerRadius(10)
                                }

                                Button(action: {
                                    withAnimation {
                                        request.tunnel.approveFileSession()
                                    }
                                }) {
                                    Text("Accept")
                                        .fontWeight(.semibold)
                                        .frame(maxWidth: .infinity)
                                        .padding()
                                        .background(Color.blue)
                                        .foregroundColor(.white)
                                        .cornerRadius(10)
                                }
                            }
                        }
                        .padding(24)
                        .background(Color(UIColor.systemBackground))
                        .cornerRadius(20)
                        .shadow(radius: 20)
                        .padding(40)
                        .transition(.scale.combined(with: .opacity))
                    }
                    .zIndex(100)
                }
            }
            .zIndex(1)
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .disabled(showingDeviceNameEditor || showsLaunchGuide)
        .accessibilityHidden(showingDeviceNameEditor || showsLaunchGuide)
        .overlay {
            if showsLaunchGuide {
                ScreenSharingLaunchGuide {
                    finishedLaunchGuide = true
                }
            }
        }
        .onValueChange(of: hasScreenSharingSession) { hasSession in
            if hasSession { finishedLaunchGuide = true }
        }
        .overlay {
            if showingDeviceNameEditor {
                DeviceNameEditor(
                    initialName: appState.deviceName,
                    onSave: appState.saveDeviceName,
                    onClose: { showingDeviceNameEditor = false }
                )
            }
        }
        .onAppear {
            appState.checkPermissions()
            if hasScreenSharingSession { finishedLaunchGuide = true }
            if appState.deviceName == nil {
                showingDeviceNameEditor = true
            } else if appState.autoConnect && !appState.userDisconnected
                && appState.serverLink != nil
            {
                appState.connectAgent()
            }
        }
        .onValueChange(of: appState.canEditDeviceName) { canEdit in
            showingDeviceNameEditor = canEdit && appState.deviceName == nil
        }
        .onOpenURL { url in
            guard url.scheme?.lowercased() == "mc" else { return }
            appState.refreshManagedConfiguration()
            if !appState.canChangeServer {
                pairingPrompt = .managed
            } else if let link = ServerPairingLink(url: url) {
                pairingPrompt = .confirm(link)
            } else {
                pairingPrompt = .invalid
            }
        }
        // Check for an update once each time the app starts.
        .task(id: canShowUpdatePrompt) {
            guard canShowUpdatePrompt, !didCheckForUpdate else { return }
            let update = try? await AppStoreUpdate.check()
            guard !Task.isCancelled, canShowUpdatePrompt else { return }
            didCheckForUpdate = true
            availableUpdate = update
        }
        .onValueChange(of: canShowUpdatePrompt) { canShow in
            if !canShow { availableUpdate = nil }
        }
        .alert("Update Available", isPresented: Binding(
            get: { canShowUpdatePrompt && availableUpdate != nil },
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
        .alert(pairingPrompt?.title ?? "Pairing Link", isPresented: Binding(
            get: { pairingPrompt != nil && appState.deviceName != nil && !showingDeviceNameEditor },
            set: { if !$0 { pairingPrompt = nil } }
        ), presenting: pairingPrompt) { prompt in
            if case .confirm(let link) = prompt {
                Button("Cancel", role: .cancel) {}
                Button("Connect") { appState.acceptPairingLink(link) }
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { prompt in
            switch prompt {
            case .confirm(let link):
                if let current = appState.serverLink, current != link.value {
                    Text("Use \(link.server)? This replaces the configured server and ends active sessions.")
                } else {
                    Text("Use \(link.server) as your MeshCentral server?")
                }
            case .invalid:
                Text("Ask the sender for a valid MeshAgent pairing link.")
            case .managed:
                Text("Your organisation manages the server configuration.")
            }
        }
    }
}

// MARK: - Device Name Window
private struct DeviceNameEditor: View {
    @State private var draft: String
    let initialName: String?
    let onSave: (String) -> Bool
    let onClose: () -> Void

    init(initialName: String?, onSave: @escaping (String) -> Bool, onClose: @escaping () -> Void) {
        self.initialName = initialName
        self.onSave = onSave
        self.onClose = onClose
        _draft = State(initialValue: initialName ?? "")
    }

    var body: some View {
        let validName = DeviceInfo.validatedAgentDeviceName(draft) != nil

        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea(.container)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 12) {
                Text(initialName == nil ? "Name This Device" : "Edit Device Name")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)

                Text(initialName == nil
                    ? "Choose the name MeshAgent sends to MeshCentral."
                    : "MeshAgent sends the new name the next time it connects.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                TextField("Device Name", text: $draft, prompt: Text("e.g. Work iPhone"))
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .onSubmit(save)

                if !draft.isEmpty && !validName {
                    Text("Enter a single-line name of up to \(DeviceInfo.deviceNameLimit) characters and 256 bytes.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                HStack {
                    Spacer()
                    if initialName != nil {
                        Button("Cancel", action: onClose)
                            .buttonStyle(.bordered)
                    }
                    Button("Save", action: save)
                        .buttonStyle(.borderedProminent)
                        .disabled(!validName)
                }
            }
            .padding(20)
            .frame(maxWidth: 340)
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 18))
            .padding(.horizontal, 24)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func save() {
        if onSave(draft) { onClose() }
    }
}

// MARK: - Older iOS Versions
extension View {
    // iOS 17 changed how this works, so this picks the right one.
    @ViewBuilder
    func onValueChange<Value: Equatable>(
        of value: Value, perform action: @escaping (Value) -> Void
    ) -> some View {
        if #available(iOS 17, *) {
            onChange(of: value) { _, newValue in
                action(newValue)
            }
        } else {
            onChange(of: value, perform: action)
        }
    }
}

// MARK: - Preview
struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
            .environmentObject(AppState.shared)
    }
}

// MARK: - App Store Updates
// Asks the App Store if there is a newer version that works on this device.
struct AppStoreUpdate: Decodable {
    private static let appID = 6757406184
    static let productURL = URL(string: "https://apps.apple.com/app/id\(appID)")!

    let version: String
    let minimumOsVersion: String
    let bundleId: String
    let trackId: Int

    private struct Lookup: Decodable {
        let results: [AppStoreUpdate]
    }

    static func check() async throws -> AppStoreUpdate? {
        guard let installedVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            let bundleID = Bundle.main.bundleIdentifier
        else { throw URLError(.cannotParseResponse) }

        // Lets us test the update message with a debug build.
        #if DEBUG
        if let version = UserDefaults.standard.string(forKey: "PreviewAppStoreUpdateVersion") {
            return AppStoreUpdate(version: version, minimumOsVersion: "15.0", bundleId: bundleID, trackId: appID)
        }
        #endif

        var lookup = URLComponents()
        lookup.scheme = "https"
        lookup.host = "itunes.apple.com"
        lookup.path = "/lookup"
        lookup.queryItems = [URLQueryItem(name: "id", value: String(appID))]
        let region: String?
        if #available(iOS 16, *) {
            region = Locale.current.region?.identifier
        } else {
            region = Locale.current.regionCode
        }
        if let region, region.count == 2 {
            lookup.queryItems?.append(URLQueryItem(name: "country", value: region.lowercased()))
        }
        guard let url = lookup.url else { throw URLError(.badURL) }

        let request = URLRequest(url: url, timeoutInterval: 8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
            (200..<300).contains(httpResponse.statusCode)
        else { throw URLError(.badServerResponse) }

        let lookupResult = try JSONDecoder().decode(Lookup.self, from: data)
        guard let app = lookupResult.results.first(where: {
            $0.trackId == appID && $0.bundleId == bundleID
        }) else { throw URLError(.resourceUnavailable) }

        let os = ProcessInfo.processInfo.operatingSystemVersion
        let systemVersion = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        guard try isNewer(app.version, than: installedVersion),
            try !isNewer(app.minimumOsVersion, than: systemVersion)
        else { return nil }
        return app
    }

    // Compares each number, so 1.0.10 is newer than 1.0.9.
    static func isNewer(_ candidate: String, than current: String) throws -> Bool {
        let candidateParts = try versionParts(candidate)
        let currentParts = try versionParts(current)
        for index in 0..<max(candidateParts.count, currentParts.count) {
            let candidatePart = index < candidateParts.count ? candidateParts[index] : 0
            let currentPart = index < currentParts.count ? currentParts[index] : 0
            if candidatePart != currentPart { return candidatePart > currentPart }
        }
        return false
    }

    private static func versionParts(_ version: String) throws -> [Int] {
        try version.split(separator: ".", omittingEmptySubsequences: false).map { part in
            guard let number = Int(part), number >= 0 else { throw URLError(.cannotParseResponse) }
            return number
        }
    }
}
