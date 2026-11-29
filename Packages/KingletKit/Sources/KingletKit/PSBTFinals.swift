import Foundation

/// Writes a final transaction's scriptSigs and witnesses into the app's own PSBT as
/// `final_scriptsig` (0x07) and `final_scriptwitness` (0x08), so a signer that answers with
/// the finished transaction (Coldcard) is verified on the same path as a PSBT:
/// `extractTxVerified()` runs the script interpreter over every input against the UTXOs the
/// app's PSBT carries. Only PSBT version 0 with a global unsigned transaction, as BDK writes.
enum PSBTFinals {
    enum Failure: Error, Equatable {
        case malformed
    }

    static func insert(into psbt: Data, scriptSigs: [Data], witnesses: [[Data]]) throws(Failure) -> Data {
        guard scriptSigs.count == witnesses.count else { throw .malformed }
        var reader = Reader(bytes: [UInt8](psbt))
        guard reader.take(5) == [0x70, 0x73, 0x62, 0x74, 0xff] else { throw .malformed }
        var out: [UInt8] = [0x70, 0x73, 0x62, 0x74, 0xff]
        // Global map, copied as it is.
        while let (key, value) = try reader.pair() {
            out += compact(key.count) + key + compact(value.count) + value
        }
        out.append(0)
        for i in scriptSigs.indices {
            while let (key, value) = try reader.pair() {
                // Final fields already in the app's PSBT are replaced, never kept.
                if key == [0x07] || key == [0x08] { continue }
                out += compact(key.count) + key + compact(value.count) + value
            }
            if !scriptSigs[i].isEmpty {
                out += [0x01, 0x07] + compact(scriptSigs[i].count) + scriptSigs[i]
            }
            if !witnesses[i].isEmpty {
                var stack = compact(witnesses[i].count)
                for item in witnesses[i] { stack += compact(item.count) + item }
                out += [0x01, 0x08] + compact(stack.count) + stack
            }
            out.append(0)
        }
        // The output maps follow unchanged.
        out += reader.rest
        return Data(out)
    }

    private static func compact(_ n: Int) -> [UInt8] {
        switch n {
        case ..<0xfd: [UInt8(n)]
        case ...0xffff: [0xfd, UInt8(n & 0xff), UInt8(n >> 8)]
        default: [0xfe] + (0..<4).map { UInt8((n >> (8 * $0)) & 0xff) }
        }
    }

    private struct Reader {
        let bytes: [UInt8]
        var at = 0

        var rest: ArraySlice<UInt8> { bytes[at...] }

        mutating func take(_ n: Int) -> [UInt8]? {
            guard n >= 0, bytes.count - at >= n else { return nil }
            defer { at += n }
            return Array(bytes[at..<at + n])
        }

        mutating func compact() throws(Failure) -> Int {
            guard let first = take(1)?.first else { throw .malformed }
            let width = switch first { case 0xfd: 2; case 0xfe: 4; case 0xff: 8; default: 0 }
            guard width > 0 else { return Int(first) }
            guard let raw = take(width) else { throw .malformed }
            let value = raw.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            guard value <= UInt64(bytes.count) else { throw .malformed }
            return Int(value)
        }

        /// The next key-value pair, or nil at the map's separator.
        mutating func pair() throws(Failure) -> ([UInt8], [UInt8])? {
            let keyLength = try compact()
            guard keyLength > 0 else { return nil }
            guard let key = take(keyLength) else { throw .malformed }
            guard let value = take(try compact()) else { throw .malformed }
            return (key, value)
        }
    }
}
