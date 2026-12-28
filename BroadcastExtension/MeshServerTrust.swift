import CommonCrypto
import Foundation
import Security

// Checks that we are talking to the right server.
enum MeshServerTrust {
    static func sha384(_ data: Data) -> Data {
        var digest = [UInt8](repeating: 0, count: 48)
        data.withUnsafeBytes {
            _ = CC_SHA384($0.baseAddress, CC_LONG(data.count), &digest)
        }
        return Data(digest)
    }

    // MARK: - Server Identity
    // The certificate must match the pairing link, and the signature must cover this connection.
    static func verifyIdentity(
        certificate: Data, expectedPin: String, signature: Data,
        tlsHash: Data, clientNonce: Data, serverNonce: Data
    ) -> Bool {
        guard let certificate = SecCertificateCreateWithData(nil, certificate as CFData),
            let key = SecCertificateCopyKey(certificate),
            let keyData = SecKeyCopyExternalRepresentation(key, nil) as Data?
        else { return false }

        let pin = sha384(keyData).base64EncodedString()
            .replacingOccurrences(of: "/", with: "$")
            .replacingOccurrences(of: "+", with: "@")
        guard pin == (expectedPin.removingPercentEncoding ?? expectedPin) else { return false }

        var challenge = tlsHash
        challenge.append(clientNonce)
        challenge.append(serverNonce)
        return SecKeyVerifySignature(
            key, .rsaSignatureMessagePKCS1v15SHA384, challenge as CFData, signature as CFData, nil)
    }

    // MARK: - Session Certificate
    // Turns the fingerprint from the server into bytes. Returns nil if it isn't valid.
    static func relayFingerprint(_ hex: String) -> Data? {
        guard hex.utf8.count == 96, hex.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return nil }

        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    // MARK: - TLS Check
    // iOS decides if the certificate is trusted. The only exception is a session whose certificate has
    // the exact fingerprint the signed-in server gave us.
    static func handleChallenge(
        _ challenge: URLAuthenticationChallenge, endpoint: URL, relayFingerprint: Data?,
        observedHash: inout Data?,
        diagnostic: (SupportLog.ConnectionStage) -> Void,
        completion: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let protection = challenge.protectionSpace
        guard protection.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completion(.performDefaultHandling, nil)
            return
        }
        guard endpoint.scheme?.lowercased() == "wss",
            endpoint.host?.lowercased() == protection.host.lowercased(),
            (endpoint.port ?? 443) == protection.port
        else {
            diagnostic(.tlsEndpointMismatch)
            completion(.cancelAuthenticationChallenge, nil)
            return
        }
        guard let trust = protection.serverTrust,
            let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
        else {
            diagnostic(.tlsCertificateUnavailable)
            completion(.cancelAuthenticationChallenge, nil)
            return
        }

        let hash = sha384(SecCertificateCopyData(leaf) as Data)
        observedHash = hash
        if let relayFingerprint, hash == relayFingerprint, !SecTrustEvaluateWithError(trust, nil) {
            diagnostic(.tlsPinnedTrust)
            completion(.useCredential, URLCredential(trust: trust))
        } else {
            diagnostic(.tlsDefaultTrust)
            completion(.performDefaultHandling, nil)
        }
    }
}
