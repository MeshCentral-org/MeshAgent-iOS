# Two-factor sign-in

Mesh Agent can approve a MeshCentral login. The server sends a push notification, the app shows a code, and the user approves or denies it.

The app doesn't create one-time passwords. The code is there to compare with the one on the MeshCentral login page.

## What you need

- The device is paired with the server.
- The server is set up to send push notifications to the app.
- Notifications are allowed for Mesh Agent in iOS Settings.

## How it works

1. Someone logs in to MeshCentral and chooses push approval.
2. The server sends a push message with a `2fa://` address, through Firebase and Apple's push service.
3. The user taps the notification. If the app is already open, the request appears by itself.
4. The app shows the code after **User:**, with **Approve** and **Deny**. It connects to the server if it isn't connected.
5. The answer goes back over the signed-in control channel, not through Firebase.

Approve only if the code matches the one on the login page. Deny any login you don't recognize.

## Registering the device

The app gets a token from Firebase and sends it to the server after signing in:

```json
{
  "action": "coreinfo",
  "value": "iOS Agent v<version>",
  "caps": 13,
  "pmt": "<Firebase token>"
}
```

If Firebase changes the token, the app sends the new one straight away, or when it next connects.

## The request

The code comes from the `code` part of the address, which is Base64 text. The app returns the full address unchanged with its answer:

```json
{
  "action": "2faauth",
  "url": "<the original 2fa:// address>",
  "approved": true
}
```

`approved` is `false` for **Deny**. **Cancel** closes the screen without an answer.

The app has no time limit of its own. The server decides how long a request stays valid.

## Security notes

- The app doesn't ask for Face ID or a passcode before **Approve**. Use a passcode on any device that approves logins.
- The push message isn't signed by the server. The app relies on Firebase, and sends the answer only to the paired server it has verified.
- Only one request is kept. A newer one replaces it.

## Source files

`MeshAgentApp.swift`, `AppState.swift`, `AuthView.swift` and `MeshAgent.swift`.
