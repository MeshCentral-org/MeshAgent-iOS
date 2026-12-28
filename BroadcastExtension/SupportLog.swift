import CryptoKit
import Foundation
import Network

// Keeps the last 24 hours of events for support. Exports are encrypted, so only support can read them.
final class SupportLog {

    // MARK: - Events
    enum Event: String, Codable {
        case appStarted
        case firebaseConfigured
        case notificationPermissionGranted
        case notificationPermissionDenied
        case notificationPermissionRequestFailed
        case applePushRegistered
        case applePushRegistrationFailed
        case firebasePushReady
        case agentAuthRequestSent
        case agentServerVerified
        case agentIdentityResponseSent
        case agentCoreInfoWithPush
        case agentCoreInfoWithoutPush
        case fileRelaySocketOpened
        case fileRelayHandshakeStarted
        case fileRelayOptionsReceived
        case fileBrowserProtocolReady
        case deviceFileProtocolReady
        case fileListingCompleted
        case fileListingFailed
        case agentConnectionStarted
        case agentSocketOpened
        case agentAuthenticated
        case agentStopped
        case agentDisconnected
        case agentIssue
        case fileTunnelOpened
        case fileTunnelClosed
        case fileTunnelIssue
        case fileApprovalRequested
        case fileApproved
        case fileDeclined
        case fileUploadPrepared
        case fileUploadCompleted
        case fileUploadFailed
        case fileUploadCancelled
        case fileDownloadStarted
        case fileDownloadCompleted
        case fileDownloadCancelled
        case fileDownloadFailed
        case fileHashRequested
        case fileRenameRequested
        case fileFolderCreationRequested
        case fileMutationCompleted
        case fileMutationFailed
        case broadcastStarted
        case broadcastRelayReady
        case broadcastFirstFrameSent
        case broadcastAgentAuthenticated
        case broadcastAgentDisconnected
        case broadcastEnded
        case localNetworkPermissionCheckStarted
        case localNetworkPermissionBlocked
        case localNetworkPermissionAvailable
        case localNetworkPermissionCheckInconclusive
        case connectionDiagnostic
    }

    // MARK: - Connection Details
    enum Connection: String, Codable {
        case agent, desktopRelay, fileRelay, fileTransfer, relay, broadcastAgent, broadcastRelay
    }

    enum ConnectionStage: String, Codable {
        case opening, opened, upgradeFailed, receiveFailed, sendFailed, closed
        case localNetworkAccessDenied, localNetworkAccessUndetermined
        case tlsEndpointMismatch, tlsCertificateUnavailable, tlsDefaultTrust, tlsPinnedTrust
        case invalidEndpoint, malformedAuthChallenge, tlsHashMismatch, missingTLSHash
        case malformedServerIdentity, serverIdentityRejected, agentSigningFailed
        case missingAgentCertificate, unexpectedAuthenticationConfirmation
        case socketOpenTimedOut, meshAuthenticationTimedOut, authenticationCompleted
        case networkTiming, retryScheduled, retryStarted, retryCancelled
    }

    struct NetworkError: Codable {
        let domain: String
        let code: Int
        let category: String?

        let message: String?
        let failureReason: String?

        init(_ error: NSError) {
            domain = error.domain
            message = error.localizedDescription
            failureReason = error.localizedFailureReason
            code = error.code
            guard error.domain == NSURLErrorDomain else {
                category = nil
                return
            }
            switch URLError.Code(rawValue: error.code) {
            case .cannotFindHost, .dnsLookupFailed: category = "dnsLookupFailed"
            case .cannotConnectToHost: category = "hostConnectionFailed"
            case .notConnectedToInternet: category = "offline"
            case .networkConnectionLost: category = "networkConnectionLost"
            case .timedOut: category = "timedOut"
            case .secureConnectionFailed: category = "tlsHandshakeFailed"
            case .serverCertificateHasBadDate: category = "certificateInvalidDate"
            case .serverCertificateNotYetValid: category = "certificateNotYetValid"
            case .serverCertificateUntrusted: category = "certificateUntrusted"
            case .serverCertificateHasUnknownRoot: category = "certificateUnknownRoot"
            case .clientCertificateRejected: category = "clientCertificateRejected"
            case .clientCertificateRequired: category = "clientCertificateRequired"
            case .badServerResponse: category = "badServerResponse"
            case .appTransportSecurityRequiresSecureConnection: category = "appTransportSecurity"
            case .cancelled: category = "cancelled"
            default: category = nil
            }
        }
    }

    struct NetworkPath: Codable {
        let status: String
        let interfaces: [String]
        let unsatisfiedReason: String?
        let isExpensive: Bool
        let isConstrained: Bool

        init(_ path: NWPath) {
            status = String(describing: path.status)
            interfaces = [NWInterface.InterfaceType.wifi, .cellular, .wiredEthernet, .loopback, .other]
                .filter { path.usesInterfaceType($0) }
                .map { String(describing: $0) }
            unsatisfiedReason = path.status == .unsatisfied ? String(describing: path.unsatisfiedReason) : nil
            isExpensive = path.isExpensive
            isConstrained = path.isConstrained
        }
    }

    struct NetworkTiming: Codable {
        let endpoint: String?
        let dnsStarted: Date?
        let dnsFinished: Date?
        let tcpStarted: Date?
        let tcpFinished: Date?
        let tlsStarted: Date?
        let tlsFinished: Date?
        let requestSent: Date?
        let responseStarted: Date?
        let dnsMilliseconds: Double?
        let tcpMilliseconds: Double?
        let tlsMilliseconds: Double?
        let timeToFirstByteMilliseconds: Double?
        let localAddress: String?
        let remoteAddress: String?
        let httpStatus: Int?
        let protocolName: String?
        let reusedConnection: Bool

        init(_ metrics: URLSessionTaskTransactionMetrics) {
            endpoint = metrics.request.url.flatMap(SupportLog.address)
            dnsStarted = metrics.domainLookupStartDate
            dnsFinished = metrics.domainLookupEndDate
            tcpStarted = metrics.connectStartDate
            tcpFinished = metrics.connectEndDate
            tlsStarted = metrics.secureConnectionStartDate
            tlsFinished = metrics.secureConnectionEndDate
            requestSent = metrics.requestEndDate
            responseStarted = metrics.responseStartDate
            dnsMilliseconds = Self.milliseconds(from: dnsStarted, to: dnsFinished)
            tcpMilliseconds = Self.milliseconds(from: tcpStarted, to: tcpFinished)
            tlsMilliseconds = Self.milliseconds(from: tlsStarted, to: tlsFinished)
            timeToFirstByteMilliseconds = Self.milliseconds(from: requestSent, to: responseStarted)
            localAddress = metrics.localAddress
            remoteAddress = metrics.remoteAddress
            httpStatus = (metrics.response as? HTTPURLResponse)?.statusCode
            protocolName = metrics.networkProtocolName
            reusedConnection = metrics.isReusedConnection
        }

        private static func milliseconds(from start: Date?, to end: Date?) -> Double? {
            guard let start, let end else { return nil }
            return end.timeIntervalSince(start) * 1_000
        }
    }

    // MARK: - Log Entries
    struct ConnectionDiagnostic: Codable {
        let connection: Connection
        let stage: ConnectionStage
        let connectionID: UUID?
        let endpoint: String?
        let httpStatus: Int?
        let closeCode: Int?
        let errors: [NetworkError]?
        let effectivePort: Int?
        let portSource: String?
        let networkPath: NetworkPath?
        let timings: [NetworkTiming]?
        let retryAt: Date?
    }

    // One line in the log.
    struct Entry: Codable {
        let time: Date
        let source: Source
        let event: Event
        let issue: Int?
        let session: UUID?
        let version: String
        let build: String
        let connectionDiagnostic: ConnectionDiagnostic?
    }

    // MARK: - Exported Report
    struct Device: Encodable {
        let modelIdentifier: String?
        let modelName: String
        let osBuild: String
        let appVersion: String
        let appBuild: String
        let totalRAMBytes: UInt64
        let batteryPercent: Int?
        let batteryStatus: String
        let totalStorageBytes: Int64?
        let availableStorageBytes: Int64?
        let approximateUsedStorageBytes: Int64?
    }

    struct Snapshot: Encodable {
        let format = 1
        let iOS: String
        let device: Device
        let entries: [Entry]
    }

    // The app and the extension each write their own file.
    enum Source: String, Codable, CaseIterable {
        case app, replayKit

        var filename: String { "support-\(rawValue).json" }
    }

    // MARK: - Limits and Key
    static let shared = SupportLog()
    private static let pathMonitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.start(queue: DispatchQueue(label: "com.thedevryan.meshagent.network-path"))
        return monitor
    }()
    private static let retention: TimeInterval = 24 * 60 * 60
    private static let maximumBytesPerSource = 512 * 1024
    private static let maximumEntriesPerSource = 1_500
    // The public key that exports are encrypted with. The private key must never be in the app.
    private static let recipientKey = "DKSrmvSrRmYBTTfzNUbkQldKz7w9sClyoi9OrmaUp0I="
    private let source: Source = Bundle.main.bundleURL.pathExtension == "appex" ? .replayKit : .app
    private let queue = DispatchQueue(label: "com.thedevryan.meshagent.support-log")
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    private var recentEntries: [Entry]?

    private init() {}

    // MARK: - Adding to the Log
    func recordConnection(
        _ connection: Connection, _ stage: ConnectionStage, id: UUID? = nil,
        endpoint: URL? = nil, task: URLSessionTask? = nil, error: Error? = nil, closeCode: Int? = nil,
        issue: MeshIssueCode? = nil, path: NWPath? = nil, metrics: URLSessionTaskMetrics? = nil,
        retryAt: Date? = nil
    ) {
        var errors: [NetworkError] = []
        var current = error as NSError?
        // Errors can have another error inside, so save up to three.
        while let cause = current, errors.count < 3 {
            errors.append(NetworkError(cause))
            current = cause.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        let defaultPort: Int?
        switch endpoint?.scheme?.lowercased() {
        case "https", "wss": defaultPort = 443
        case "http", "ws": defaultPort = 80
        default: defaultPort = nil
        }
        let port = endpoint?.port ?? defaultPort
        record(.connectionDiagnostic, issue: issue, diagnostic: ConnectionDiagnostic(
            connection: connection, stage: stage, connectionID: id,
            endpoint: endpoint.flatMap(Self.address),
            httpStatus: (task?.response as? HTTPURLResponse)?.statusCode,
            closeCode: closeCode, errors: errors.isEmpty ? nil : errors,
            effectivePort: port, portSource: port.map { _ in endpoint?.port == nil ? "default" : "explicit" },
            networkPath: NetworkPath(path ?? Self.pathMonitor.currentPath), timings: metrics?.transactionMetrics.map(NetworkTiming.init),
            retryAt: retryAt))
    }

    func record(
        _ event: Event, issue: MeshIssueCode? = nil, session: UUID? = nil,
        diagnostic: ConnectionDiagnostic? = nil
    ) {
        let entry = Entry(time: .now, source: source, event: event, issue: issue?.rawValue,
            session: session, version: version, build: build, connectionDiagnostic: diagnostic)
        queue.async {
            guard let directory = try? Self.historyDirectory() else { return }
            let url = directory.appendingPathComponent(self.source.filename)
            var entries = self.recentEntries ?? Self.readEntries(from: url)
            entries = Self.retained(entries, relativeTo: entry.time)
            entries.append(entry)
            entries = Array(entries.suffix(Self.maximumEntriesPerSource))
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard var data = try? encoder.encode(entries) else { return }
            // If the file gets too big, drop the oldest half.
            while data.count > Self.maximumBytesPerSource, entries.count > 1 {
                entries.removeFirst(entries.count / 2)
                guard let smallerData = try? encoder.encode(entries) else { return }
                data = smallerData
            }
            guard data.count <= Self.maximumBytesPerSource else { return }
            do {
                try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                self.recentEntries = entries
            } catch {
                // The last saved log can still be exported.
            }
        }
    }

    // MARK: - Exporting
    func snapshot(device: Device) throws -> Snapshot {
        try queue.sync {
            let directory = try Self.historyDirectory()
            let entries = Source.allCases.flatMap { Self.readEntries(from: directory.appendingPathComponent($0.filename)) }
            let version = ProcessInfo.processInfo.operatingSystemVersion
            return Snapshot(iOS: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
                device: device, entries: Self.retained(entries, relativeTo: .now).sorted { $0.time < $1.time })
        }
    }

    static func export(_ snapshot: Snapshot) throws -> URL {
        guard let key = Data(base64Encoded: recipientKey) else { throw CocoaError(.fileWriteUnknown) }
        let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: key)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let encrypted = try SupportLogCipher.encrypt(encoder.encode(snapshot), recipient: recipient)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MeshSupportExports", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey])
        // Remove exports older than a day.
        for file in files {
            if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                Date.now.timeIntervalSince(date) > retention
            {
                try? FileManager.default.removeItem(at: file)
            }
        }
        let url = directory.appendingPathComponent("MeshAgent-\(UUID().uuidString).meshlogs")
        try encrypted.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    // MARK: - Hiding Private Details
    // Leaves out everything after the ?, because session addresses have an access cookie there.
    static func address(_ url: URL) -> String? {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.query = nil
        components?.fragment = nil
        components?.user = nil
        components?.password = nil
        return components?.string
    }

    // MARK: - Files
    // In the shared folder, so the app can read what the extension wrote. Left out of backups.
    private static func historyDirectory() throws -> URL {
        guard let group = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.thedevryan.meshagent.ios")
        else { throw CocoaError(.fileReadNoPermission) }
        let directory = group.appendingPathComponent("SupportHistory", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var protectedDirectory = directory
        try? protectedDirectory.setResourceValues(values)
        return protectedDirectory
    }

    private static func readEntries(from url: URL) -> [Entry] {
        guard let data = try? Data(contentsOf: url), data.count <= maximumBytesPerSource else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([Entry].self, from: data)) ?? []
    }

    private static func retained(_ entries: [Entry], relativeTo date: Date) -> [Entry] {
        let cutoff = date.addingTimeInterval(-retention)
        return entries.filter { $0.time >= cutoff }
    }
}
