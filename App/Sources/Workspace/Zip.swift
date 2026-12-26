import Compression
import Foundation

/// Unpacks a zip archive, such as GitHub's build results. Reads the archive's own directory at its end.
enum Zip {
    struct Broken: LocalizedError { var errorDescription: String? { "Das Archiv von GitHub ist beschädigt." } }

    @discardableResult
    static func unpack(_ archive: URL, into folder: URL) throws -> [URL] {
        let data = try Data(contentsOf: archive, options: .alwaysMapped)
        func number(_ at: Int, _ bytes: Int) throws -> Int {
            guard at >= 0, at + bytes <= data.count else { throw Broken() }
            var value: UInt64 = 0
            for i in 0..<bytes { value |= UInt64(data[at + i]) << (8 * UInt64(i)) }
            guard let small = Int(exactly: value) else { throw Broken() }
            return small
        }
        // The end record: within the last 64 KB, after it only a comment.
        var end = data.count - 22
        while end >= max(0, data.count - 65_557), try number(end, 4) != 0x0605_4b50 { end -= 1 }
        guard end >= 0, try number(end, 4) == 0x0605_4b50 else { throw Broken() }
        var count = try number(end + 10, 2), at = try number(end + 16, 4)
        if count == 0xffff || at == 0xffff_ffff {
            let big = try number(end - 20 + 8, 8)
            guard try number(end - 20, 4) == 0x0706_4b50, try number(big, 4) == 0x0606_4b50 else { throw Broken() }
            count = try number(big + 32, 8); at = try number(big + 48, 8)
        }
        var written: [URL] = []
        for _ in 0..<count {
            guard try number(at, 4) == 0x0201_4b50 else { throw Broken() }
            let method = try number(at + 10, 2), nameLength = try number(at + 28, 2), extraLength = try number(at + 30, 2)
            var packed = try number(at + 20, 4), full = try number(at + 24, 4), start = try number(at + 42, 4)
            guard at + 46 + nameLength + extraLength <= data.count else { throw Broken() }
            let name = String(decoding: data[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self)
            // Sizes of large files are in an extra field.
            var extra = at + 46 + nameLength
            let extraEnd = extra + extraLength
            while extra + 4 <= extraEnd {
                let size = try number(extra + 2, 2)
                if try number(extra, 2) == 1 {
                    var p = extra + 4
                    if full == 0xffff_ffff { full = try number(p, 8); p += 8 }
                    if packed == 0xffff_ffff { packed = try number(p, 8); p += 8 }
                    if start == 0xffff_ffff { start = try number(p, 8) }
                }
                extra += 4 + size
            }
            at = extraEnd + (try number(at + 32, 2))
            let parts = name.replacingOccurrences(of: "\\", with: "/").split(separator: "/").map(String.init)
            if name.hasSuffix("/") { continue }
            guard !parts.isEmpty, !parts.contains(".."), !name.hasPrefix("/") else { throw Broken() }

            guard try number(start, 4) == 0x0403_4b50 else { throw Broken() }
            let from = start + 30 + (try number(start + 26, 2)) + (try number(start + 28, 2))
            guard packed >= 0, from + packed <= data.count else { throw Broken() }
            let target = parts.reduce(folder) { $0.appendingPathComponent($1) }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let part = target.appendingPathExtension("teil")
            guard FileManager.default.createFile(atPath: part.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            defer { try? FileManager.default.removeItem(at: part) }
            let out = try FileHandle(forWritingTo: part)
            var size = 0
            let chunks = stride(from: from, to: from + packed, by: 1 << 18).map { $0..<min($0 + 1 << 18, from + packed) }
            switch method {
            case 0: for c in chunks { try out.write(contentsOf: data[c]); size += c.count }
            case 8:
                let filter = try OutputFilter(.decompress, using: .zlib) { if let d = $0 { try out.write(contentsOf: d); size += d.count } }
                for c in chunks { try filter.write(data[c]) }
                try filter.finalize()
            default: throw Broken()
            }
            try out.close()
            guard size == full else { throw Broken() }
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.moveItem(at: part, to: target)
            written.append(target)
        }
        return written
    }
}
