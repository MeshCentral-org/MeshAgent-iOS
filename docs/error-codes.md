# Error codes

The app, and the message iOS shows when sharing stops, use these codes.

| Code | Meaning | What to try |
| --- | --- | --- |
| Error Code 1 | Screen sharing was started without a request from an operator. | Open the desktop in MeshCentral first, then start sharing. |
| Error Code 2 | iOS couldn't start capturing the screen. | Try again. If it keeps happening, restart the device. |
| Error Code 3 | The session closed or failed before it was ready. | Ask the operator to open the session again. |
| Error Code 4 | A running session lost its connection. | Check the network, then start again. |
| Error Code 5 | The server's TLS certificate wasn't accepted. | Check that it is valid and [trusted on the device](tunnel-authentication.md#server-certificates). |
| Error Code 6 | The app couldn't verify the MeshCentral server. | Pair again with a new QR code from the server. |
| Error Code 7 | Connecting or signing in took too long. | Check the network and that the server is running. |
| Error Code 8 | Screen sharing or file sessions are turned off. | Turn them on in Settings, or ask whoever manages the device. |
| Error Code 9 | The connection to the server failed or closed, or its address is wrong. | Check the network and the address in **Server Configuration**. |
| Error Code 10 | Screen capture was unavailable or busy. | Stop any other recording or screen mirroring. |
| Error Code 11 | Permission to capture the screen was denied. | Try again and allow it. |

**Stream Ended** isn't an error. The session just finished.

There is a longer [error code guide](https://thedevryan.net/guides/mesh-agent-ios-error-codes) too.

## Support logs

The app keeps a log of connection and session events, which helps to find out what went wrong.

1. In Settings, tap **App Version** five times to show **Support Logs**.
2. Tap **Export Recent Logs** and check the dates it covers.
3. Tap **Share Encrypted Log** and send the `.meshlogs` file to support.

The export contains device details, server and session addresses, and connection events with their times and errors. Session addresses include the temporary cookie MeshCentral makes for them, so send a log only to support. It doesn't contain pairing links, notification tokens, file names, file contents or console commands.

The log covers up to 24 hours and uses at most 1 MiB. Exports are encrypted, so only the holder of the support key can read them.

**Check Local Network Permission** is in the same place. It tells you if iOS is blocking the app from reaching a server on the same network.

### For maintainers

Exports are opened with the Mesh Agent Support Viewer on a Mac, using the private key that matches the public key in `SupportLog.swift`. Keep the private key out of the repository and backed up. After changing the public key, keep the old private key for logs from older versions.

## Reporting a problem

[Open an issue](https://github.com/MeshCentral-org/MeshAgent-iOS/issues) with:

- the error code
- your Mesh Agent and iOS versions, and the MeshCentral version if you know it
- what you were doing when it happened

Issues are public, so leave out pairing links, server addresses and logs.
