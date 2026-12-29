# Releasing Aras

Both schemes produce Aras.app with the same bundle ID, sandbox and CloudKit container. Install one channel at a time. Increment the project-level CURRENT_PROJECT_VERSION in both configurations for each new build. Set MARKETING_VERSION for the user-facing version. The existing exports used build 1.

## Mac App Store

```sh
Release/release.sh archive
Release/release.sh app-store
```

The Aras scheme uses the App Store for updates. Upload the verified package in `.build/release/AppStore/` to App Store Connect separately.

## Direct download

ArasDirect links Sparkle. Its public key is pinned in Direct-Info.plist. Keep a secure backup of the matching private key in the login Keychain under account `com.faizmokh.aras`. Restore that key on a replacement build Mac before releasing. Never commit or publish the private key.

Set up a notarytool Keychain profile named `aras-notary` if needed, or set NOTARY_PROFILE to an existing profile.

```sh
Release/release.sh archive-direct
Release/release.sh direct
```

The direct command exports with Developer ID, submits to Apple for notarization, staples the ticket and generates a signed update enclosure. It does not publish anything.

Create a GitHub release in [faizmokh/aras](https://github.com/faizmokh/aras/releases) from the intended commit. Use the exact tag `build-<build>` where the number is CFBundleVersion. Attach both files from `.build/release/updates/build-<build>/` before marking the release as latest. For example, build 2 uses tag `build-2`, `Aras-2.zip` and `appcast.xml`. Leave the ZIP unchanged after signing.

Sparkle reads [the latest release’s appcast](https://github.com/faizmokh/aras/releases/latest/download/appcast.xml). Each feed points to its own tag’s ZIP. Keep the repository public and include an appcast in every release marked latest.

When macOS asks for Keychain access, allow Sparkle’s generate_appcast to use the Aras key. If signing was cancelled after notarization, run `Release/release.sh appcast` to retry with the existing ZIP.

Test on a Mac with an older Sparkle-enabled direct build in Applications. Choose **Aras → Check for Updates…**, install, and verify the new build after relaunch. Users of a pre-Sparkle download must install the first Sparkle build manually.

Both archive and export commands accept `--register` to allow Xcode to update provisioning. Review the account changes described in release.sh first.

## Homebrew

The direct release and appcast retry commands also generate `aras.rb` beside the ZIP. Upload only the ZIP and appcast to the GitHub release. After making that release latest, run this from the build Mac with GitHub CLI authenticated for write access to the tap.

```sh
Release/release.sh publish-cask
```

This checks the latest release tag and GitHub’s SHA-256 digest against the local ZIP, then commits `Casks/aras.rb` to [faizmokh/homebrew-tap](https://github.com/faizmokh/homebrew-tap). The cask version combines the marketing version and build number. For a local preview, run `Release/cask.sh .build/release/updates/build-2/Aras-2.zip` with the appropriate build number.

Once published, install with the following command.

```sh
brew install --cask faizmokh/tap/aras
```

Sparkle handles automatic updates. To force a Homebrew upgrade check, run `brew upgrade --cask --greedy faizmokh/tap/aras`. Do not install over a Mac App Store copy.
