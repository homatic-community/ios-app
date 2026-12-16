import Compression
import Foundation

/// Reads a plugin package (.tgz) into memory – nothing touches the disk until every entry passed.
///
/// Accepts only plain ustar regular files named `manifest.json`, `plugin.bundle.js` or `assets/<name>`
/// (name: lowercase [a-z0-9._-], NFC, no control or bidi characters). Rejects `..`, absolute paths, symlinks,
/// hardlinks, devices, directories, pax/GNU headers, duplicates, and anything over the size / count caps
/// (decompression stops at the cap, so a zip bomb costs at most `maxTotal` bytes).
enum TarGzReader {
    enum Failure: String, Error, Equatable {
        case corrupt, badPath, badEntryType, duplicate, tooLarge, tooManyFiles, missingFile
    }

    struct Limits {
        var maxTotal = 4 << 20
        var maxFile = 512 << 10
        var maxFiles = 32
    }

    static func read(_ gz: Data, limits: Limits = Limits()) throws -> [String: Data] {
        let tar = try gunzip(gz, cap: limits.maxTotal + 1024 * 3)
        var out: [String: Data] = [:]
        var off = 0
        let bytes = [UInt8](tar)
        while true {
            guard off + 512 <= bytes.count else { throw Failure.corrupt }
            let h = bytes[off..<off + 512]
            if h.allSatisfy({ $0 == 0 }) { break }
            guard checksumOK(h) else { throw Failure.corrupt }
            let type = h[h.startIndex + 156]
            guard type == UInt8(ascii: "0") || type == 0 else { throw Failure.badEntryType }
            // ustar prefix (345..<500) must be empty: names are short, a prefix only hides traversal
            guard h[(h.startIndex + 345)..<(h.startIndex + 500)].allSatisfy({ $0 == 0 }) else { throw Failure.badPath }
            guard let name = field(h, 0, 100), let size = octal(h, 124, 12) else { throw Failure.corrupt }
            guard size <= limits.maxFile else { throw Failure.tooLarge }
            try check(name)
            guard out[name] == nil else { throw Failure.duplicate }
            guard out.count < limits.maxFiles else { throw Failure.tooManyFiles }
            let start = off + 512
            guard start + size <= bytes.count else { throw Failure.corrupt }
            out[name] = Data(bytes[start..<start + size])
            if out.values.reduce(0, { $0 + $1.count }) > limits.maxTotal { throw Failure.tooLarge }
            off = start + (size + 511) / 512 * 512
        }
        guard out["manifest.json"] != nil, out["plugin.bundle.js"] != nil else { throw Failure.missingFile }
        return out
    }

    static func check(_ name: String) throws {
        guard name == name.precomposedStringWithCanonicalMapping else { throw Failure.badPath }
        if name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || (0x202A...0x202E).contains($0.value)
            || (0x2066...0x2069).contains($0.value) || $0.value == 0x200E || $0.value == 0x200F }) { throw Failure.badPath }
        if name == "manifest.json" || name == "plugin.bundle.js" { return }
        guard name.hasPrefix("assets/") else { throw Failure.badPath }
        let rest = name.dropFirst(7)
        guard rest.range(of: "^[a-z0-9][a-z0-9._-]{0,63}$", options: .regularExpression) != nil, !rest.contains("..") else {
            throw Failure.badPath
        }
    }

    private static func field(_ h: ArraySlice<UInt8>, _ o: Int, _ n: Int) -> String? {
        let s = h[(h.startIndex + o)..<(h.startIndex + o + n)]
        let end = s.firstIndex(of: 0) ?? s.endIndex
        return String(bytes: s[s.startIndex..<end], encoding: .utf8)
    }

    private static func octal(_ h: ArraySlice<UInt8>, _ o: Int, _ n: Int) -> Int? {
        guard let s = field(h, o, n)?.trimmingCharacters(in: .whitespaces), !s.isEmpty, s.count <= 11 else { return nil }
        return Int(s, radix: 8)
    }

    private static func checksumOK(_ h: ArraySlice<UInt8>) -> Bool {
        guard let want = octal(h, 148, 8) else { return false }
        var sum = 0
        for (i, b) in h.enumerated() { sum += (148..<156).contains(i) ? 32 : Int(b) }
        return sum == want
    }

    /// gzip → raw deflate (Compression's ZLIB is raw RFC 1951), stopping past `cap`.
    static func gunzip(_ d: Data, cap: Int) throws -> Data {
        let b = [UInt8](d)
        guard b.count >= 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { throw Failure.corrupt }
        let flags = b[3]
        var p = 10
        if flags & 4 != 0 { guard p + 2 <= b.count else { throw Failure.corrupt }; p += 2 + Int(b[p]) | Int(b[p + 1]) << 8 }
        if flags & 8 != 0 { while p < b.count, b[p] != 0 { p += 1 }; p += 1 }
        if flags & 16 != 0 { while p < b.count, b[p] != 0 { p += 1 }; p += 1 }
        if flags & 2 != 0 { p += 2 }
        guard p < b.count - 8 else { throw Failure.corrupt }
        let body = Data(b[p..<(b.count - 8)])
        let isize = Int(b[b.count - 4]) | Int(b[b.count - 3]) << 8 | Int(b[b.count - 2]) << 16 | Int(b[b.count - 1]) << 24

        var out = Data()
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw Failure.corrupt }
        defer { compression_stream_destroy(stream) }
        let chunk = 64 << 10
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { dst.deallocate() }
        try body.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            stream.pointee.src_ptr = src.bindMemory(to: UInt8.self).baseAddress!
            stream.pointee.src_size = src.count
            while true {
                stream.pointee.dst_ptr = dst
                stream.pointee.dst_size = chunk
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                out.append(dst, count: chunk - stream.pointee.dst_size)
                if out.count > cap { throw Failure.tooLarge }
                if status == COMPRESSION_STATUS_END { break }
                if status != COMPRESSION_STATUS_OK { throw Failure.corrupt }
                if stream.pointee.src_size == 0 && stream.pointee.dst_size == chunk { throw Failure.corrupt }
            }
        }
        guard out.count & 0xFFFF_FFFF == isize else { throw Failure.corrupt }
        return out
    }
}
