import Foundation
#if canImport(Compression)
import Compression
#endif

/// The parts of the ZIP format that 3MF files use.
enum Zip {
    static let largestFile = 400_000_000

    static func write(_ files: [(name: String, data: Data)]) -> Data {
        var body = Data(), directory = Data()
        func field(_ values: [(Int, bytes: Int)], to data: inout Data) {
            for (value, bytes) in values { for byte in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (8 * byte))) } }
        }
        for file in files {
            let name = Data(file.name.utf8), sum = Int(crc(file.data)), offset = body.count
            // Dated January 1, 1980, the earliest date the format has.
            let shared: [(Int, bytes: Int)] = [(20, 2), (0, 2), (0, 2), (0, 2), (33, 2), (sum, 4), (file.data.count, 4), (file.data.count, 4), (name.count, 2), (0, 2)]
            field([(0x0403_4B50, 4)] + shared, to: &body)
            body += name + file.data
            field([(0x0201_4B50, 4), (20, 2)] + shared + [(0, 2), (0, 2), (0, 2), (0, 4), (offset, 4)], to: &directory)
            directory += name
        }
        let start = body.count
        body += directory
        field([(0x0605_4B50, 4), (0, 2), (0, 2), (files.count, 2), (files.count, 2), (directory.count, 4), (start, 4), (0, 2)], to: &body)
        return body
    }

    /// Reads the files whose names pass the test.
    static func read(_ data: Data, where wanted: (String) -> Bool) throws -> [String: Data] {
        let bytes = [UInt8](data)
        func number(_ at: Int, _ count: Int) throws -> Int {
            guard at >= 0, at + count <= bytes.count else { throw ModelFileError.unreadable }
            return (0..<count).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
        }
        guard bytes.count >= 22, let end = stride(from: bytes.count - 22, through: max(0, bytes.count - 65_557), by: -1).first(where: { (try? number($0, 4)) == 0x0605_4B50 }) else { throw ModelFileError.unreadable }
        var at = try number(end + 16, 4)
        var files: [String: Data] = [:]
        for _ in 0..<(try number(end + 10, 2)) {
            guard try number(at, 4) == 0x0201_4B50 else { throw ModelFileError.unreadable }
            let method = try number(at + 10, 2), packed = try number(at + 20, 4), size = try number(at + 24, 4)
            let nameLength = try number(at + 28, 2), offset = try number(at + 42, 4)
            guard at + 46 + nameLength <= bytes.count else { throw ModelFileError.unreadable }
            let name = String(decoding: bytes[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self)
            at += 46 + nameLength + (try number(at + 30, 2)) + (try number(at + 32, 2))
            guard wanted(name) else { continue }
            guard size <= largestFile else { throw ModelFileError.tooLarge }
            let start = offset + 30 + (try number(offset + 26, 2)) + (try number(offset + 28, 2))
            guard start + packed <= bytes.count else { throw ModelFileError.unreadable }
            let content = Data(bytes[start..<(start + packed)])
            switch method {
            case 0: files[name] = content
            case 8: files[name] = try inflate(content, size: size)
            default: throw ModelFileError.unreadable
            }
        }
        return files
    }

    private static func inflate(_ data: Data, size: Int) throws -> Data {
        #if canImport(Compression)
        guard size > 0 else { return Data() }
        var result = Data(count: size)
        let written = result.withUnsafeMutableBytes { out in
            data.withUnsafeBytes { source in
                compression_decode_buffer(out.bindMemory(to: UInt8.self).baseAddress!, size, source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw ModelFileError.unreadable }
        return result
        #else
        throw ModelFileError.unreadable
        #endif
    }

    private static let table: [UInt32] = (0..<256).map { value in
        (0..<8).reduce(UInt32(value)) { crc, _ in crc & 1 == 1 ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1 }
    }

    static func crc(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
    }
}
