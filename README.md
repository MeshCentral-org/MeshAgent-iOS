# Mesh Agent for iOS

Mesh Agent connects an iPhone or iPad to your own [MeshCentral](https://github.com/MeshCentral-org/MeshCentral) server, so you can support it remotely. It is separate from the agent used on Windows, Linux, macOS and FreeBSD.

[Get it on the App Store](https://apps.apple.com/app/mesh-agent/id6757406184) · [Documentation](docs/index.md)

## Features

- **Screen sharing**, view only, started by the person using the device
- **Files:** browse, upload, download, rename and delete in one folder you choose
- **Sign-in approval** for MeshCentral two-factor login, if your server sends push notifications
- **Console commands**, such as messages, web links and vibrate
- **Device details**, such as battery, storage and network
- **Managed configuration** for setting devices up with an MDM
- **Encrypted support logs** you can export when something goes wrong

Nobody can see the screen until someone starts sharing on the device. File sessions ask first, unless **Auto-Accept Sessions** is on.

iOS doesn't let an app control the device or stay connected in the background, so remote touch, typing and unattended access aren't possible. See [iOS limits](docs/remote-desktop.md#ios-limits).

## Requirements

- iOS or iPadOS 15.0 or later.
- A MeshCentral server the device can reach over `wss`, with a certificate the device trusts. A private certificate authority must be [trusted on the device](docs/tunnel-authentication.md#server-certificates) first.

## Getting started

1. Install Mesh Agent from the link above and open it. Choose the name the device should have in MeshCentral.
2. In MeshCentral, open the device group, choose **Add Agent**, then set **Operating System** to **Mobile device** to show the QR code.
3. In the app, tap **Scan QR Code**. You can also use **Manual Entry** to enter the pairing link.
4. Tap **Connect** if the app doesn't connect by itself. The device appears in your device group.

To connect whenever the app is opened, turn on **Auto Connect** in Settings. To use file sessions, pick a folder with **Choose Folder…** in Settings.

### Sharing the screen

1. The operator opens the desktop in MeshCentral.
2. On the device, open Mesh Agent and tap **Start Screen Sharing**.
3. Select **Mesh Agent** in the iOS picker, then tap **Start Broadcast**.

### Pairing from a message

An `mc://` link opens the app and asks before it connects. For a link in an email or message, put the whole pairing link inside `mc://pair?link=`, URL-encoded:

```js
const shareLink = 'mc://pair?link=' + encodeURIComponent(pairingLink);
```

## Managed devices

See [the example configuration](docs/managed-configuration-example.xml) for every setting, and [Managed configuration](docs/overview.md#managed-configuration) for what each one does.

## Building

You need a Mac with Xcode 26 or later. Open `MeshAgent.xcodeproj`, choose the **MeshAgent** scheme and run it. Xcode downloads the Swift packages the first time.

To check that it builds without signing:

```bash
xcodebuild -project MeshAgent.xcodeproj -scheme MeshAgent -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

Running on a real device needs an Apple Developer account. If you use your own, see [Signing your own build](docs/overview.md#signing-your-own-build). The camera, push messages and screen sharing need a real device, not the Simulator.

Every pull request is built automatically. There are no unit tests yet.

## Contributing

Bug fixes, features and translations are welcome. For anything large, [open an issue](https://github.com/MeshCentral-org/MeshAgent-iOSSource/issues) first so we can agree on it.

**Please don't open pull requests against `main`.** It only holds released versions. Work for the next release happens in a branch named after its version, such as `1.0.9`.

1. Fork this repository. Untick **Copy the `main` branch only**, so you get the version branches too.
2. Create your own branch from the [newest version branch](https://github.com/MeshCentral-org/MeshAgent-iOSSource/branches).
3. Make your change. Keep each pull request to one fix or feature.
4. Check that it [builds](#building) and try the change on a real device if you can.
5. Open a pull request and set **base** to that same version branch. GitHub picks `main` by default, so check this before you submit.

In the pull request, say what changed, why, and which device and system version you tested on. Add screenshots if the screens look different.

Leave the version number and release notes as they are. They are updated when a release is prepared. Never include signing keys, passwords or pairing links.

If you picked `main` by mistake, use **Edit** next to the pull request title to change the base branch.

## Releases

Pushing a new version to `main` creates a GitHub release, tagged `v<version>-<build>`. Its notes come from `release-notes/<version>.md`. The app itself is only available from the App Store. See [Creating a release](docs/releasing.md).

## Help

Look up a code in [Error codes](docs/error-codes.md), or [report a problem](https://github.com/MeshCentral-org/MeshAgent-iOS/issues).

## License

[Apache License 2.0](LICENSE)
