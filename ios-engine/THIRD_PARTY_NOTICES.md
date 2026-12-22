# Workshop engine third-party notices

The iOS bridge in this directory is adapted from [ModShelf](https://github.com/shplash/ModShelf), Copyright (C) 2026 shplash, and is licensed under GPL-3.0-only. The bridge has been modified for Steam2ipa's Keychain-backed Steam session. See LICENSE.

The Workshop download implementation is provided by [shplash/go-steam](https://github.com/shplash/go-steam), licensed under the MIT License. Its dependency is pinned in go.mod. The MIT license is available at https://github.com/shplash/go-steam/blob/main/LICENSE.

The Go engine is built from source in GitHub Actions with gomobile; the generated XCFramework is not committed.
