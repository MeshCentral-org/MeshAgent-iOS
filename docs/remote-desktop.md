# Remote desktop

Mesh Agent can show the device's screen to a MeshCentral operator. It is view only, because iOS doesn't let an app control the device.

## Starting a session

1. Mesh Agent is open and connected, and the operator opens the desktop in MeshCentral.
2. The request appears on the home screen, and as a notification.
3. The user taps **Start Screen Sharing**.
4. iOS shows its picker. The user selects **Mesh Agent** and taps **Start Broadcast**.
5. After a short countdown, the operator sees the whole screen, including other apps.

iOS requires steps 3 and 4 every time. No setting or MDM can skip them, and **Auto-Accept Sessions** doesn't change that.

**View Screen Sharing Guide** in Settings shows these steps on the device. An MDM can show the guide each time the app opens.

To turn a request down, swipe the session to the left and tap **Reject**.

## Stopping

The user can stop at any time with **Stop Screen Sharing** in Mesh Agent, or with iOS's own recording control. Sharing also stops when the operator closes the viewer.

## While sharing

- The user can leave Mesh Agent and open other apps. Sharing continues.
- iOS can pause Mesh Agent in the background, so the extension keeps the device connected to MeshCentral instead. The app connects again once sharing has ended and it is open.
- One request can be open at a time. Another is ignored until the first one ends.
- Everything on the screen is visible, including notifications. Turn on a Focus to hide them.

## How the picture is sent

1. iOS gives the extension each new picture of the screen.
2. The extension skips it if the last one is still being sent, so a slow connection shows fewer pictures instead of falling behind.
3. It turns the picture to match the way the device is held, shrinks it so the longest side is at most 1280 pixels, then compresses it as JPEG.
4. It sends the whole picture straight to the operator's session. If the device was rotated, the viewer gets the new size first.

The limit is 30 pictures a second. The app sets the quality and size. The viewer's own quality settings aren't used.

## iOS limits

- **View only.** Taps, typing and the clipboard aren't supported, even with an MDM.
- **No unattended access.** Someone has to start sharing on the device.
- **The app must be open** to receive a request. iOS disconnects it soon after it leaves the screen.
- **Protected content is hidden.** Some video apps and password fields don't appear in the picture.
- **No sound.** The device's audio and microphone aren't shared.
- **No remote shell.** MeshCentral's Terminal isn't supported.

## If it doesn't work

- **Error Code 1:** sharing was started without a request from an operator. Open the desktop in MeshCentral first.
- **Error Code 8:** **Allow Screen Sharing Sessions** is off.
- Look up any other code in [Error codes](error-codes.md).

## Summary

| Feature | Supported |
| --- | --- |
| View the whole screen | Yes, after the user starts sharing |
| Keep sharing in other apps | Yes |
| Rotation | Yes |
| Tap, swipe and type | No |
| Clipboard | No |
| View with nobody at the device | No |
| Protected content | No |
| Sound | No |

## Source files

`SampleHandler.swift`, `BroadcastAgentConnection.swift`, `BroadcastWebSocket.swift`, `BroadcastMeshAuth.swift`, `ScreenCaptureManager.swift`, `MeshTunnel.swift` and `MainView.swift`.
