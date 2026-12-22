# Third-party notices

## Native Steam implementation

Steam2ipa's native Steam authentication, Steam CM session, owned-library, depot-download,
manifest and content-decoding components in `Sources/Steam2ipa/SteamCore/` are derived
from the SwiftSteam implementation in [willfaust/Madeira](https://github.com/willfaust/Madeira),
which credits Jfishin and 125hz. Source files retain their SPDX and copyright headers.
They are distributed under GPL-3.0-or-later, with the Madeira Converter Exception where
stated in the source. Steam2ipa uses a separate Keychain service identifier and disables
Madeira's optional local-PC peer-transfer path.

Relevant upstream documentation:
- [Steam sign-in](https://github.com/willfaust/Madeira/blob/main/docs/STEAM_SIGNIN.md)
- [Steam library and downloads](https://github.com/willfaust/Madeira/blob/main/docs/STEAM_LIBRARY.md)
- [Licensing audit](https://github.com/willfaust/Madeira/blob/main/THIRD-PARTY-NOTICES.md)

The upstream provenance documentation records camhawk’s permission to use the Steam
module in Madeira. Steam2ipa preserves the upstream attribution and license notices.
This notice is not legal advice.

## Zstandard educational decoder

`Sources/Steam2ipa/SteamCore/Content/zstd_edu.c` is the educational Zstandard decoder
from Meta Platforms, distributed under the BSD-3-Clause option. See
[LICENSES/ZSTD-BSD.txt](LICENSES/ZSTD-BSD.txt).

## Apple system frameworks

Foundation, SwiftUI, UIKit, Security, CoreImage, OSLog, Compression, and Network are
supplied by Apple and remain subject to Apple's applicable platform terms.

## Steam and game content

Steam2ipa is not affiliated with Valve. Steam, Fallout, and Fallout 4 are trademarks
or property of their respective owners. Steam2ipa does not include game content,
Steam credentials, or Valve binaries.

## Steam Workshop engine

The Workshop bridge in `ios-engine/bridge.go` is adapted from ModShelf by shplash and is licensed under GPL-3.0-only; see `ios-engine/LICENSE`. The Workshop download library is `github.com/shplash/go-steam`, licensed under MIT; see the dependency and attribution details in `ios-engine/THIRD_PARTY_NOTICES.md`.
