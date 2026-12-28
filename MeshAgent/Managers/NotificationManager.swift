import Foundation
import UIKit
import UserNotifications

// Shows notifications, alerts and short pop-up messages.
class NotificationManager {
    static let shared = NotificationManager()

    private init() {}

    // MARK: - Notification Permission
    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) {
            granted, error in
            if granted {
                print("Notification authorization granted")
                SupportLog.shared.record(.notificationPermissionGranted)
            } else if let error = error {
                SupportLog.shared.record(.notificationPermissionRequestFailed)
                print("Notification authorization error: \(error)")
            } else {
                SupportLog.shared.record(.notificationPermissionDenied)
            }
        }
    }

    func checkAuthorizationStatus(completion: @escaping (Bool) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            completion(settings.authorizationStatus == .authorized)
        }
    }

    // MARK: - Notifications
    func showNotification(title: String, body: String, url: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        if let url = url {
            content.userInfo = ["url": url]
        }

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil  // Show it now
        )

        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                print("Failed to show notification: \(error)")
            }
        }
    }

    // MARK: - Alerts and Pop-Ups
    func showAlert(title: String, message: String) {
        DispatchQueue.main.async {
            guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                let rootViewController = windowScene.windows.first?.rootViewController
            else {
                return
            }

            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))

            rootViewController.present(alert, animated: true)
        }
    }

    func showToast(message: String) {
        DispatchQueue.main.async {
            guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                let window = windowScene.windows.first
            else {
                return
            }

            let toastLabel = UILabel()
            toastLabel.backgroundColor = UIColor.black.withAlphaComponent(0.8)
            toastLabel.textColor = .white
            toastLabel.textAlignment = .center
            toastLabel.font = UIFont.systemFont(ofSize: 14)
            toastLabel.text = message
            toastLabel.alpha = 0
            toastLabel.layer.cornerRadius = 10
            toastLabel.clipsToBounds = true
            toastLabel.numberOfLines = 0

            let maxWidth = window.frame.width - 40
            let size = toastLabel.sizeThatFits(
                CGSize(width: maxWidth, height: CGFloat.greatestFiniteMagnitude))
            toastLabel.frame = CGRect(
                x: (window.frame.width - size.width - 20) / 2,
                y: window.frame.height - 150,
                width: size.width + 20,
                height: size.height + 20
            )

            window.addSubview(toastLabel)

            UIView.animate(
                withDuration: 0.3,
                animations: {
                    toastLabel.alpha = 1.0
                }
            ) { _ in
                UIView.animate(
                    withDuration: 0.3, delay: 2.0, options: .curveEaseOut,
                    animations: {
                        toastLabel.alpha = 0.0
                    }
                ) { _ in
                    toastLabel.removeFromSuperview()
                }
            }
        }
    }

    // MARK: - Sign-In Request
    func show2FARequest(username: String, completion: @escaping (Bool) -> Void) {
        DispatchQueue.main.async {
            guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                let rootViewController = windowScene.windows.first?.rootViewController
            else {
                completion(false)
                return
            }

            let alert = UIAlertController(
                title: "Two-Factor Authentication",
                message: "\(username) is requesting authentication. Approve?",
                preferredStyle: .alert
            )

            alert.addAction(
                UIAlertAction(title: "Approve", style: .default) { _ in
                    completion(true)
                })

            alert.addAction(
                UIAlertAction(title: "Deny", style: .cancel) { _ in
                    completion(false)
                })

            rootViewController.present(alert, animated: true)
        }
    }

    // MARK: - Connection Status
    func showConnectionNotification(connected: Bool) {
        let title = connected ? "Connected" : "Disconnected"
        let body = connected ? "Connected to MeshCentral server" : "Disconnected from server"

        showNotification(title: title, body: body)
    }
}
