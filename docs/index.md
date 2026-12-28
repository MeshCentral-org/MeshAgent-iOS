# Mesh Agent for iOS

Mesh Agent connects an iPhone or iPad to your own [MeshCentral](https://github.com/MeshCentral-org/MeshCentral) server, so you can support it remotely. You can view the screen, transfer files, check device details and approve MeshCentral sign-ins.

It is a native iOS app, separate from the agent used on Windows, Linux, macOS and FreeBSD.

## Get Mesh Agent

- [Install it from the App Store](https://apps.apple.com/app/mesh-agent/id6757406184)
- [View the source code](https://github.com/MeshCentral-org/MeshAgent-iOSSource)

You need iOS or iPadOS 15.0 or later and a MeshCentral server the device can reach, with a certificate it trusts.

To pair a device, scan the QR code from MeshCentral, open an `mc://` pairing link, or enter the link by hand. The [README](https://github.com/MeshCentral-org/MeshAgent-iOSSource#getting-started) has the steps.

## What it can do

- Share the screen with an operator, view only.
- Browse, upload, download, rename and delete files in one folder the user picks.
- Approve or deny MeshCentral two-factor sign-ins.
- Show messages and open links sent by an operator.
- Report device, network, storage and battery details.
- Take its settings from an MDM.
- Export encrypted logs for support.

Someone has to start screen sharing on the device every time. File sessions ask first, unless **Auto-Accept Sessions** is on.

## Documentation

- [Overview](overview.md): how the app is built, its settings, permissions and managed configuration.
- [Remote desktop](remote-desktop.md): screen sharing and the limits iOS sets.
- [Tunnel authentication](tunnel-authentication.md): how the app and server check each other, and how sessions are protected.
- [Two-factor sign-in](two-factor-authentication.md): how push approval works.
- [Error codes](error-codes.md): what each code means, and how to export support logs.
- [Creating a release](releasing.md): versions, tags, the App Store and GitHub Actions.

## Guides

- [Pair an iPhone or iPad](https://thedevryan.net/guides/pair-mesh-agent-iphone-ipad)
- [Transfer files](https://thedevryan.net/guides/mesh-agent-ios-file-transfer)
- [When screen sharing disconnects](https://thedevryan.net/guides/mesh-agent-ios-screen-sharing-disconnects)
- [Use a private certificate authority](https://thedevryan.net/guides/mesh-agent-ios-private-ca)
- [Report a problem](https://thedevryan.net/guides/report-mesh-agent-ios-issues)

## Links

- [Mesh Agent for iOS on GitHub](https://github.com/MeshCentral-org/MeshAgent-iOSSource)
- [MeshCentral website](https://meshcentral.com)
- [MeshCentral on GitHub](https://github.com/MeshCentral-org/MeshCentral)
- [MeshCentral on Reddit](https://www.reddit.com/r/MeshCentral/)
