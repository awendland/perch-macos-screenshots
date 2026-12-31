# Releasing Perch

Run these commands on the release Mac. Keep its Perch signing identity and
the Sparkle private key for `com.alexwendland.perch` in Keychain. Back up
both securely. Losing the Sparkle key can require a manual reinstall.

1. Increase both `CFBundleShortVersionString` and the integer `CFBundleVersion`
   in [Info.plist](../Support/Info.plist). Sparkle compares build numbers.
2. Commit and push the changes. Run `./release.sh` to build a universal app
   and verify the signed archive and feed locally in `build/release`.
3. Run `./release.sh --publish` to rebuild and publish a GitHub Release
   with the GitHub CLI. Keep both assets together on the latest release.
   Editing the signed XML or replacing the ZIP invalidates its signature.
4. On a Mac running an older updater-enabled build, choose **Check for Updates…**
   and confirm that Perch relaunches on the new build.

Older builds without Sparkle need one manual install. The default build uses
a local signing certificate and isn't notarized. macOS may block a first
download or ask for screenshot permissions again when the signing identity
changes. Building with `./install.sh` also installs the updater.

Only publish trusted builds. The public update feed points every installation
at this repository, including builds made locally. For a fork, change the
feed URL, repository, bundle identifier and public key before distributing.
