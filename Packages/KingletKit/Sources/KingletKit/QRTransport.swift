import BlakeUR
import Foundation

/// PSBTs over animated QR codes as `ur:crypto-psbt`, the only PSBT format SeedSigner
/// exports (privkeyio v0.8.7-unified-sighash.6, `UrPsbtQrEncoder`).
public enum QRTransport {
    /// SeedSigner's fragment sizes for its LOW, MEDIUM and HIGH QR density.
    public static let fragmentSizes = (low: 10, medium: 30, high: 120)

    public enum Failure: Error, Equatable {
        case incomplete
        case notAPSBT(String)
    }

    /// An encoder that yields the QR part strings to display, upper-cased for the denser
    /// QR alphanumeric mode, as SeedSigner displays them.
    public static func encoder(for psbt: Data, maxFragmentLen: Int = fragmentSizes.medium) throws -> UREncoder {
        UREncoder(try UR.cryptoPSBT(psbt), maxFragmentLen: maxFragmentLen)
    }

    /// Feeds scanned parts in order until the PSBT is complete.
    public static func decodePSBT<S: Sequence<String>>(parts: S) throws(Failure) -> Data {
        let decoder = URDecoder()
        for part in parts where decoder.result == nil {
            decoder.receivePart(part)
        }
        switch decoder.result {
        case nil:
            throw .incomplete
        case .failure(let error)?:
            throw .notAPSBT("\(error)")
        case .success(let ur)?:
            do {
                return try ur.cryptoPSBTData()
            } catch {
                throw .notAPSBT("\(error)")
            }
        }
    }
}

/// What a signer hands back: SeedSigner a trimmed PSBT, Coldcard the final transaction
/// (or a PSBT when it could not finalize).
public enum SignerAnswer: Equatable, Sendable {
    case psbt(Data)
    case transaction(Data)
}

/// Reads the signer's answer from the camera, one frame at a time: an animated
/// `ur:crypto-psbt` (SeedSigner), BBQr of type P or T, or one QR of upper-case hex
/// (Coldcard, below 920 bytes; cc-firmware shared/auth.py). Other codes are ignored; a code
/// of another kind, or one that does not decode, is reported and scanning starts over.
public final class PSBTScanner {
    public enum State: Equatable {
        case scanning(progress: Double?)
        case done(SignerAnswer)
    }

    public enum Problem: Error, Equatable {
        /// A QR code, but not a signed transaction (e.g. a wallet export or an address).
        case notAPSBT
        case corruptQR
    }

    public private(set) var state = State.scanning(progress: nil)
    public private(set) var problem: Problem?

    private var decoder = URDecoder()
    private var joiner = BBQrJoiner()

    /// The smallest transaction is 60 bytes; shorter hex is something else.
    static let minHexLength = 120

    public init() {}

    @discardableResult
    public func receive(_ frame: String) -> State {
        guard case .scanning = state else { return state }
        if BBQrJoiner.looksLike(frame) {
            receiveBBQr(frame)
            return state
        }
        if let bytes = Self.hex(frame) {
            problem = nil
            let magic = Data([0x70, 0x73, 0x62, 0x74, 0xff])
            state = .done(bytes.starts(with: magic) ? .psbt(bytes) : .transaction(bytes))
            return state
        }
        let lowered = frame.lowercased()
        guard lowered.hasPrefix("ur:") else { return state }
        guard lowered.hasPrefix("ur:crypto-psbt/") else {
            problem = .notAPSBT
            return state
        }
        // A part that does not parse is dropped by the decoder; the next one may.
        guard decoder.receivePart(frame) else { return state }
        problem = nil
        switch decoder.result {
        case nil:
            state = .scanning(progress: decoder.estimatedPercentComplete)
        case .failure?:
            restart(.corruptQR)
        case .success(let ur)?:
            do {
                state = .done(.psbt(try ur.cryptoPSBTData()))
            } catch {
                restart(.corruptQR)
            }
        }
        return state
    }

    private func receiveBBQr(_ frame: String) {
        var outcome: BBQrJoiner.Outcome
        do {
            outcome = try joiner.add(frame)
        } catch .otherSeries {
            // The signer was asked to show something else: start over with this frame.
            joiner = BBQrJoiner()
            guard let first = try? joiner.add(frame) else { return }
            outcome = first
        } catch {
            // A broken frame is skipped; the frames read so far are kept.
            problem = .corruptQR
            return
        }
        switch outcome {
        case .incomplete(let received, let total):
            problem = nil
            state = .scanning(progress: Double(received) / Double(total))
        case .complete("P", let data):
            problem = nil
            state = .done(.psbt(data))
        case .complete("T", let data):
            problem = nil
            state = .done(.transaction(data))
        case .complete:
            joiner = BBQrJoiner()
            problem = .notAPSBT
            state = .scanning(progress: nil)
        }
    }

    /// Hex as Coldcard shows a transaction: digits and A to F (either case), whole bytes.
    static func hex(_ frame: String) -> Data? {
        let chars = Array(frame.utf8)
        guard chars.count >= minHexLength, chars.count % 2 == 0, chars.count <= BBQrJoiner.maxFrameLength else { return nil }
        var out = Data(capacity: chars.count / 2)
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let hi = nibble(chars[i]), let lo = nibble(chars[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
        }
        return out
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x30...0x39: c - 0x30
        case 0x41...0x46: c - 0x41 + 10
        case 0x61...0x66: c - 0x61 + 10
        default: nil
        }
    }

    private func restart(_ problem: Problem) {
        self.problem = problem
        decoder = URDecoder()
        state = .scanning(progress: nil)
    }
}
