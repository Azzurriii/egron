# Releasing

Official builds update themselves with [Sparkle](https://sparkle-project.org). The app reads its feed from
`https://github.com/Azzurriii/egron/releases/latest/download/appcast.xml`, so **every release must attach an
`appcast.xml`** and must be published as the latest release (not a draft or pre-release). Otherwise update checks
fail with a missing feed.

Sparkle's tools come with the package. After Xcode has resolved packages they are in
`~/Library/Developer/Xcode/DerivedData/Egron-*/SourcePackages/artifacts/sparkle/Sparkle/bin`
(or `build/DerivedData/SourcePackages/...` when building with `-derivedDataPath build/DerivedData`).

```bash
SPARKLE_BIN=$(dirname "$(find ~/Library/Developer/Xcode/DerivedData build/DerivedData -path '*sparkle/Sparkle/bin/generate_appcast' 2>/dev/null | head -1)")
```

## One time: the update signing key

1. Run `"$SPARKLE_BIN/generate_keys"`. It stores a private EdDSA key in your login keychain and prints the public key.
2. Put the public key in `App/Egron.xcconfig` as `EGRON_UPDATE_PUBLIC_KEY`. Until it is set, the updater stays off.
3. Back up the private key: `"$SPARKLE_BIN/generate_keys" -x egron-sparkle-private.key`, then store that file
   somewhere safe (a password manager) and delete the local copy. If the key is lost, installed copies can no
   longer verify updates, and users have to download the next version by hand.

## Every release

1. Raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in the project. Sparkle compares the build number
   (`CFBundleVersion`), so it must always go up. Replace `Resources/GeoIP/dbip-country-lite.mmdb` and
   `dbip-asn-lite.mmdb` with this month's DB-IP releases if they are older. The filter decides country rules with the
   country file, which is updated only with releases.
2. Archive, export with Developer ID, build `Egron-<version>.dmg`, notarize and staple it. Do this before the next
   step: the update signature covers the DMG's exact bytes, and stapling changes them.
3. Put the DMG alone in a new folder, optionally with release notes named `Egron-<version>.html` (an HTML fragment,
   no `<html>` or `<body>`):

   ```bash
   mkdir -p build/updates/1.3 && cp build/Egron-1.3.dmg build/updates/1.3/
   ```

4. Generate the appcast. It signs the DMG with the key from your keychain and writes `appcast.xml` next to it:

   ```bash
   "$SPARKLE_BIN/generate_appcast" --download-url-prefix "https://github.com/Azzurriii/egron/releases/download/v1.3/" --link "https://getegron.com" build/updates/1.3
   ```

   Sparkle only offers the newest item, so an appcast with just this release is enough.

5. Publish the release with the DMG, its checksum and the appcast:

   ```bash
   gh release create v1.3 build/updates/1.3/Egron-1.3.dmg build/updates/1.3/appcast.xml build/Egron-1.3.dmg.sha256 --title "Egron 1.3"
   ```

6. Check the live feed shows the new version:

   ```bash
   curl -sL https://github.com/Azzurriii/egron/releases/latest/download/appcast.xml | grep -E "sparkle:(shortVersionString|version)"
   ```

## Homebrew

The [cask](https://formulae.brew.sh/cask/egron) needs no step here. Homebrew checks this repository's tags every
3 hours and updates the cask by itself. The cask pins the SHA-256 of the DMG on the GitHub Release, so never replace a
published DMG with a different build: `brew install` would fail with a checksum mismatch. Release a new version instead.

## Filter extension

The updated app replaces the running filter extension on its next launch (`NetworkExtensionBackend` answers
`.replace`), so the app and its extension always come from the same build.

## Command line tool

Build the **Egron App** scheme. Its executable is `EgronApp` so the bundled `egron` can coexist on case-insensitive
volumes. The Swift package products are `EgronApp` and `egron`. Only the Xcode app includes the signed tool,
launch agent, manual and completion file.

Before creating the DMG, check the Developer ID export. The app and tool must have the same team and distinct
identifiers (`io.egron.app` and `io.egron.cli` for official builds). The agent label and Mach service must both
use `io.egron.cli.rendezvous` with the appropriate prefix for that team.

```bash
app=build/export/Egron.app
tool="$app/Contents/MacOS/egron"
codesign --verify --deep --strict --verbose=2 "$app"
codesign -dv --verbose=2 "$app"
codesign -dv --verbose=2 "$tool"
plutil -p "$app/Contents/Library/LaunchAgents/EgronCLI.plist"
test -s "$app/Contents/Resources/egron.1" && test -s "$app/Contents/Resources/_egron"
"$tool" --help
```

On a test Mac, run the exported app from `/Applications/Egron.app`. Choose **Settings › General › Install Command Line Tool**,
approve background access if prompted, and repeat the install to check idempotence. Verify `/usr/local/bin/egron status --json`
with Egron running and closed. With the app closed, a valid mode change must exit 4 and leave the mode unchanged.
Reopen the app and check an authorized change appears in the UI, then restore the previous mode. Repeat after
updating from an older build and follow [uninstall instructions](../UNINSTALL.md) to clean up.
