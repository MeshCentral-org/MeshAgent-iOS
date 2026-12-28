# Creating a release

Each version has its own branch, a tag for every build submitted to the App Store, and a GitHub release once it is live.

## 1. Set the version

Create a branch named after the version, such as `1.0.8`, from the latest one. Then open the project in Xcode and set **Version** and **Build** under **General > Identity**, for both targets:

- **MeshAgent**
- **BroadcastExtension**

Both must be the same, or the App Store refuses the upload and the **Release** workflow stops.

- **Version** is what users see.
- **Build** must go up with every upload of the same version. It can start again at 1 for a new version.

## 2. Write the release notes

Add `release-notes/<version>.md`, for example `release-notes/1.0.8.md`. GitHub uses it for the release. If the file is missing, the notes are made from the commits.

## 3. Test

There are no unit tests, so install a release build on a real iPhone or iPad and check at least:

- pairing by QR code, by hand and from an `mc://` link
- updating from the App Store version, without the device appearing twice in MeshCentral
- losing and getting back the network, with Auto Connect on
- screen sharing: start, open other apps, rotate, stop, and connect again afterwards
- files: list, upload, download, rename, new folder and delete
- two-factor notifications, with the app open and closed
- refusing each request and permission

Test on the oldest and newest iOS versions you can, and on an iPad.

## 4. Submit to the App Store

1. In Xcode, choose **Any iOS Device** and then **Product > Archive**.
2. In the Organizer, choose **Distribute App** and upload it to App Store Connect.
3. Test it with TestFlight, then submit it for review.
4. Tag the commit you uploaded as `v<version>-<build>`:

```bash
git tag v1.0.8-1
git push origin v1.0.8-1
```

Don't move a tag after you push it. If you change something, raise the build and tag the new one.

## 5. Publish on GitHub

When the version is live on the App Store, merge its branch into `main` and push. The **Release** workflow then:

1. Reads the version and build from the Xcode project.
2. Stops there if that version and build already has a release.
3. Creates the release, using the tag from step 4. If the tag doesn't exist, it is created.

You can also start the workflow by hand from the **Actions** tab, on `main`.

No app file is attached, because iOS only installs apps from the App Store or TestFlight.

## Pull requests

The **Pull request** workflow builds the app and the extension on a Mac at GitHub, without signing. It never sees a signing certificate.

GitHub counts Mac minutes at a higher rate than Linux ones in private repositories. Public repositories can use them for free.

## This website

These pages are in the `docs` folder. To publish them, open **Settings > Pages** on GitHub, choose **Deploy from a branch**, then select `main` and `/docs`. GitHub updates the site after each push to `main`.
