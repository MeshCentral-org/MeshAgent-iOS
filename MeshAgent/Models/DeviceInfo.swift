import Darwin
import Foundation
import SystemConfiguration
import UIKit

// Reads the details of this device that MeshCentral shows.
class DeviceInfo {

    // MARK: - Device Name
    static let deviceNameLimit = 64
    static let defaultAgentDeviceName = "iOS Device"
    private static let customNameKey = "customAgentDeviceName"
    private static let managedNameKey = "managedAgentDeviceName"

    // Shared with the extension, so both use the same name.
    private static var nameDefaults: UserDefaults {
        UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios") ?? .standard
    }

    static var customAgentDeviceName: String? {
        nameDefaults.string(forKey: customNameKey).flatMap(validatedAgentDeviceName)
    }

    // Use the MDM name first, then the user's, then the default.
    static var effectiveAgentDeviceName: String {
        nameDefaults.string(forKey: managedNameKey) ?? customAgentDeviceName ?? defaultAgentDeviceName
    }

    static func syncManagedDeviceName(_ name: String?) {
        if nameDefaults.string(forKey: managedNameKey) != name {
            nameDefaults.set(name, forKey: managedNameKey)
        }
    }

    // Up to 64 characters, with no line breaks or hidden characters. Returns nil if it isn't valid.
    static func validatedAgentDeviceName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= deviceNameLimit, name.utf8.count <= 256,
            name.rangeOfCharacter(from: .controlCharacters) == nil,
            name.rangeOfCharacter(from: .newlines) == nil
        else { return nil }
        return name
    }

    static func saveAgentDeviceName(_ input: String) -> String? {
        guard let name = validatedAgentDeviceName(input) else { return nil }
        nameDefaults.set(name, forKey: customNameKey)
        return name
    }

    // MARK: - System Details
    static func getSystemInfo() -> [String: Any] {
        let device = UIDevice.current
        let name = effectiveAgentDeviceName
        let processInfo = ProcessInfo.processInfo

        // Apple's own name for the model, such as iPhone16,2.
        let modelIdentifier = getDeviceModelName() ?? "Unknown"
        let osVersion = processInfo.operatingSystemVersion

        // The details MeshCentral shows for a mobile device.
        var info: [String: Any] = [
            // The keys MeshCentral looks for.
            "model": modelIdentifier,
            "device": name,
            "bootloader": (device.systemName) + " " + device.systemVersion,
            "host": localHostName() ?? name,
            "id": "\(modelIdentifier) | \(device.identifierForVendor?.uuidString ?? "unknown")",

            // Extra iOS details.
            "systemName": device.systemName,
            "systemVersion": device.systemVersion,
            "name": name,
            "identifierForVendor": device.identifierForVendor?.uuidString ?? "unknown",
            "localizedModel": device.localizedModel,
        ]

        // Processor
        info["processorCount"] = processInfo.processorCount
        info["activeProcessorCount"] = processInfo.activeProcessorCount
        info["physicalMemory"] = processInfo.physicalMemory

        // iOS version
        info["osVersionMajor"] = osVersion.majorVersion
        info["osVersionMinor"] = osVersion.minorVersion
        info["osVersionPatch"] = osVersion.patchVersion

        return info
    }

    // The iOS build number, such as 22A3354.
    static func getBuildID() -> String {
        var mib: [Int32] = [CTL_KERN, KERN_OSVERSION]
        var size: Int = 0
        sysctl(&mib, 2, nil, &size, nil, 0)

        if size == 0 { return "Unknown" }

        var version = [CChar](repeating: 0, count: size)
        sysctl(&mib, 2, &version, &size, nil, 0)
        return String(cString: version)
    }

    static func getDeviceModelName() -> String? {
        var systemInfo = utsname()
        uname(&systemInfo)
        let machineMirror = Mirror(reflecting: systemInfo.machine)
        let identifier = machineMirror.children.reduce("") { identifier, element in
            guard let value = element.value as? Int8, value != 0 else { return identifier }
            return identifier + String(UnicodeScalar(UInt8(value)))
        }
        return identifier
    }

    private static func localHostName() -> String? {
        // Ask the system directly, because the usual way does a slow network lookup.
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard gethostname(&buffer, buffer.count - 1) == 0, buffer[0] != 0 else {
            return nil
        }
        return String(validatingUTF8: buffer)
    }

    // MARK: - Battery
    static func getBatteryInfo() -> [String: Any] {
        let battery = batterySnapshot()
        return ["action": "battery", "state": battery.powerSource, "level": battery.level]
    }

    // The level is -1 if iOS doesn't know it, for example in the Simulator.
    static func batterySnapshot() -> (level: Int, powerSource: String, status: String) {
        UIDevice.current.isBatteryMonitoringEnabled = true

        let batteryLevel = UIDevice.current.batteryLevel
        let batteryState = UIDevice.current.batteryState

        let powerSource: String
        let status: String
        switch batteryState {
        case .charging:
            (powerSource, status) = ("ac", "charging")
        case .full:
            (powerSource, status) = ("ac", "full")
        case .unplugged:
            (powerSource, status) = ("dc", "unplugged")
        case .unknown:
            (powerSource, status) = ("unknown", "unknown")
        @unknown default:
            (powerSource, status) = ("unknown", "unknown")
        }

        let level = batteryLevel >= 0 ? Int(batteryLevel * 100) : -1

        return (level, powerSource, status)
    }

    // MARK: - Network
    static func getNetworkInfo() -> [String: Any] {
        var interfaces: [String: [[String: Any]]] = [:]

        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0 else { return interfaces }
        guard let firstAddr = ifaddr else { return interfaces }

        defer { freeifaddrs(ifaddr) }

        for ifptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let interface = ifptr.pointee
            guard let address = interface.ifa_addr else { continue }
            let addrFamily = address.pointee.sa_family

            if addrFamily == UInt8(AF_INET) || addrFamily == UInt8(AF_INET6) {
                let name = String(cString: interface.ifa_name)
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))

                getnameinfo(
                    interface.ifa_addr,
                    socklen_t(interface.ifa_addr.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    socklen_t(0),
                    NI_NUMERICHOST)

                let address = String(cString: hostname)

                var info: [String: Any] = [
                    "address": address,
                    "family": addrFamily == UInt8(AF_INET) ? "IPv4" : "IPv6",
                ]

                // Is this connection in use?
                let flags = Int32(interface.ifa_flags)
                if (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING) {
                    info["status"] = "up"
                } else {
                    info["status"] = "down"
                }

                // iOS doesn't share the MAC address, so this is always empty.
                if addrFamily == UInt8(AF_INET) {
                    if let mac = getMACAddress(for: name) {
                        info["mac"] = mac
                    }
                }

                if interfaces[name] == nil {
                    interfaces[name] = []
                }
                interfaces[name]?.append(info)
            }
        }

        return interfaces
    }

    // TODO: iOS never gives out the MAC address, so this can go.
    static func getMACAddress(for interface: String) -> String? {
        let index = if_nametoindex(interface)
        guard index != 0 else { return nil }

        var ifr = ifreq()
        strncpy(&ifr.ifr_name.0, interface, Int(IFNAMSIZ))

        let sock = socket(AF_INET, SOCK_DGRAM, 0)
        guard sock >= 0 else { return nil }
        defer { close(sock) }

        return nil
    }

    // MARK: - Storage
    static func getStorageInfo() -> [[String: Any]] {
        var storageInfo: [[String: Any]] = []

        if let systemAttributes = try? FileManager.default.attributesOfFileSystem(
            forPath: NSHomeDirectory())
        {
            if let totalSize = systemAttributes[.systemSize] as? NSNumber,
                let freeSize = systemAttributes[.systemFreeSize] as? NSNumber
            {

                let info: [String: Any] = [
                    "Caption": "Internal Storage",
                    "Model": "Internal Storage",
                    "Size": totalSize.int64Value,
                    "FreeSpace": freeSize.int64Value,
                    "UsedSpace": max(0, totalSize.int64Value - freeSize.int64Value),
                ]
                storageInfo.append(info)
            }
        }

        return storageInfo
    }

    // MARK: - App Version
    static func getAppInfo() -> [String: Any] {
        let appVersion =
            Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
        let buildNumber = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown"
        let bundleId = Bundle.main.bundleIdentifier ?? "Unknown"

        return [
            "version": appVersion,
            "build": buildNumber,
            "bundleId": bundleId,
        ]
    }

    // MARK: - Console Answers
    // Answers the console commands that only read details. Returns nil for any other command.
    static func consoleResponse(for command: String) -> String? {
        let info: Any
        switch command {
        case "sysinfo": info = getSystemInfo()
        case "storageinfo": info = getStorageInfo()
        case "netinfo": info = getNetworkInfo()
        case "battery":
            let battery = getBatteryInfo()
            if battery["level"] as? Int == -1 {
                return "Battery readings are unavailable."
            }
            info = battery
        default:
            return nil
        }
        guard let data = try? JSONSerialization.data(withJSONObject: info, options: .prettyPrinted)
        else { return "Could not retrieve device information." }
        return String(decoding: data, as: UTF8.self)
    }
}
