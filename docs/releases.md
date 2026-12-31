# Releasing Perch

Push to `main`. Changes to Sources, Support, Package.swift, Sparkle.lock or the
build, signing and release scripts trigger [Release](../.github/workflows/release.yml).
Documentation changes skip publishing. Use **Run workflow** on main to ship
a fresh build manually. Pull requests build without secrets.

The release workflow uses its run number N for version 1.1.N and build N+2.
Keep the workflow filename stable to preserve its counter. Each release has a
universal ZIP and a signed appcast. Keep both intact. To roll back a change,
revert it on main so the fix ships with a higher build number.

GitHub restricts the release environment to main. Anyone able to push code
there can ship an update. The signing step uses PERCH_IDENTITY (base64 PKCS#12),
PERCH_PASSWORD and SPARKLE_KEY. Preserve the original keys. Local backups are
in Keychain under “Perch CI backup”. The app is self-signed and unnotarized.
macOS may block the initial download or request permissions again when moving
from a local build. Older versions without Sparkle need one manual install.

The workflows use no external actions. Xcode's version and build number are
checked on the GitHub-hosted macOS runner. Update both workflows when changing
Xcode. [Sparkle.lock](../Sparkle.lock) pins the SDK archive version and SHA-256.
Review upstream changes and verify the digest before updating the lock.
