# Overview

This page describes how Mesh Agent for iOS works and how its code is organized.

## Project

| Item | Value |
| --- | --- |
| App bundle ID | `com.thedevryan.meshagent.ios` |
| Extension bundle ID | `com.thedevryan.meshagent.ios.BroadcastExtension` |
| App Group | `group.com.thedevryan.meshagent.ios` |
| iOS versions | 15.0 or later, on iPhone and iPad |
| Language | Swift 5, with SwiftUI and UIKit |
| Swift packages | Firebase (push messages) and DeviceKit (model names) |

The current version is in the project settings of the **MeshAgent** and **BroadcastExtension** targets. Both must have the same version and build.

## Main parts

The project has two parts that run separately: the app, and an extension that iOS starts while the screen is shared.

### App

| Part | File | What it does |
| --- | --- | --- |
| App state | `AppState.swift` | Settings, managed settings, connecting and what the screens show |
| Startup and push | `MeshAgentApp.swift` | Starts the app, and receives push messages and notification taps |
| Control channel | `MeshAgent.swift` | The signed-in connection to the server |
| Sessions | `MeshTunnel.swift` | One connection for each files or download session, and screen requests |
| Connection | `WebSocketManager.swift` | Opens connections and sends and receives data |
| Identity | `CertificateManager.swift` | The device's key and certificate |
| Console | `ConsoleHandler.swift` | Commands from MeshCentral's Console tab |
| Notifications | `NotificationManager.swift` | Notifications, alerts and short messages |
| Picture settings | `ScreenCaptureManager.swift` | The quality and size the extension uses |
| Device details | `DeviceInfo.swift` | Model, battery, network and storage |
| Screens | The files in `Views` | Home, QR scanner, settings and sign-in approval |

### Extension

| Part | File | What it does |
| --- | --- | --- |
| Screen sharing | `SampleHandler.swift` | Gets the screen from iOS and sends it to the operator |
| Control channel | `BroadcastAgentConnection.swift` | Stays connected to the server while sharing |
| Connection | `BroadcastWebSocket.swift` | Opens connections and sends and receives data |
| Identity | `BroadcastMeshAuth.swift` | Reads the pairing and identity shared by the app |

### Used by both

| File | What it does |
| --- | --- |
| `MeshServerTrust.swift` | Checks the server's certificate and signature |
| `BroadcastConsoleBridge.swift` | Passes console commands from the extension to the app |
| `MeshIssueCode.swift` | The [error codes](error-codes.md) |
| `SupportLog.swift`, `SupportLogCipher.swift` | The support log and its encryption |

## Connecting

1. The user supplies a pairing link by QR code, `mc://` link or by hand, or an MDM sets it.
2. The app loads its identity from the Keychain, or creates one.
3. The app and server check each other. See [Tunnel authentication](tunnel-authentication.md).
4. The app reports its version, device details, network and battery, then waits for requests.

While connected, the app sends a small message every 30 seconds so the connection isn't closed as idle. Signing in must finish within 10 seconds.

If the connection is lost and **Auto Connect** is on, the app tries again every 10 seconds while it is open. After a manual **Disconnect**, it waits until someone connects again.

iOS pauses apps soon after they leave the screen, so the device goes offline when Mesh Agent is in the background. The exception is screen sharing, when the extension keeps the device connected.

## Sessions

| Session | What it does |
| --- | --- |
| Screen | See [Remote desktop](remote-desktop.md) |
| Files | Lists, uploads, renames and deletes files, and creates folders |
| Download | Sends one file to the operator |

Terminal isn't supported, because iOS has no shell for apps to use.

### Files

An operator only sees the folder picked in **Settings > File Access**. Without one, the viewer gets an error instead of a list.

- The user is asked to accept or deny each file session, unless **Auto-Accept Sessions** is on.
- One answer covers the connections MeshCentral opens for the same session, including its downloads.
- An upload is saved under a temporary name first, so a failed upload doesn't damage the file it replaces.
- Mesh Agent must stay open during a transfer.

### Push messages

Messages arrive through Firebase and Apple's push service. They can carry a [sign-in request](two-factor-authentication.md), a notification, or a request to connect again.

An operator can use **Wake-up** in MeshCentral when the device is offline. iOS doesn't let the app connect by itself, so it shows a notification. Tapping it opens Mesh Agent and connects, even if Auto Connect is off. Requests from a server the app isn't paired with are ignored.

### Console commands

Available from the device's **Console** tab in MeshCentral:

- **On screen:** `alert`, `toast`, `openurl`, `openbrowser`, `uiclose`, `uistate`
- **Device:** `dial`, `flash`, `vibrate`
- **Information:** `battery`, `netinfo`, `storageinfo`, `sysinfo`
- **Agent:** `help`

Only `http` and `https` links are accepted, from the console and from the server. During screen sharing, or when the app is in the background, the user gets a notification to tap instead. `serverlog` is accepted too, but doesn't do anything yet.

While the screen is shared and another app is open, links and calls appear as a notification to tap, which works for one minute. Commands that need Mesh Agent on screen return an error.

## Settings

| Setting | Default | What it does |
| --- | --- | --- |
| Auto Connect | Off | Connects when the app opens, and reconnects while it is open |
| Auto-Accept Sessions | Off | Accepts file sessions without asking. Screen sharing always has to be started on the device. |
| Allow Screen Sharing Sessions | On | Off blocks screen sharing |
| Allow File Sessions | On | Off blocks file sessions |
| File Access | No folder | The folder operators can use |
| Device Name | Asked on first launch | The name shown in MeshCentral, up to 64 characters |

## Managed configuration

An MDM can set these as the managed app configuration for `com.thedevryan.meshagent.ios`. Every key is optional. A setting that is managed is locked in the app.

| Key | Type | What it does |
| --- | --- | --- |
| `ConnectionString` | Text | Pairing link. The user can't change the server. |
| `DeviceName` | Text | Name shown in MeshCentral, up to 64 characters |
| `AutoConnect` | True or false | Auto Connect |
| `AutoAcceptSessions` | True or false | Auto-Accept Sessions |
| `AllowScreenSessions` | True or false | False blocks screen sharing |
| `AllowFileSessions` | True or false | False blocks file sessions |
| `ShowScreenSharingGuideOnLaunch` | True or false | Shows the screen sharing guide when the app opens |

Use real true or false values, such as `<true/>`. Text or numbers are ignored. The app reads the settings when it opens and when they change. Removing a key gives the choice back to the user.

See the [example configuration](managed-configuration-example.xml).

### Testing without an MDM

Run a debug build from Xcode and set a breakpoint on the call to `loadSettings()` inside `AppState.init()`. When it stops, set a key in the debugger, then type `continue`:

```text
expression -l Swift -- { () -> Void in let key = "com.apple.configuration.managed"; var config = UserDefaults.standard.dictionary(forKey: key) ?? [:]; config["AutoConnect"] = true; UserDefaults.standard.set(config, forKey: key) }()
```

Change `AutoConnect` and `true` to test another setting. The values stay until you remove them:

```text
expression -l Swift -- UserDefaults.standard.removeObject(forKey: "com.apple.configuration.managed")
```

## Permissions

| Permission | Why |
| --- | --- |
| Camera | Scan the pairing QR code |
| Local network | Connect to a server on the same network |
| Notifications | Messages and sign-in approval |

iOS asks for notifications when the app first opens, and for the others when they are first needed. Screen sharing has no permission to turn on. iOS shows its own picker each time.

## What is stored on the device

- The device's key and certificate, in the Keychain. A copy of the certificate, without the key, is kept in the app's settings.
- The pairing link, device name, settings and access to the chosen folder, in the app's settings.
- What the extension needs to connect, in the storage it shares with the app.
- Up to 24 hours of [support logs](error-codes.md#support-logs), left out of backups.

There is no database.

## Signing your own build

To run the app under your own Apple Developer account, change these to your own:

1. The team and bundle ID of both targets, in **Signing & Capabilities**. The extension's ID must start with the app's ID.
2. The App Group and keychain group in both `.entitlements` files, and the App Group name in the code. Search for `group.com.thedevryan.meshagent.ios`.
3. `GoogleService-Info.plist`, from your own Firebase project. Your MeshCentral server also has to be able to send push messages to that project.

## Before changing the code

- **Certificate checks** protect the pairing. Read [Tunnel authentication](tunnel-authentication.md) first.
- **The extension** runs separately from the app and gets little memory. The two only share the App Group and the Keychain.
- **Only one of them** may be connected to the server at a time. Test the change over at the start and end of sharing.
- **The device's identity** must not change in an update, or the device appears as a new one in MeshCentral.
- **Test on a real device.** The Simulator can't share the screen, use the camera or behave the same in the background.
