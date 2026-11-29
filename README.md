# Kinglet

A watch-only wallet for Bitcoin BLAKE2b (XBT) on iOS. It never holds a private key: it
builds transactions, shows them to your signer as QR codes and sends them once signed.

## Building

`scripts/bootstrap.sh` builds bdk-swift from the BLAKE2b forks into `Vendor/`, then
`xcodegen generate` writes the Xcode project.

## License

SPDX-License-Identifier: MIT OR Apache-2.0

Copyright (c) 2026 Neralo AB. Licensed under either of the [Apache License, Version 2.0](LICENSE-APACHE)
or the [MIT license](LICENSE-MIT), at your option.

The MIT and Apache-2.0 licenses do not cover the name Kinglet, the Kinglet logo or the app icon. Neralo AB keeps all rights to them. Forks must use another name and icon. See [BRAND.md](BRAND.md).

The app's Licenses screen lists everything it is built from with its license
(`App/Resources/Licenses.json`, written by `scripts/licenses.py` from the build).

Its texts are in String Catalogs (`App/Resources/Localizable.xcstrings`, `InfoPlist.xcstrings`,
and KingletKit's own for a new wallet's name and a cancel's note). `scripts/strings.sh`
brings them in line with the code after texts change; CI fails when they differ.
