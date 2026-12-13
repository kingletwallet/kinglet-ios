# Kinglet: guide for agents

Kinglet is an iOS wallet for the BLAKE2b fork of Bitcoin (XBT). It never holds a
private key and never signs: it builds a PSBT, shows it as an animated QR code to an air-gapped
signer (SeedSigner as `ur:crypto-psbt`, Coldcard Q as BBQr; both privkeyio builds), scans the
answer back, verifies it and broadcasts.
In user-facing text "watch-only" names only a wallet imported without key origin, which
Kinglet shows but cannot send from. Kinglet itself is called a wallet.
Real money is at stake on two chains that share addresses, so correctness rules below override
convenience.

## Swift and SwiftUI conventions

Follow the conventions in twostraws/SwiftAgents `AGENTS.md` at commit
`70132f3d11561f45ccfab8823bb3d26bbe470b2f`
(https://github.com/twostraws/SwiftAgents/blob/70132f3d11561f45ccfab8823bb3d26bbe470b2f/AGENTS.md):
iOS 26+, Swift 6.2 with strict concurrency, SwiftUI with `@Observable`, modern Foundation and
`FormatStyle`, no GCD, Swift Testing for unit tests. That file has no license, so it is linked
rather than copied. Deliberate deviations for this project:

- **Third-party code.** `BitcoinDevKit` (our local bdk-swift build, with patches for 164 byte
  BLAKE2b headers, unified sighash and CA pinning) and `BlakeUR` (URKit's UR code, vendored
  without dependencies) are approved. Ask before adding anything else, and never add a
  dependency to the PSBT, key or network path without review.
- **UIKit** is allowed where SwiftUI has no equivalent, e.g. the camera preview
  (`AVCaptureVideoPreviewLayer` in a `UIViewRepresentable`).

## Building

1. `scripts/bootstrap.sh`: clones the bdk-ffi fork at the commit pinned in the script into
   `Vendor/` (not committed) and builds bdk-swift from it (about 5 minutes). The fork's
   `Cargo.toml` pins the rust-bitcoin, rust-miniscript and electrum-client forks by commit,
   its `Cargo.lock` the rest. Needs Xcode, rustup and git.
2. `xcodegen generate`, then build the `Kinglet` scheme.

To upgrade a dependency: move its commit in the fork (or in `bootstrap.sh`, or BlakeUR's
`revision:` in `Packages/KingletKit/Package.swift`), rerun `bootstrap.sh`, and let the
tests decide.

## Layout

- `project.yml` is the source of truth for the Xcode project; run `xcodegen generate` after
  changing it. `Kinglet.xcodeproj` and `App/Info.plist` are generated and not committed.
- `Packages/KingletKit`: all wallet logic, testable without the app. Tests run on an iOS
  simulator or device (`xcodebuild test -scheme KingletKit -destination ...`); the bdk-swift
  xcframework has no macOS slice.
- `App/`: the SwiftUI app, kept thin.

## Rules that protect funds

- **Never call signing APIs** in BDK (`Wallet.sign`, `sighash_msg`); the signing path is not
  patched for unified sighash. The app does not sign.
- **Finalize with `PSBTFinalizer.finalizeAndVerify`** (`finalize()` then `extractTxVerified()`).
  `finalize()` alone lets an already finalized, tampered PSBT through.
- **SeedSigner returns a trimmed PSBT** (only the unsigned tx, `partial_sigs`, `sighash_type`, or
  `final_scriptwitness` for taproot). Combine it with the app's own PSBT before finalizing.
- **Coldcard returns the final transaction** (one QR of hex below 920 bytes, BBQr type T
  above). Its scriptSigs and witnesses go into the app's own PSBT as final fields
  (`PSBTFinals`), and from there it is the PSBT path (`SignedPSBT.verify(transaction:)`).
  Never broadcast a signer's transaction without that. BBQr to the Q is Base32 without zlib,
  split exactly as the Q splits (`blake-bdk/bbqr`, the Q's own `bbqr.py`).
- **Replay protection is checked, never assumed.** Only call a transaction replay protected when
  every input's signature carries the opt-in bit (`0x20`, e.g. `0x21`). A valid `0x01`
  signature still verifies and is still replayable to bitcoin. Never claim protection against
  a future split of BLAKE2b: the unified sighash tag carries no chain ID.
- **Verify the chain before syncing.** BDK never validates headers. The header at height
  961640 must be 164 bytes with Knots' checkpoint hash
  `0000000000000050c1e5f69672f459293be14f46e5a494e7a8c8541396f18eeb`; otherwise refuse with a
  clear error. Electrum protocol 1.4 or later. Read `blockchain.block.headers` by the form of the answer: a
  concatenated run of 80 and 164 byte headers is walked by bit 31 of each version, whatever
  version was negotiated (electrs answers 1.4, electrs-pruned 1.8, both concatenated).
- **TLS:** pin the user's CA (`ElectrumClient(..., caCertificate:)`); never ship
  `validateDomain: false`. Plain `tcp://` only to a v3 `.onion` address (`ServerTrust.onion`):
  never to anything else, on any network.
- **Coinbase outputs** are spendable only from depth `tip + 1 - height >= L`, the rule Knots
  v29.4.3 relays by (`CoinbaseMaturityPolicy`, `Coin.coinbaseMaturity(height:)`): L = 6480
  below height 979919, 25920 from there on. Unknown depth means locked. Never rely on BDK's
  100 block constant or `Wallet.balance()`. After RDTS expiry (1 September 2027) Knots needs
  only 100 for rewards it no longer covers; the app keeps 25920 until what follows RDTS is
  decided, because it can never unlock too early.
- **A pinned server can still lie or be broken.** Everything it sends is input, like a QR
  code. No trapping conversion (`UInt64(double)`, `UInt32(height)`) on a server's number.
  `Wallet.applyUpdate` in our bdk-ffi refuses what no valid chain can hold (outputs or a
  balance above 21 million XBT, a tip from height 500 000 000) before it is stored, because a
  stored value that panics repeats at every start. It cannot tell a believable lie: the app
  trusts the user's server about history and fees. `HostileServerTests` with
  `scripts/hostile-server.py` is the check; add a scenario for each new thing read from the
  server.
- **Fees:** no hard-coded floor; suggest the server's `estimatefee(6)` with its `relayfee` as
  the minimum. Node operators set their own minimum relay fee (one reportedly runs 100 sat/vB,
  per Discord and unchecked), while the user's node relays and miners confirm 1 sat/vB.
- **No secrets in the repo, logs or test output:** no xpubs, descriptors with keys, seeds or
  addresses of real wallets.
- QR input comes from a camera and is hostile: decode through `QRTransport`/BlakeUR, which
  rejects malformed parts instead of trapping.

## Verification

`ScenarioTests` drives random sends, speed ups, cancels and reorgs against Knots regtest and
compares the wallet with the node after every step (needs `blake-bdk/scenario/regtest-electrum.py`;
not in CI). `FuzzTests` damages everything that comes in from outside; `KINGLET_FUZZ_ROUNDS` runs
it longer.

Every change that touches PSBTs, QR, TLS or chain handling gets a failing check first and a
passing one after (red before green), with an oracle that is not this code: Bitcoin Knots,
the user's own nodes, the PSBT corpus, or SeedSigner's own code. Comments in code are in
English.
