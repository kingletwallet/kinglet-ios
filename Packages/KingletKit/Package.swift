// swift-tools-version:6.2
//
// KingletKit: the wallet logic of Kinglet, kept out of the app target so it can be
// tested on its own. bdk-swift is built from the BLAKE2b forks by scripts/bootstrap.sh
// into Vendor/ (164 byte headers, unified sighash, CA pinning); BlakeUR is URKit's UR
// code without dependencies, pinned by commit.

import PackageDescription

let package = Package(
    name: "KingletKit",
    defaultLocalization: "en",
    platforms: [.iOS(.v26)],
    products: [
        .library(name: "KingletKit", targets: ["KingletKit"]),
    ],
    dependencies: [
        .package(name: "bdk-swift", path: "../../Vendor/xbt-bdk-ffi/bdk-swift"),
        .package(url: "https://github.com/kingletwallet/blakeur", revision: "bdda1f3b01d0b4f8edd86118f4170748e43d18d2"),
    ],
    targets: [
        .target(
            name: "KingletKit",
            dependencies: [
                .product(name: "BitcoinDevKit", package: "bdk-swift"),
                .product(name: "BlakeUR", package: "BlakeUR"),
            ],
            // The few texts the kit writes into the user's data: a new wallet's name and a
            // cancel's note. Messages to the user are the app's (db-41).
            resources: [.process("Resources/Localizable.xcstrings")]
        ),
        .testTarget(
            name: "KingletKitTests",
            dependencies: ["KingletKit"],
            resources: [
                .copy("Resources/import-vectors.json"),
                .copy("Resources/psbt-korpus.json"),
                .copy("Resources/psbt-korpus-red.json"),
                .copy("Resources/psbt-in-vectors.json"),
                .copy("Resources/tx-in-vectors.json"),
                .copy("Resources/bbqr-vectors.json"),
                .copy("Resources/blake-961640.hex"),
                .copy("Resources/btc-961640.hex"),
                .copy("Resources/regtest-funding-1.hex"),
                .copy("Resources/regtest-funding-2.hex"),
                .copy("Resources/regtest-funding-pkh.hex"),
                .copy("Resources/regtest-funding-shwpkh.hex"),
                .copy("Resources/regtest-funding-tr.hex"),
            ]
        ),
    ]
)
