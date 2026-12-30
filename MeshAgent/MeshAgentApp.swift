//  Copyright © 2026 MeshCentral. All rights reserved.

import Combine
import SwiftUI
import UserNotifications
import FirebaseCore
import FirebaseMessaging

// MARK: - App
// Starts the app and reacts when it opens or closes.
@main
struct MeshAgentApp: App {
    @StateObject private var appState = AppState.shared
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Environment(\.scenePhase) var scenePhase

    init() {
        SupportLog.shared.record(.appStarted)
        // Push messages arrive through Firebase.
        FirebaseApp.configure()
        print("🔥 Firebase configured")
        SupportLog.shared.record(.firebaseConfigured)
        
        // Save the picture settings now, so they are ready before sharing starts.
        ScreenCaptureManager.saveSettingsToAppGroup()

        // Ask for permission to show notifications.
        NotificationManager.shared.requestAuthorization()
    }

    var body: some Scene {
        WindowGroup {
            SplashScreenWrapper {
                ContentView()
                    .environmentObject(appState)
                    .onAppear {
                        // Connect if Auto Connect is on.
                        if appState.autoConnect && !appState.userDisconnected
                            && appState.serverLink != nil
                        {
                            appState.connectAgent()
                        }
                    }
                    .onValueChange(of: scenePhase) { newPhase in
                        if newPhase != .active {
                            appState.clearBroadcastConsolePresence()
                        }
                        if newPhase == .background {
                            // The extension keeps sharing in the background, so leave it running.
                            print("App: Scene phase changed to background")
                            appState.isInBackground = true
                        } else if newPhase == .active {
                            appState.isInBackground = false
                            appState.refreshManagedConfiguration()
                            appState.checkBroadcastStatus()
                        }
                    }
                    // An MDM can change the settings while the app is open.
                    .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
                        .receive(on: DispatchQueue.main)) { _ in
                        appState.refreshManagedConfiguration()
                    }
            }
        }
    }
}

// MARK: - Push Messages and Notifications
class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate, MessagingDelegate {

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {

        // Show notifications while the app is open.
        UNUserNotificationCenter.current().delegate = self
        
        // Get the push token from Firebase.
        Messaging.messaging().delegate = self
        
        // Ask Apple for push messages.
        application.registerForRemoteNotifications()
        
        // The app was opened from a notification.
        if let notification = launchOptions?[.remoteNotification] as? [AnyHashable: Any] {
            print("App launched from a notification")
            // Give the app a moment to load first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.handleNotificationPayload(notification)
            }
        }

        return true
    }
    
    private func handleNotificationPayload(_ userInfo: [AnyHashable: Any]) {
        // Sign-in request
        if let urlString = userInfo["url"] as? String,
           urlString.lowercased().hasPrefix("2fa://") {
            AppState.shared.handle2FAUrlString(urlString)
        }
    }

    // MARK: - Closing the App
    func applicationWillTerminate(_ application: UIApplication) {
        print("AppDelegate: Application will terminate - stopping extensions")
        stopAllExtensions()
    }
    
    func applicationDidEnterBackground(_ application: UIApplication) {
        print("AppDelegate: Application entered background")
    }
    
    private func stopAllExtensions() {
        // Close the connection.
        AppState.shared.meshAgent?.stop(reason: "App terminating")
        AppState.shared.meshAgent = nil
        
        // Tell the extension to stop sharing.
        if let sharedDefaults = UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios") {
            sharedDefaults.set(true, forKey: "broadcastKillSwitch")
        }
    }

    // MARK: - Push Token
    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        // Firebase needs Apple's token to deliver messages.
        Messaging.messaging().apnsToken = deviceToken
        SupportLog.shared.record(.applePushRegistered)
        print("📱 Forwarded APNs token to Firebase")
    }
    
    func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        guard let fcmToken = fcmToken else { return }
        
        print("Firebase push token received")
        SupportLog.shared.record(.firebasePushReady)
        AppState.shared.pushToken = fcmToken
        
        // The server needs the new token.
        AppState.shared.meshAgent?.sendCoreInfo()
    }

    func application(
        _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        SupportLog.shared.record(.applePushRegistrationFailed)
        print("❌ Failed to register for remote notifications: \(error.localizedDescription)")
    }
    
    // MARK: - Incoming Push Messages
    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        // Sign-in request
        if let urlString = userInfo["url"] as? String,
           urlString.lowercased().hasPrefix("2fa://") {
            DispatchQueue.main.async {
                AppState.shared.handle2FAUrlString(urlString)
            }
        }
        
        completionHandler(.newData)
    }

    // The app is open.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler:
            @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let userInfo = notification.request.content.userInfo
        
        // Show the sign-in request right away.
        if let urlString = userInfo["url"] as? String,
           urlString.lowercased().hasPrefix("2fa://") {
            DispatchQueue.main.async {
                AppState.shared.handle2FAUrlString(urlString)
            }
        }
        
        // Don't ask the user to connect if we already are, or if another server is asking.
        if userInfo["wake"] != nil,
            !AppState.shared.isWakeRequest(userInfo) || AppState.shared.displayedConnectionState == .connected
        {
            completionHandler([])
            return
        }

        // Show the notification too.
        completionHandler([.banner, .sound, .badge])
    }

    // The user tapped a notification.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let request = response.notification.request
        let userInfo = request.content.userInfo

        // A link or call the operator asked for during a share. It only works for a minute.
        if request.trigger == nil || request.trigger is UNTimeIntervalNotificationTrigger,
            response.actionIdentifier == UNNotificationDefaultActionIdentifier,
            let command = userInfo["broadcastCommand"] as? String,
            let value = userInfo["broadcastValue"] as? String,
            let requestID = userInfo["broadcastRequestID"] as? String,
            let expiresAt = userInfo["broadcastActionExpiresAt"] as? Double,
            expiresAt >= ProcessInfo.processInfo.systemUptime,
            UserDefaults(suiteName: "group.com.thedevryan.meshagent.ios")?
                .dictionary(forKey: "broadcastRelayRequest")?["id"] as? String == requestID,
            let url = ConsoleCommand.allowedURL(value, command: command)
        {
            DispatchQueue.main.async { UIApplication.shared.open(url) }
            completionHandler()
            return
        }

        // An operator wants this device to connect again.
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
            userInfo["wake"] != nil
        {
            DispatchQueue.main.async {
                if AppState.shared.isWakeRequest(userInfo) { AppState.shared.acceptWakeRequest() }
            }
            completionHandler()
            return
        }

        if let urlString = userInfo["url"] as? String {
            if urlString.lowercased().hasPrefix("2fa://") {
                DispatchQueue.main.async {
                    AppState.shared.handle2FAUrlString(urlString)
                }
            } else if urlString.lowercased().hasPrefix("http://")
                || urlString.lowercased().hasPrefix("https://")
            {
                if let url = URL(string: urlString) {
                    UIApplication.shared.open(url)
                }
            }
        }
        
        completionHandler()
    }

}
