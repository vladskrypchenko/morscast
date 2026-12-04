import Foundation

/// Unpacks a single-member gzip file, the form tinyasr publishes its model files in.
enum DictationGzip {
    static func decompress(_ file: Data) throws -> Data {
        let bytes = file.startIndex == 0 ? file : Data(file)
        let end = bytes.count - 8
        guard end >= 10, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { throw corrupt }
        let flags = bytes[3]
        var offset = 10
        func skipString() throws {
            while offset < end, bytes[offset] != 0 { offset += 1 }
            guard offset < end else { throw corrupt }
            offset += 1
        }
        if flags & 0x04 != 0 {
            guard offset + 2 <= end else { throw corrupt }
            offset += 2 + (Int(bytes[offset]) | Int(bytes[offset + 1]) << 8)
        }
        if flags & 0x08 != 0 { try skipString() }
        if flags & 0x10 != 0 { try skipString() }
        if flags & 0x02 != 0 { offset += 2 }
        guard offset <= end else { throw corrupt }
        let size = bytes[end + 4..<bytes.count].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        // Foundation's zlib algorithm is raw DEFLATE, exactly gzip's body between header and trailer.
        let output = try (bytes.subdata(in: offset..<end) as NSData).decompressed(using: .zlib) as Data
        guard UInt32(truncatingIfNeeded: output.count) == size else { throw corrupt }
        return output
    }

    private static var corrupt: CocoaError { CocoaError(.fileReadCorruptFile) }
}
