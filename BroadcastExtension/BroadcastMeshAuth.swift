import Foundation
import Security
import os.log

// Reads the pairing details and the device's identity that the app shares with the extension.
public class BroadcastMeshAuth {
    private static let logger = OSLog(
        subsystem: "com.thedevryan.meshagent.ios.BroadcastExtension", category: "Auth")

    // MARK: - Pairing Details
    public struct BroadcastConfig {
        let serverHost: String
        let serverCertHash: String
        let deviceGroupId: String
        let deviceName: String

        static func load() -> BroadcastConfig? {
            let suiteName = "group.com.thedevryan.meshagent.ios"
            guard let sharedDefaults = UserDefaults(suiteName: suiteName)
            else {
                os_log(
                    "BroadcastMeshAuth: ❌ Failed to access App Group: %{public}@", log: logger,
                    type: .error, suiteName)
                return nil
            }

            os_log(
                "BroadcastMeshAuth: ✅ Accessed App Group - Checking keys...", log: logger,
                type: .default)

            guard let host = sharedDefaults.string(forKey: "serverHost"),
                let certHash = sharedDefaults.string(forKey: "serverCertHash"),
                let groupId = sharedDefaults.string(forKey: "deviceGroupId")
            else {
                os_log(
                    "BroadcastMeshAuth: Pairing configuration incomplete", log: logger, type: .error)
                return nil
            }

            os_log(
                "BroadcastMeshAuth: ✅ Config loaded! Host: %{public}@", log: logger, type: .default,
                host)

            let deviceName = DeviceInfo.effectiveAgentDeviceName

            return BroadcastConfig(
                serverHost: host,
                serverCertHash: certHash,
                deviceGroupId: groupId,
                deviceName: deviceName
            )
        }
    }

    // MARK: - Device Identity
    private static let agentCertAccount = "MeshAgentCertData"
    private static let agentKeyTag = "com.meshcentral.agent.key"

    static func getAgentCertificate() -> Data? {
        // Look in the Keychain first.
        if let certData = loadCertificateDataFromKeychain() {
            return certData
        }

        // Use the copy in the settings if it isn't there.
        if let certData = UserDefaults.standard.data(forKey: "agentCertData") {
            return certData
        }

        print("BroadcastMeshAuth: No agent certificate found")
        return nil
    }

    static func getPrivateKey() -> SecKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: agentKeyTag.data(using: .utf8)!,
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecReturnRef as String: true,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        if status == errSecSuccess {
            os_log("BroadcastMeshAuth: ✅ Private key found", log: logger, type: .default)
            return (item as! SecKey)
        }

        os_log(
            "BroadcastMeshAuth: ❌ Failed to get private key. Status: %d", log: logger, type: .error,
            status)
        return nil
    }

    private static func loadCertificateDataFromKeychain() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: agentCertAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        if status == errSecSuccess, let data = item as? Data {
            return data
        }
        return nil
    }

    // MARK: - Signing
    static func signAuthData(serverCertHash: Data, serverNonce: Data, clientNonce: Data) -> Data? {
        guard let privateKey = getPrivateKey() else {
            os_log(
                "BroadcastMeshAuth: ❌ No private key available for signing", log: logger,
                type: .error)
            return nil
        }

        // The order matters. The server checks the signature over the same bytes.
        var dataToSign = Data()
        dataToSign.append(serverCertHash)
        dataToSign.append(serverNonce)
        dataToSign.append(clientNonce)

        let algorithm = SecKeyAlgorithm.rsaSignatureMessagePKCS1v15SHA384

        var error: Unmanaged<CFError>?
        guard
            let signature = SecKeyCreateSignature(
                privateKey, algorithm, dataToSign as CFData, &error) as Data?
        else {
            print("BroadcastMeshAuth: Failed to create signature: \(error.debugDescription)")
            return nil
        }

        return signature
    }
}
