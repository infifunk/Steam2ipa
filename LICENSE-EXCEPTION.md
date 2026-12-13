# Steam2ipa — Third-Party Code Permission, Attribution & Non-Affiliation

**Project:** Steam2ipa  
**Repository:** https://github.com/infifunk/Steam2ipa  
**Upstream project:** [Madeira](https://github.com/willfaust/Madeira)  
**Upstream implementation:** SwiftSteam  
**Primary license:** GNU General Public License v3.0 or later (GPL-3.0-or-later)

## 1. Third-Party Source Code

Steam2ipa incorporates and adapts portions of the native Steam implementation originating from Madeira. The relevant implementation is located in the [SteamCore source directory](https://github.com/infifunk/Steam2ipa/tree/main/Sources/SteamVault/SteamCore).

Relevant source files include:

### Authentication
- [SteamAuthAPI.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Auth/SteamAuthAPI.swift)
- [SteamCredentialAuth.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Auth/SteamCredentialAuth.swift)
- [SteamQRAuth.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Auth/SteamQRAuth.swift)
- [SteamTokenStore.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Auth/SteamTokenStore.swift)

### Content, manifests and depot downloads
- [ContentDecryptor.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Content/ContentDecryptor.swift)
- [DepotDownloader.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Content/DepotDownloader.swift)
- [DepotManifest.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Content/DepotManifest.swift)
- [SteamLANPeer.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Content/SteamLANPeer.swift)

### Steam networking and protocol
- [CMServerList.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Core/CMServerList.swift)
- [LicenseListBox.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Core/LicenseListBox.swift)
- [SteamCMSession.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Core/SteamCMSession.swift)
- [SteamConnection.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Core/SteamConnection.swift)
- [SteamError.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Core/SteamError.swift)
- [SteamMessageCodec.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Core/SteamMessageCodec.swift)
- [SteamProtocol.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Core/SteamProtocol.swift)
- [SteamSession.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Core/SteamSession.swift)

### Library, installation and Steam integration
- [SteamAppInfo.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Library/SteamAppInfo.swift)
- [SteamLibraryFetcher.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/Library/SteamLibraryFetcher.swift)
- [SteamInstall.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/SteamInstall.swift)
- [SteamKeyValues.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/SteamKeyValues.swift)
- [SteamSignIn.swift](https://github.com/infifunk/Steam2ipa/blob/main/Sources/SteamVault/SteamCore/SteamSignIn.swift)

The source files retain their applicable original copyright, SPDX and attribution notices. The list above identifies the relevant files in the current Steam2ipa tree; it does not claim that every line in every file originated in Madeira.

## 2. Permission and Redistribution Acknowledgment

The Steam2ipa maintainer requested permission from CamHawk to use the SwiftSteam code in Madeira's source code. In the supplied written conversation, CamHawk replied:

> "not at all! do what you want!!"

The Steam2ipa maintainer understands this response as permission to use the SwiftSteam implementation for the Steam2ipa project, consistent with the scope of the request. The maintainer also committed to crediting the upstream contributors.

This notice records that permission and the project's understanding of it. It is not a claim that CamHawk individually owns every part of Madeira or can grant rights belonging to other copyright holders. Where code is owned by other contributors or third parties, their applicable licenses and permissions continue to apply.

Subject to those rights and the applicable license terms, Steam2ipa may use, modify, integrate and redistribute the authorized code. Redistribution of GPL-covered material remains subject to GPL-3.0-or-later, including its source-availability, notice-preservation and other applicable requirements.

## 3. Attribution

Steam2ipa acknowledges the Madeira project and the upstream contributors credited by that project, including:

- Jfishin
- 125hz
- CamHawk, for the permission acknowledgment described above

Upstream project: https://github.com/willfaust/Madeira

Original copyright and license notices in source files must be preserved as required by their applicable licenses.

## 4. Licensing of Other Components

The combined derivative Steam2ipa implementation is distributed under GPL-3.0-or-later, subject to applicable third-party licenses and permissions. The full GPL text is provided in [LICENSE](https://github.com/infifunk/Steam2ipa/blob/main/LICENSE).

Other bundled components retain their own license terms. For example, the educational Zstandard decoder retains its BSD notice in [LICENSES/ZSTD-BSD.txt](https://github.com/infifunk/Steam2ipa/blob/main/LICENSES/ZSTD-BSD.txt).

This document does not replace, cancel or silently relicense those third-party terms.

## 5. Steam and Valve Non-Affiliation

Steam2ipa is an independent third-party project. It is not affiliated with, endorsed by, sponsored by, maintained by, or officially associated with Valve Corporation, Steam, Steamworks, or any Valve subsidiary or associated organization.

Steam and Valve names, logos, trademarks and service marks remain the property of their respective owners. Steam2ipa is not an official Steam client or Valve product and does not claim ownership of Steam software, game content or Valve intellectual property.

Steam2ipa interacts with Steam services independently. Users must have the rights and account entitlements required by Steam to access content. This notice does not grant rights to Valve software, Steam services, or any game or downloadable content.

## 6. No Transfer of Ownership

Permission to use or redistribute authorized portions of code does not transfer ownership of Madeira, SwiftSteam, their trademarks, branding, or any other intellectual property. Each copyright holder retains the rights they hold in their respective contributions.

## 7. Project and Permission Record

**Project:** Steam2ipa  
**Maintainer:** infifunk  
**Upstream project:** Madeira  
**Permission acknowledgment:** CamHawk  
**Primary license:** GPL-3.0-or-later

This notice records the provenance and permission information available to the Steam2ipa maintainer. It should be read together with the repository's [LICENSE](https://github.com/infifunk/Steam2ipa/blob/main/LICENSE) and [THIRD_PARTY_NOTICES.md](https://github.com/infifunk/Steam2ipa/blob/main/THIRD_PARTY_NOTICES.md).

---

## Existing Madeira Converter Exception — Apple Metal Shader Converter

The following previously adopted Madeira additional permission is preserved verbatim and separately from the Steam2ipa permission and attribution notice below. Its scope and authority remain as stated in the original text.

# Additional permission for the Apple Metal Shader Converter (GPL-3.0 section 7)

Prepared 2026-09-16 for review. NOT IN EFFECT until the copyright
holder completes the adoption line below. Distribution begins with the first
push to a public remote, not with a release tag, so the line must be
completed BEFORE any public push (the repository's `.githooks/pre-push`
refuses a remote push while this file is a draft; enable it with
`git config core.hooksPath .githooks`). Every copy of this text in the
forks and the runtime follows this adoption. See "Scope and authority" for
what it can and cannot cover.

Adopted on: 2026-09-24
By: Will Faust

Madeira is licensed under the GNU General Public License, version 3 or (at
your option) any later version (see `COPYING`). The following additional
permission applies to the parts of Madeira whose copyright is held by the
Madeira authors (see "Scope and authority"):

### Madeira Converter Exception, version 1 (of 2026-09-16; in effect from the adoption date above)

Additional permission under GNU GPL version 3 section 7.

If you modify this Program, or any covered work, by linking or combining it
with the Apple Metal Shader Converter dynamic library
(libmetalirconverter.dylib, in any version) or with Apple's Metal,
Foundation, CoreGraphics, QuartzCore, UIKit, AppKit and related system
frameworks, or with modified versions of those libraries, the licensors of
this Program grant you additional permission to convey the resulting work.
Corresponding Source for a non-source form of such a combination shall
include the source code for the parts of the Program used in the
combination, but need not include the source code of those Apple libraries.
This permission does not extend to those libraries, which remain subject to
Apple's own licence terms. You may remove this additional permission from
copies you convey, as GPL-3.0 section 7 allows.

## Scope and authority

An additional permission can be attached only by the copyright holder of
the code it covers. It therefore covers, and only covers:

- the Madeira application and tooling in this repository (all commits are
  by the Madeira author; contributions are accepted under `CONTRIBUTING.md`,
  which from this date includes this permission);
- the native Direct3D 12 runtime in `research/madeira-d3d12` (same author;
  its own `LICENSE` file carries the same text);
- the Madeira-authored modifications in the FEX and DXMT forks and in the
  rpmalloc fork under FEX/External (commits by Will Faust), whose
  `LICENSE-MADEIRA.md` files reproduce this permission in full. Upstream
  FEX and DXMT code is MIT and upstream rpmalloc is 0BSD; Ryan Houdek's
  rpmalloc commits are 0BSD; none needs an exception.

It does NOT cover, and nothing here changes:

- upstream Wine code. The Wine fork was relicensed from LGPL-2.1-or-later
  to GPL-3.0-or-later under LGPL section 3, which is irreversible for that
  copy and makes the Wine authors' code GPL-only in that tree; no exception
  can be attached to it by anyone but them. The path being prepared is an
  LGPL branch built from the upstream wine-11.4 baseline with the
  Madeira-authored patches reapplied under LGPL-2.1-or-later, documented in
  `docs/wine-lgpl-provenance.md`;
- the Apple libraries themselves. The converter library is tracked in this
  repository (whether that co-location, or the built app, forms a combined
  work with the GPL code is a question for the legal review, not settled by
  this file) and it is distributed only under Apple's agreement
  (`app/Madeira/d3d12/METAL-SHADER-CONVERTER-AGREEMENT.txt`, section 2.B:
  distribution "for the sole purpose of shader conversion").

This file is a licensing statement by the copyright holder, not legal
advice; the assembled application must be reviewed before public release
(see `docs/LICENSING.md`).
