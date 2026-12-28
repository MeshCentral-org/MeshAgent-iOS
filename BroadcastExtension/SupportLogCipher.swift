import CryptoKit
import Foundation

// Encrypts support logs for the holder of the private key.
enum SupportLogCipher {
    private struct Envelope: Codable {
        let version: Int
        let ephemeralPublicKey: Data
        let sealed: Data
    }

    // MARK: - Encrypting
    // Each export gets its own key.
    static func encrypt(_ data: Data, recipient: Curve25519.KeyAgreement.PublicKey) throws -> Data {
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let secret = try ephemeral.sharedSecretFromKeyAgreement(with: recipient)
        let sender = ephemeral.publicKey.rawRepresentation
        let key = deriveKey(secret, sender: sender, recipient: recipient.rawRepresentation)
        let box = try AES.GCM.seal(data, using: key, authenticating: sender)
        guard let sealed = box.combined else { throw CocoaError(.fileWriteUnknown) }
        return try JSONEncoder().encode(Envelope(version: 1, ephemeralPublicKey: sender, sealed: sealed))
    }

    // MARK: - Decrypting
    static func decrypt(_ data: Data, recipient: Curve25519.KeyAgreement.PrivateKey) throws -> Data {
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.version == 1 else { throw CocoaError(.fileReadUnsupportedScheme) }
        let sender = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: envelope.ephemeralPublicKey)
        let secret = try recipient.sharedSecretFromKeyAgreement(with: sender)
        let key = deriveKey(secret, sender: envelope.ephemeralPublicKey, recipient: recipient.publicKey.rawRepresentation)
        return try AES.GCM.open(
            AES.GCM.SealedBox(combined: envelope.sealed), using: key,
            authenticating: envelope.ephemeralPublicKey)
    }

    // MARK: - Making the Key
    private static func deriveKey(_ secret: SharedSecret, sender: Data, recipient: Data) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: sender + recipient,
            sharedInfo: Data("MeshAgent Support Logs v1".utf8), outputByteCount: 32)
    }
}
