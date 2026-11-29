import BitcoinDevKit
import Foundation

/// Decides whether an Electrum server is on the BLAKE2b chain.
///
/// BDK never validates headers, and the BLAKE2b chain shares addresses and its genesis
/// block with bitcoin, so a bitcoin server would sync without error and show bitcoin
/// balances as XBT. The header at the first BLAKE2b height tells the chains apart: on
/// BLAKE2b it is 164 bytes with Knots' checkpoint hash, on bitcoin it is 80 bytes.
///
/// The hash is computed by the fork's reviewed rust-bitcoin (`decodeHeader`), not here.
public enum ChainCheck {
    /// First BLAKE2b block (Knots `consensus.Blake2bHeight`).
    public static let checkpointHeight: UInt32 = 961_640
    /// Knots `chainparams.cpp` checkpoint for that height.
    public static let checkpointHash = "0000000000000050c1e5f69672f459293be14f46e5a494e7a8c8541396f18eeb"

    public enum Verdict: Equatable, Sendable {
        case blake2b
        case wrongChain(String)
    }

    /// Judges the raw header a server returned for `checkpointHeight`.
    public static func verify(rawHeaderAtCheckpoint raw: Data) -> Verdict {
        let decoded: DecodedHeader
        do {
            decoded = try decodeHeader(raw: raw, height: checkpointHeight)
        } catch {
            return .wrongChain("\(error)")
        }
        guard decoded.size == 164 else {
            return .wrongChain("\(decoded.size) byte header at \(checkpointHeight)")
        }
        let hash = "\(decoded.blockHash)"
        guard hash == checkpointHash else {
            return .wrongChain("block \(checkpointHeight) is \(hash), not the checkpoint")
        }
        return .blake2b
    }
}
