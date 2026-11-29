import Compression
import Foundation

/// Splits a file into BBQr frames for a Coldcard's camera: Base32 (encoding 2), uncompressed,
/// split as the Q splits its own (cc-firmware shared/bbqr.py `calc_num_qr`): every part but
/// the last holds the same whole number of 5 byte groups, and the parts are evened out so
/// the last is not a runt. Zlib (Z) is left out: the Q inflates with a 1 KiB window, which
/// Apple's encoder does not promise.
public enum BBQr {
    public enum Failure: Error, Equatable {
        case tooLarge
    }

    /// Characters per QR code for low, medium and high density: QR version 10, 15 and 25 in
    /// alphanumeric mode at error correction L. 15 and 25 are the Q's own sizes for codes it
    /// shows.
    public static let capacity = (low: 395, medium: 758, high: 1853)

    /// `maxChars` is the most characters one QR code may hold, header included.
    public static func frames(fileType: Character, data: Data, maxChars: Int) throws(Failure) -> [String] {
        let text = base32(data)
        let cap = maxChars - 8
        guard cap >= 8, !data.isEmpty else { throw .tooLarge }
        let level: Int
        let count: Int
        if text.count <= cap {
            (count, level) = (1, text.count)
        } else {
            let cap2 = cap - cap % 8
            var need = (text.count + cap2 - 1) / cap2
            if text.count > (need - 1) * cap2 + cap { need += 1 }
            var even = (text.count + need - 1) / need
            if even % 8 != 0 { even += 8 - even % 8 }
            (count, level) = ((text.count + even - 1) / even, even)
        }
        guard count < 36 * 36 else { throw .tooLarge }
        let chars = Array(text)
        return (0..<count).map { i in
            "B$2\(fileType)" + base36(count) + base36(i) + String(chars[(i * level)..<min(chars.count, (i + 1) * level)])
        }
    }

    private static func base36(_ n: Int) -> String {
        let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return String([digits[n / 36], digits[n % 36]])
    }

    /// RFC 4648 Base32 without padding.
    static func base32(_ data: Data) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var out = ""
        out.reserveCapacity((data.count * 8 + 4) / 5)
        var buffer: UInt32 = 0, bits = 0
        for byte in data {
            buffer = buffer << 8 | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(alphabet[Int(buffer >> UInt32(bits) & 0x1f)])
            }
            buffer &= (1 << UInt32(bits)) - 1
        }
        if bits > 0 { out.append(alphabet[Int(buffer << UInt32(5 - bits) & 0x1f)]) }
        return out
    }
}

/// Joins BBQr frames (Coinkite's BBQr.md, public domain): an 8 character header
/// `B$` + encoding (H hex, 2 base32, Z raw-deflate then base32) + file type + total and index
/// in two base-36 digits each, then the part's data. Shrike shows a wallet's descriptor as
/// BBQr of type U (Unicode text), Coldcard a signed transaction as type T. Frames come from
/// a camera, so everything is checked and the inflated size is capped.
struct BBQrJoiner {
    enum Outcome: Equatable {
        case incomplete(received: Int, total: Int)
        case complete(fileType: Character, data: Data)
    }

    enum Failure: Error, Equatable {
        case malformed
        case tooLarge
        /// A frame of another series (type, encoding or count) than the frames so far.
        case otherSeries
    }

    /// A descriptor or a transaction is a few kilobytes at most; this leaves room and stops a
    /// decompression bomb.
    static let maxDecodedSize = 64 * 1024
    static let maxFrameLength = 8 * 1024

    private var header: Substring?
    private var parts: [Int: Data] = [:]

    /// True when `frame` starts like a BBQr frame.
    static func looksLike(_ frame: String) -> Bool { frame.hasPrefix("B$") }

    /// Adds one frame. A frame that is refused changes nothing, so the series goes on.
    mutating func add(_ frame: String) throws(Failure) -> Outcome {
        guard frame.utf8.count >= 8, frame.utf8.count <= Self.maxFrameLength,
              frame.utf8.allSatisfy({ $0 < 0x80 })
        else { throw .malformed }
        let chars = Array(frame)
        guard chars[0] == "B", chars[1] == "$", "H2Z".contains(chars[2]), chars[3].isUppercase || chars[3].isNumber,
              let total = Self.base36(chars[4], chars[5]), let index = Self.base36(chars[6], chars[7]),
              total >= 1, index < total
        else { throw .malformed }
        let head = frame.prefix(6), body = frame.dropFirst(8)
        guard let part = chars[2] == "H" ? Self.hex(body) : Self.base32(body), !part.isEmpty else { throw .malformed }
        if let header, header != head { throw .otherSeries }
        if let seen = parts[index] {
            guard seen == part else { throw .malformed }
        } else {
            // As the Q requires: every part but the last the same size, the last no larger.
            var sizes = parts
            sizes[index] = part
            let full = sizes.filter { $0.key != total - 1 }.map(\.value.count)
            if let first = full.first {
                guard full.allSatisfy({ $0 == first }), (sizes[total - 1]?.count ?? 0) <= first else { throw .malformed }
            }
            guard (full.first ?? part.count) * (total - 1) <= Self.maxDecodedSize else { throw .tooLarge }
            parts = sizes
        }
        header = head
        guard parts.count == total else { return .incomplete(received: parts.count, total: total) }
        var data = Data()
        for i in 0..<total { data += parts[i]! }
        do throws(Failure) {
            guard data.count <= Self.maxDecodedSize else { throw .tooLarge }
            if chars[2] == "Z" { data = try Self.inflate(data) }
        } catch {
            // A whole series that does not open is dropped, so it can be read again.
            self = BBQrJoiner()
            throw error
        }
        return .complete(fileType: chars[3], data: data)
    }

    private static func base36(_ a: Character, _ b: Character) -> Int? {
        guard let x = digit36(a), let y = digit36(b) else { return nil }
        return x * 36 + y
    }

    private static func digit36(_ c: Character) -> Int? {
        guard let v = c.asciiValue else { return nil }
        switch v {
        case 0x30...0x39: return Int(v - 0x30)
        case 0x41...0x5A: return Int(v - 0x41 + 10)
        default: return nil
        }
    }

    private static func hex(_ s: Substring) -> Data? {
        let bytes = Array(s.utf8)
        guard bytes.count % 2 == 0 else { return nil }
        var out = Data(capacity: bytes.count / 2)
        for i in stride(from: 0, to: bytes.count, by: 2) {
            guard let hi = nibble(bytes[i]), let lo = nibble(bytes[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
        }
        return out
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x30...0x39: c - 0x30
        case 0x41...0x46: c - 0x41 + 10
        default: nil
        }
    }

    /// RFC 4648 base32 without padding; each part must decode to whole bytes.
    private static func base32(_ s: Substring) -> Data? {
        let bytes = Array(s.utf8)
        guard [0, 2, 4, 5, 7].contains(bytes.count % 8) else { return nil }
        var out = Data(capacity: bytes.count * 5 / 8)
        var buffer: UInt32 = 0, bits = 0
        for c in bytes {
            let v: UInt8
            switch c {
            case 0x41...0x5A: v = c - 0x41
            case 0x32...0x37: v = c - 0x32 + 26
            default: return nil
            }
            buffer = buffer << 5 | UInt32(v)
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8(truncatingIfNeeded: buffer >> UInt32(bits)))
                buffer &= (1 << UInt32(bits)) - 1
            }
        }
        return out
    }

    /// Raw DEFLATE (zlib wbits -10, as the reference encoder writes it). Apple's ZLIB
    /// algorithm is raw DEFLATE without the zlib header.
    private static func inflate(_ data: Data) throws(Failure) -> Data {
        guard !data.isEmpty else { throw .malformed }
        let capacity = maxDecodedSize + 1
        var out = Data(count: capacity)
        let written = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { throw .malformed }
        guard written <= maxDecodedSize else { throw .tooLarge }
        return out.prefix(written)
    }
}
