import Foundation

// The error codes shown in the app and to the operator.
enum MeshIssueCode: Int {
    // These numbers are in the support guide, so don't change them.
    case noDesktopRequest = 1
    case captureStartFailed = 2
    case tunnelUnavailable = 3
    case tunnelLost = 4
    case tlsRejected = 5
    case serverAuthenticationFailed = 6
    case authenticationTimedOut = 7
    case sessionDisabled = 8
    case agentConnectionFailed = 9
    case captureUnavailable = 10
    case captureDenied = 11

    // Not an error. The session just ended.
    case streamEnded = 100

    // MARK: - Messages
    var message: String {
        self == .streamEnded ? "Stream Ended" : "Error Code \(rawValue)"
    }

    var broadcastError: NSError {
        NSError(domain: "MeshAgent.Broadcast", code: rawValue,
            userInfo: [NSLocalizedDescriptionKey: message])
    }

    // MARK: - Choosing a Code
    // Shows a certificate problem as its own code. Anything else uses the fallback.
    static func connectionFailure(_ error: Error?, fallback: Self) -> Self {
        guard let error = error as NSError?, error.domain == NSURLErrorDomain,
            [NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected,
             NSURLErrorClientCertificateRequired].contains(error.code)
        else { return fallback }
        return .tlsRejected
    }
}
