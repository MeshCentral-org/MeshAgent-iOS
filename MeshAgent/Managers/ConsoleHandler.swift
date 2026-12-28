import Foundation
import UIKit
import AVFoundation

// Runs commands from the device's Console tab in MeshCentral.
class ConsoleHandler {
    static let shared = ConsoleHandler()
    
    private init() {}
    
    // MARK: - Running a Command
    func processCommand(_ commandLine: String, sessionId: String, agent: MeshAgent) {
        if let response = response(to: commandLine) {
            agent.sendConsoleResponse(response, sessionId: sessionId)
        }
    }

    func response(to commandLine: String) -> String? {
        let args = ConsoleCommand.arguments(commandLine)
        guard !args.isEmpty else { return nil }

        let command = args[0].lowercased()
        if let diagnostic = DeviceInfo.consoleResponse(for: command) { return diagnostic }
        var response: String?
        
        switch command {
        case "help":
            response = ConsoleCommand.helpText
            
        case "alert":
            response = handleAlert(args: args)
            
        case "toast":
            response = handleToast(args: args)
            
        case "openbrowser":
            response = handleOpenBrowser(args: args)
            
        case "openurl":
            response = handleOpenURL(args: args)
            
        case "dial":
            response = handleDial(args: args)
            
        case "uistate":
            response = handleUIState()
            
        case "uiclose":
            response = handleUIClose()
            
        case "serverlog":
            response = handleServerLog(args: args)
            
        case "vibrate":
            response = handleVibrate(args: args)
            
        case "flash":
            response = handleFlash(args: args)
            
        default:
            response = "Unknown command \"\(command)\", type \"help\" for command list."
        }
        
        return response
    }

    // MARK: - Messages
    private func handleAlert(args: [String]) -> String {
        guard args.count >= 2 else {
            return "Usage:\n  alert \"Message\" \"Title\""
        }
        
        let message = args[1]
        let title = args.count > 2 ? args[2] : "Alert"
        
        // Show it in the app and as a notification.
        NotificationManager.shared.showAlert(title: title, message: message)
        NotificationManager.shared.showNotification(title: title, body: message)
        return "Ok"
    }
    
    private func handleToast(args: [String]) -> String {
        guard args.count >= 2 else {
            return "Usage:\n  toast \"Message\""
        }
        
        NotificationManager.shared.showToast(message: args[1])
        return "Ok"
    }
    
    // MARK: - Links and Calls
    private func handleOpenBrowser(args: [String]) -> String {
        guard args.count >= 2 else {
            return "Usage:\n  openbrowser \"url\""
        }
        
        let urlString = args[1]
        guard urlString.hasPrefix("http://") || urlString.hasPrefix("https://") else {
            return "URL must start with http:// or https://"
        }
        
        guard let url = URL(string: urlString) else {
            return "Invalid URL"
        }
        
        DispatchQueue.main.async {
            UIApplication.shared.open(url)
        }
        
        return "Ok"
    }
    
    private func handleOpenURL(args: [String]) -> String {
        guard args.count >= 2 else {
            return "Usage:\n  openurl \"url\""
        }
        
        let urlString = args[1]
        guard urlString.hasPrefix("http://") || urlString.hasPrefix("https://") else {
            return "URL must start with http:// or https://"
        }
        
        guard let url = URL(string: urlString) else {
            return "Invalid URL"
        }
        
        DispatchQueue.main.async {
            UIApplication.shared.open(url)
        }
        
        return "Ok"
    }
    
    private func handleDial(args: [String]) -> String {
        guard args.count >= 2 else {
            return "Usage:\n  dial [phonenumber]"
        }
        
        let phoneNumber = args[1]
        guard let url = URL(string: "tel://\(phoneNumber)") else {
            return "Invalid phone number"
        }
        
        DispatchQueue.main.async {
            UIApplication.shared.open(url)
        }
        
        return "Ok"
    }
    
    // MARK: - The Open Screen
    private func handleUIState() -> String {
        let screen = AppState.shared.currentScreen
        switch screen {
        case .main:
            return "Application is at main screen"
        case .scanner:
            return "Application is at QR code scanner screen"
        case .webView:
            return "Application is at browser screen"
        case .auth:
            return "Application is at authentication screen"
        case .settings:
            return "Application is at settings screen"
        }
    }
    
    private func handleUIClose() -> String {
        if AppState.shared.currentScreen == .main {
            return "Application is already at main screen"
        }
        
        DispatchQueue.main.async {
            AppState.shared.navigateToMain()
        }
        
        return "Ok"
    }
    
    // MARK: - Server Log
    private func handleServerLog(args: [String]) -> String {
        guard args.count >= 2 else {
            return "Usage:\n  serverlog \"event\""
        }
        
        // TODO: this answers Ok but doesn't send anything to the server yet.
        return "Ok"
    }
    
    // MARK: - Vibrate and Flash
    // iOS picks how long the vibration lasts, so the number is only checked.
    private func handleVibrate(args: [String]) -> String {
        guard args.count >= 2 else {
            return "Usage:\n  vibrate [milliseconds]"
        }
        
        guard let duration = Int(args[1]), duration > 0, duration <= 10000 else {
            return "Value must be between 1 and 10000"
        }
        
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
        
        return "Ok"
    }
    
    private func handleFlash(args: [String]) -> String {
        guard args.count >= 2 else {
            return "Usage:\n  flash [milliseconds]"
        }
        
        guard let duration = Double(args[1]), duration > 0, duration <= 10000 else {
            return "Value must be between 1 and 10000"
        }
        
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else {
            return "Flash not available"
        }
        
        do {
            try device.lockForConfiguration()
            device.torchMode = .on
            
            DispatchQueue.main.asyncAfter(deadline: .now() + duration / 1000.0) {
                try? device.lockForConfiguration()
                device.torchMode = .off
                device.unlockForConfiguration()
            }
            
            device.unlockForConfiguration()
            return "Ok"
        } catch {
            return "Flash error"
        }
    }
}
