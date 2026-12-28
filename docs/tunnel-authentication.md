# Tunnel authentication

This page explains how Mesh Agent and the MeshCentral server check each other, and how remote sessions are protected.

## Two kinds of connection

| Connection | Address | Purpose |
| --- | --- | --- |
| Control channel | `wss://<server>/agent.ashx` | Both sides prove who they are, then requests arrive here. |
| Relay tunnel | `wss://<server>/meshrelay.ashx?...` | Opened for one screen, files or download session. |

A tunnel is only ever requested over the control channel after sign-in, so it relies on the trust set up there. Only `wss` addresses are accepted.

The checks are in `MeshServerTrust.swift`. The app and the extension both use it.

## Pairing identity

A device is paired with a link from MeshCentral:

```text
mc://<server>,<server certificate hash>,<device group id>
```

- **Server** is the address the app connects to.
- **Server certificate hash** identifies the server's agent certificate. The app uses it to make sure it reached the right server.
- **Device group id** is the group the device joins.

The app also needs an identity of its own: a 2048-bit RSA key and a self-signed certificate, created the first time it is needed and kept in the Keychain. The extension can read them, so the device keeps the same identity while sharing its screen.

This identity has nothing to do with the certificate used to sign the app itself.

## Server certificates

The app needs two different certificates to be right:

- **The TLS certificate** of the web address. iOS checks it the same way as for any website, so it must be valid and trusted by the device.
- **The agent certificate** of the MeshCentral server. The app checks it against the hash in the pairing link.

A self-signed TLS certificate isn't enough by itself. If your server uses a private certificate authority, install its root certificate on the device, then turn it on in **Settings > General > About > Certificate Trust Settings**. An MDM can install it as trusted. The [private certificate guide](https://thedevryan.net/guides/mesh-agent-ios-private-ca) has the steps.

If iOS rejects the certificate, the app shows Error Code 5.

## Control channel sign-in

1. **Connect.** iOS checks the TLS certificate, and the app records its SHA-384 hash.
2. **App to server (command 1).** The app sends that hash with 48 random bytes, called a nonce.
3. **Server to app (command 1).** The server sends the TLS hash it expects and its own nonce. If the hashes differ, the app stops.
4. **Server to app (command 2).** The server sends its agent certificate and a signature. The app checks that:
   - the certificate matches the hash in the pairing link
   - the signature covers this TLS connection and both nonces
5. **App to server (command 2).** Only now does the app send its own certificate, with a signature over the same values.
6. **App to server (command 3).** The app sends the device name, device group and what it supports.
7. **Server to app (command 4).** The server accepts the device. Normal messages can start.

If a check fails, the app closes the connection and shows Error Code 6. If sign-in takes longer than 10 seconds, it shows Error Code 7.

## How a session starts

The server asks for a tunnel over the control channel:

```json
{
  "action": "msg",
  "type": "tunnel",
  "value": "*/meshrelay.ashx?...",
  "usage": 5,
  "servertlshash": "97eaf674...",
  "userid": "user//admin",
  "username": "admin"
}
```

| Field | Meaning |
| --- | --- |
| `value` | Relay address. It includes a cookie made by the server for this session. |
| `usage` | `2` is screen sharing, `5` is files, `10` is a file download. |
| `servertlshash` | The TLS certificate hash the relay should have. |

## Checking the relay

The relay's TLS certificate is accepted if one of these is true:

- iOS trusts it.
- Its hash is exactly the one in `servertlshash`. If the server didn't send one and the relay has the same address as the control channel, the control channel's certificate is used instead.

After connecting:

1. The relay sends `c` or `cr` once both ends are present.
2. The relay sends the session type, with options if there are any. The app refuses types that are turned off in Settings or by an MDM.
3. For files, the app asks for approval on the device if it is needed. A few early requests are held and run only if the user accepts.
4. The session runs until either side closes it.

A screen session is different: the app saves the relay address, and the extension connects to it once the user starts sharing.

## Handing over while sharing

iOS can pause the app while the screen is shared, so the extension signs in to the control channel with the same identity. The app closes its own connection when it sees this.

The extension keeps a record that it is connected. When sharing ends, or if that record is more than 45 seconds old, the app connects again the next time it is open.

## Security notes

- Don't loosen the certificate checks. The protection comes from iOS's own check, the hash in the pairing link and the signatures together.
- Treat a pairing link as private. It lets a device join your device group.
- A tunnel has no password of its own. It relies on the signed-in control channel, the cookie in the relay address and the certificate check.

## Source files

`MeshServerTrust.swift`, `MeshAgent.swift`, `MeshTunnel.swift`, `CertificateManager.swift`, `BroadcastAgentConnection.swift` and `BroadcastMeshAuth.swift`.
