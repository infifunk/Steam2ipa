# Steam2ipa

<p align="center">
  <strong>An iOS-native Steam library content downloader.</strong><br>
  Browse your Steam library and download Steam-authorized game files to your iPhone or iPad.
</p>

<p align="center">
  <a href="https://github.com/infifunk/Steam2ipa/releases/latest">Latest Release</a> ·
  <a href="https://infifunk.github.io/Steam2ipa/">Website</a> ·
  <a href="https://github.com/infifunk/Steam2ipa/issues">Report an Issue</a>
</p>

> **Steam2ipa downloads game files. It does not run PC games, emulate Windows, use JIT, or convert games into native iOS apps.**

## Current release

**v0.2.19 (rebrand build)** · [Latest released IPA (v0.2.18)](https://github.com/infifunk/Steam2ipa/releases/download/v0.2.18/SteamVault-0.2.18.ipa) · [Release notes](https://github.com/infifunk/Steam2ipa/releases/tag/v0.2.18) · [Full changelog](https://github.com/infifunk/Steam2ipa/compare/v0.2.17...v0.2.18) · [All releases](https://github.com/infifunk/Steam2ipa/releases)

The published IPA is unsigned and must be signed with a compatible method before installation. The app identity now uses `com.infifunk.steam2ipa`; users moving from the legacy `com.infifunk.steamvault` build must install it as a new app and sign in again. Local files and Keychain credentials are not migrated between bundle identifiers.

## Features

- **Steam library:** QR or account sign-in, Steam Guard, Keychain-backed tokens, and account-owned app discovery.
- **Downloads:** Steam depot downloads with DLC selection, progress reporting, pause/resume, retries, and integrity checks.
- **Storage:** Browse and manage downloaded game files, review storage usage, and export game folders as verified ZIP archives.
- **ZIP Validator:** Compare ZIP contents with installed files and Steam depot manifest data without extracting or modifying the archive.
- **Appearance:** Light, Dark, and System modes; Steam, Xbox, and animated PlayStation 3 Amethyst themes; Old UI and New UI navigation.
- **Diagnostics:** Optional logs and a draggable debug overlay showing CPU usage, physical memory, and thermal state (Nominal, Warm, Hot).

Steam access is governed by the signed-in account's licenses and depot authorization. Selecting DLC does not grant ownership or bypass Steam checks.

## Platform and limitations

- **Minimum:** iOS 17.0.
- **Current download target:** Windows game content.
- macOS/Linux depot selection is not implemented.
- Steam2ipa stores game files; it does not launch them.
- Background execution is controlled by iOS and cannot be guaranteed indefinitely. Live Activities may not work when running inside LiveContainer.
- A successful CI build verifies compilation and packaging, not Steam sign-in or a completed download. Those require device testing with an account that owns the content.

## Installation

1. Download the [latest IPA](https://github.com/infifunk/Steam2ipa/releases/latest).
2. Sign it using a compatible signing method.
3. Install it on your iPhone or iPad.
4. Sign in and choose a supported game.

Downloads are stored in **On My iPhone/iPad → Steam2ipa → Downloads**.

## Build from source

Requirements: macOS, Xcode, XcodeGen, and the iOS 17 SDK or later.

```sh
brew install xcodegen
xcodegen generate

xcodebuild \
  -project Steam2ipa.xcodeproj \
  -scheme Steam2ipa \
  -sdk iphonesimulator \
  -configuration Debug \
  CODE_SIGNING_ALLOWED=NO \
  build
```

To create an unsigned device archive:

```sh
xcodebuild \
  -project Steam2ipa.xcodeproj \
  -scheme Steam2ipa \
  -sdk iphoneos \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath Steam2ipa.xcarchive \
  CODE_SIGNING_ALLOWED=NO \
  archive
```

The **Steam2ipa iOS Build** GitHub Actions workflow is manually triggered. It builds the simulator app, archives the device app, packages an unsigned IPA, and uploads a workflow artifact. The separate **Steam2ipa Source Recovery** workflow restores source from a selected release tag.

## Security

- Authentication is performed directly with Steam.
- Passwords are not saved; access and refresh tokens are stored in the iOS Keychain.
- Credentials and tokens must never be committed or included in logs.
- Downloads are restricted by Steam account entitlements and depot authorization.
- The optional local-PC peer-transfer path is disabled.

## Credits and licensing

Steam authentication, session, library, and depot components are derived from the SwiftSteam implementation in [willfaust/Madeira](https://github.com/willfaust/Madeira), which credits Jfishin and 125hz. Original SPDX and copyright notices are retained.

Steam2ipa is distributed under **GPL-3.0-or-later**. See [LICENSE](LICENSE), [LICENSE-EXCEPTION.md](LICENSE-EXCEPTION.md), [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), and [LICENSES/ZSTD-BSD.txt](LICENSES/ZSTD-BSD.txt).

The Steam2ipa name, logo, app icon, and official identity identify the upstream project. Forks should use their own branding; see [TRADEMARKS.md](TRADEMARKS.md).

Steam2ipa is independent and is not affiliated with Valve. Steam and game trademarks and content belong to their respective owners.
