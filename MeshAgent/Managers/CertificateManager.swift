import Foundation
import Security

// The certificate MeshCentral uses to recognize this device. The private key stays in the Keychain.
class CertificateManager {
    static let shared = CertificateManager()
    
    private let agentCertAccount = "MeshAgentCertData"
    private let agentKeyTag = "com.meshcentral.agent.key"
    
    private var agentCertificate: SecCertificate?
    private var agentPrivateKey: SecKey?
    
    private init() {
        loadOrGenerateCertificate()
    }
    
    // MARK: - Loading the Identity
    func loadOrGenerateCertificate() {
        print("CertificateManager: loadOrGenerateCertificate() called")
        
        // Look in the Keychain first.
        if let certData = loadCertificateDataFromKeychain(),
           let cert = SecCertificateCreateWithData(nil, certData as CFData),
           let key = loadPrivateKeyFromKeychain() {
            agentCertificate = cert
            agentPrivateKey = key
            print("CertificateManager: ✅ Loaded existing identity from keychain")
            return
        }
        
        // Use the copy of the certificate in the settings if it isn't there. The key is always in the Keychain.
        if let certData = UserDefaults.standard.data(forKey: "agentCertData"),
           let cert = SecCertificateCreateWithData(nil, certData as CFData),
           let key = loadPrivateKeyFromKeychain() {
            agentCertificate = cert
            agentPrivateKey = key
            print("CertificateManager: ✅ Restored identity from UserDefaults + Keychain")
            return
        }
        
        // Nothing found, so this is a new device.
        print("CertificateManager: No existing identity found, generating new one...")
        generateNewCertificate()
    }
    
    // MARK: - Creating a New Identity
    private func generateNewCertificate() {
        // Remove any old key first.
        let keyDeleteQuery: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: agentKeyTag.data(using: .utf8)!,
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA
        ]
        SecItemDelete(keyDeleteQuery as CFDictionary)
        
        // Make a 2048-bit RSA key.
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: agentKeyTag.data(using: .utf8)!
            ]
        ]
        
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            print("Failed to generate private key: \(error.debugDescription)")
            return
        }
        
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            print("Failed to extract public key")
            return
        }
        
        agentPrivateKey = privateKey
        
        // iOS can't make a certificate by itself, so we build it below.
        guard let certificate = createSelfSignedCertificateV2(publicKey: publicKey, privateKey: privateKey) else {
            print("CertificateManager: ❌ Failed to create self-signed certificate")
            return
        }
        
        let certData = SecCertificateCopyData(certificate) as Data
        print("CertificateManager: Certificate created, size: \(certData.count) bytes")
        
        agentCertificate = certificate
        
        // Save it to the Keychain.
        saveCertificateToKeychain(certificate)
        
        // Keep a copy in the settings as a backup.
        UserDefaults.standard.set(certData, forKey: "agentCertData")
        
        print("CertificateManager: ✅ Certificate generated and saved successfully")
    }
    
    // MARK: - Building the Certificate
    private func createSelfSignedCertificateV2(publicKey: SecKey, privateKey: SecKey) -> SecCertificate? {
        // The public key goes inside the certificate.
        var error: Unmanaged<CFError>?
        guard let publicKeyData = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            print("CertificateManager: Failed to get public key data")
            return nil
        }
        
        print("CertificateManager: Public key data size: \(publicKeyData.count) bytes")
        
        // Build the part that gets signed.
        let tbsCertData = createTBSCertificate(publicKeyData: publicKeyData)
        print("CertificateManager: TBS Certificate (wrapped) size: \(tbsCertData.count) bytes")
        
        // Sign it.
        guard let signature = signData(tbsCertData, with: privateKey) else {
            print("CertificateManager: Failed to sign certificate")
            return nil
        }
        print("CertificateManager: Signature size: \(signature.count) bytes")
        
        // Put both parts together.
        let completeCert = createCompleteCertificate(tbs: tbsCertData, signature: signature)
        print("CertificateManager: Complete certificate size: \(completeCert.count) bytes")
        
        // Check that iOS can read it.
        guard let certificate = SecCertificateCreateWithData(nil, completeCert as CFData) else {
            print("CertificateManager: ❌ Failed to create SecCertificate from data")
            let preview = completeCert.prefix(min(100, completeCert.count))
            let hexPreview = preview.map { String(format: "%02x", $0) }.joined()
            print("CertificateManager: Certificate data preview (hex): \(hexPreview)")
            return nil
        }
        
        print("CertificateManager: ✅ SecCertificate created successfully")
        return certificate
    }

    // The numbers below are the certificate format (DER). Each part has a type, a length and its content.
    private func createTBSCertificate(publicKeyData: Data) -> Data {
        var content = Data()
        
        // Version 3
        content.append(contentsOf: [0xA0, 0x03, 0x02, 0x01, 0x02])
        
        // A random serial number. It has to be positive.
        var serial = Data.random(length: 20)
        if let first = serial.first, first > 0x7F {
            serial.insert(0x00, at: 0)
        }
        content.append(0x02)  // Whole number
        content.append(UInt8(serial.count))
        content.append(serial)
        
        // Signed with SHA-256 and RSA
        let sigAlg = Data([0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B, 0x05, 0x00])
        content.append(sigAlg)
        
        // The name in the certificate. It is the same for the issuer and the owner.
        let dn = encodeDN(commonName: "ios.agent.meshcentral.com")
        content.append(dn)  // Issuer
        
        // Valid for 10 years
        let validity = encodeValidity()
        content.append(validity)
        
        content.append(dn)  // Owner
        
        // The public key
        content.append(encodeSubjectPublicKeyInfo(publicKeyData: publicKeyData))
        
        return wrapData(content, with: 0x30)  // Wrap it all as a list
    }

    private func createCompleteCertificate(tbs: Data, signature: Data) -> Data {
        var content = Data()
        content.append(tbs)
        
        // Signed with SHA-256 and RSA
        content.append(Data([0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B, 0x05, 0x00]))
        
        // The signature
        var sigBitString = Data()
        sigBitString.append(0x00)  // No unused bits
        sigBitString.append(signature)
        content.append(wrapData(sigBitString, with: 0x03))
        
        return wrapData(content, with: 0x30)  // Wrap it all as a list
    }

    private func encodeDN(commonName: String) -> Data {
        let cn = commonName.data(using: .utf8)!
        
        // The type of name, then the name itself
        var atav = Data()
        atav.append(contentsOf: [0x06, 0x03, 0x55, 0x04, 0x03])  // Common name
        atav.append(0x0C)  // Text
        atav.append(UInt8(cn.count))
        atav.append(cn)
        
        let rdn = wrapData(wrapData(atav, with: 0x30), with: 0x31)
        
        // Wrap it as a list
        return wrapData(rdn, with: 0x30)
    }

    // Dates in the certificate use two digits for the year.
    private func encodeValidity() -> Data {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.locale = Locale(identifier: "en_US_POSIX")
        
        let notBefore = formatter.string(from: Date()).data(using: .utf8)!
        let notAfter = formatter.string(from: Date(timeIntervalSinceNow: 315360000)).data(using: .utf8)!
        
        var content = Data()
        content.append(0x17)  // Date
        content.append(UInt8(notBefore.count))
        content.append(notBefore)
        content.append(0x17)  // Date
        content.append(UInt8(notAfter.count))
        content.append(notAfter)
        
        return wrapData(content, with: 0x30)
    }

    // Adds the type and length in front of the content.
    private func wrapData(_ data: Data, with tag: UInt8) -> Data {
        var result = Data()
        result.append(tag)
        
        let length = data.count
        if length < 128 {
            result.append(UInt8(length))
        } else {
            var lengthData = Data()
            var temp = length
            while temp > 0 {
                lengthData.insert(UInt8(temp & 0xFF), at: 0)
                temp >>= 8
            }
            result.append(0x80 | UInt8(lengthData.count))
            result.append(lengthData)
        }
        
        result.append(data)
        return result
    }

    private func encodeSubjectPublicKeyInfo(publicKeyData: Data) -> Data {
        // The type of key: RSA
        let rsaAlgId = Data([
            0x30, 0x0D,  // List
            0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01,  // RSA encryption
            0x05, 0x00  // Empty
        ])
        
        // The key itself
        var bitStringContent = Data()
        bitStringContent.append(0x00)  // No unused bits
        bitStringContent.append(publicKeyData)
        let bitString = wrapData(bitStringContent, with: 0x03)
        
        return wrapData(rsaAlgId + bitString, with: 0x30)
    }

    // MARK: - Signing the Certificate
    private func signData(_ data: Data, with privateKey: SecKey) -> Data? {
        let algorithm = SecKeyAlgorithm.rsaSignatureMessagePKCS1v15SHA256
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(privateKey, algorithm, data as CFData, &error) as Data? else {
            if let error = error?.takeRetainedValue() { print("Signing failed: \(error)") }
            return nil
        }
        return signature
    }
    
    // MARK: - Saving to the Keychain
    private func saveCertificateToKeychain(_ certificate: SecCertificate) {
        let certData = SecCertificateCopyData(certificate) as Data
        
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: agentCertAccount
        ]
        
        SecItemDelete(query as CFDictionary)
        
        var addQuery = query
        addQuery[kSecValueData as String] = certData
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status != errSecSuccess {
            print("CertificateManager: ❌ Failed to save certificate data: \(status)")
        } else {
            print("CertificateManager: ✅ Certificate data saved to keychain")
        }
    }
    
    private func loadCertificateDataFromKeychain() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: agentCertAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        
        if status == errSecSuccess, let data = item as? Data {
            return data
        }
        return nil
    }
    
    private func loadPrivateKeyFromKeychain() -> SecKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: agentKeyTag.data(using: .utf8)!,
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecReturnRef as String: true
        ]
        
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        
        if status == errSecSuccess {
            return (item as! SecKey)
        }
        return nil
    }
    
    // MARK: - Signing In
    func getAgentCertificate() -> Data? {
        guard let certificate = agentCertificate else {
            print("CertificateManager: No agent certificate available")
            // Try the copy in the settings.
            if let certData = UserDefaults.standard.data(forKey: "agentCertData") {
                print("CertificateManager: Loading certificate from UserDefaults")
                if let cert = SecCertificateCreateWithData(nil, certData as CFData) {
                    agentCertificate = cert
                    return certData
                }
            }
            return nil
        }
        return SecCertificateCopyData(certificate) as Data
    }
    
    func signAuthData(serverCertHash: Data, serverNonce: Data, clientNonce: Data) -> Data? {
        guard let privateKey = agentPrivateKey else { return nil }
        
        // The order matters. The server checks the signature over the same bytes.
        var dataToSign = Data()
        dataToSign.append(serverCertHash)
        dataToSign.append(serverNonce)
        dataToSign.append(clientNonce)
        
        print("CertificateManager: Signing auth data - serverCertHash: \(serverCertHash.count) bytes, serverNonce: \(serverNonce.count) bytes, clientNonce: \(clientNonce.count) bytes, total: \(dataToSign.count) bytes")
        
        // MeshCentral expects SHA-384.
        let algorithm = SecKeyAlgorithm.rsaSignatureMessagePKCS1v15SHA384
        
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(privateKey, algorithm, dataToSign as CFData, &error) as Data? else {
            print("Failed to create signature: \(error.debugDescription)")
            return nil
        }
        
        print("CertificateManager: ✅ Signature created - \(signature.count) bytes")
        return signature
    }
    
    // MARK: - Checking the Server
    func verifyServerCertificate(certData: Data, expectedHash: String, signature: Data, serverTlsCertHash: Data, clientNonce: Data, serverNonce: Data) -> Bool {
        MeshServerTrust.verifyIdentity(
            certificate: certData, expectedPin: expectedHash, signature: signature,
            tlsHash: serverTlsCertHash, clientNonce: clientNonce, serverNonce: serverNonce)
    }
}
