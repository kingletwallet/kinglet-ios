# Kinglet

Self-custody for Bitcoin XBT. Your keys never touch your phone.

Kinglet is a watch-only wallet coordinator for Bitcoin XBT on the BLAKE2b chain. It shows your balances
and builds your transactions. Your air-gapped signer signs them, and Kinglet sends.

## Receive and send

- **Receive.** Show your address as a QR code, or copy it.
- **Send.** Choose the amount and the fee on your phone. Your air-gapped signer signs, and
  Kinglet sends.

## Split your coins

Kinglet can separate your XBT from your BTC.

## Safe from replay

Your transactions cannot be copied to the SHA256 chain. Kinglet sends a transaction only when
every input is signed with the unified sighash and the transaction is exactly the one you
reviewed.

## No account. No tracking.

No sign-up, no email and no phone number. No analytics and no tracking. We never see your
wallet.

## What you need

- An iPhone with iOS 26 or later.
- An air-gapped signer, such as SeedSigner or Coldcard Q with XBT firmware.
- An Electrum server on a BLAKE2b node, for example Fulcrum on StartOS or Electrs on Umbrel.
  Kinglet checks the header at the fork height and refuses a server on the SHA256 chain.

Want to try it first? Kinglet comes with a demo wallet with made-up XBT. It needs no signer and
no server.

## Status

Coming to the App Store. Try the beta now on [TestFlight](https://testflight.apple.com/join/Ggsg8W88).
Kinglet has not been independently audited and comes with no warranty of any kind.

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

## Website

[kingletwallet.com](https://kingletwallet.com)
