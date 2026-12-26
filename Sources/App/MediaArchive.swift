import Foundation
import zlib

// Read selected members only. No extraction, filesystem lookup, or executable helpers.
struct MediaArchive {
    private let bytes: Data
    private var entries = [String: Int]()
    private var remaining = 24 << 20
    private static let invalid = ArtifactError("지원하지 않는 압축 방식·암호화·손상 또는 문서 분석 한도 초과입니다. PDF 출력을 여세요.")

    init(_ bytes: Data) throws {
        self.bytes = bytes
        guard bytes.count >= 22 else { throw Self.invalid }
        let end = bytes.count - 22
        guard let tail = stride(from: end, through: max(0, end - 65535), by: -1).first(where: {
            bytes.u32($0) == 0x06054b50 && bytes.u16($0 + 20) == end - $0
        }), bytes.u32(tail + 4) == 0, bytes.u16(tail + 8) == bytes.u16(tail + 10),
              bytes.u16(tail + 10) <= 8192 else { throw Self.invalid }
        var pos = bytes.u32(tail + 16)
        guard pos + bytes.u32(tail + 12) == tail else { throw Self.invalid }
        for _ in 0..<bytes.u16(tail + 10) {
            guard pos + 46 <= tail, bytes.u32(pos) == 0x02014b50 else { throw Self.invalid }
            let start = pos + 46, stop = start + bytes.u16(pos + 28)
            guard stop <= tail, stop - start <= 1024,
                  let name = String(data: bytes[start..<stop], encoding: .utf8),
                  entries.updateValue(pos, forKey: name) == nil else { throw Self.invalid }
            pos = stop + bytes.u16(pos + 30) + bytes.u16(pos + 32)
        }
        guard pos == tail else { throw Self.invalid }
    }

    func contains(_ name: String) -> Bool { entries[name] != nil }

    var names: Dictionary<String, Int>.Keys { entries.keys }

    static func embeddedPreview(_ file: ArtifactFile) throws -> Data? {
        guard file.data.starts(with: [80, 75, 3, 4]) else { return nil }
        let candidates: [String]
        switch file.ext {
        case "figcraft", "tcraft": candidates = ["thumbnail.png"]
        case "pcraft": candidates = ["composite/preview.png", "thumb.png"]
        default: return nil
        }
        var archive = try Self(file.data)
        guard let name = candidates.first(where: archive.contains) else { return nil }
        let bytes = try archive.read(name)
        guard bytes.starts(with: [137,80,78,71,13,10,26,10]) else { throw ArtifactError("내장 PNG 미리보기가 손상되었습니다.") }
        return bytes
    }

    mutating func read(_ name: String) throws -> Data {
        try Task.checkCancellation()
        guard let pos = entries[name] else { throw ArtifactError("문서 내부 구성 파일이 없습니다.") }
        let local = bytes.u32(pos + 42), packed = bytes.u32(pos + 20), size = bytes.u32(pos + 24)
        let method = bytes.u16(pos + 10)
        guard size > 0, size <= min(remaining, 12 << 20), packed > 0, packed <= 16 << 20,
              bytes.u16(pos + 8) & 1 == 0, local + 30 <= pos, bytes.u32(local) == 0x04034b50,
              bytes.u16(local + 8) == method, bytes.u16(local + 6) == bytes.u16(pos + 8) else { throw Self.invalid }
        let stop = local + 30 + bytes.u16(local + 26), start = stop + bytes.u16(local + 28)
        guard start + packed <= pos, bytes[(local + 30)..<stop].elementsEqual(name.utf8) else { throw Self.invalid }
        remaining -= size
        let result: Data
        switch method {
        case 0 where packed == size: result = bytes.subdata(in: start..<(start + size))
        case 8:
            var output = Data(count: size)
            try bytes.withUnsafeBytes { input in
                try output.withUnsafeMutableBytes { destination in
                    var stream = z_stream()
                    guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw Self.invalid }
                    defer { inflateEnd(&stream) }
                    stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress! + start)
                    stream.avail_in = uInt(packed)
                    stream.next_out = destination.bindMemory(to: Bytef.self).baseAddress!
                    stream.avail_out = uInt(size)
                    guard inflate(&stream, Z_FINISH) == Z_STREAM_END, stream.avail_in == 0, stream.avail_out == 0 else { throw Self.invalid }
                }
            }
            result = output
        default: throw Self.invalid
        }
        let checksum = result.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(size)) }
        guard checksum == bytes.u32(pos + 16) else { throw Self.invalid }
        return result
    }
}

private extension Data {
    func u16(_ i: Int) -> Int { Int(self[i]) | Int(self[i + 1]) << 8 }
    func u32(_ i: Int) -> Int { u16(i) | (u16(i + 2) << 16) }
}
