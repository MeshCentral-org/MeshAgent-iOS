import Foundation

// Saves the picture settings that the screen sharing extension uses. The extension captures the screen
// and sends it.
enum ScreenCaptureManager {

    // MARK: - Picture Settings
    private static let quality = 10  // 1 to 100. Low, to keep pictures small.
    private static let scalingLevel = 1024  // 1024 is full size.
    private static let frameRateInterval: TimeInterval = 1.0 / 30.0  // 30 pictures a second at most.
    private static let maxStreamDimension = 0  // 0 uses the extension's own limit.

    // MARK: - Sharing the Settings With the Extension
    static func saveSettingsToAppGroup() {
        guard let sharedDefaults = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios")
        else {
            print("ScreenCapture: ❌ Failed to access App Group")
            return
        }

        sharedDefaults.set(quality, forKey: "compressionLevel")
        sharedDefaults.set(scalingLevel, forKey: "scalingLevel")
        sharedDefaults.set(frameRateInterval, forKey: "frameRateInterval")
        sharedDefaults.set(maxStreamDimension, forKey: "maxStreamDimension")
    }
}
