import Foundation

/// Extract an explicitly stored EXIF JPEG, not ImageIO's partial decode of
/// the main image. All offsets are relative to the bounded TIFF APP1 payload.
enum EmbeddedImagePreview {
    static func jpeg(in data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4, bytes[0] == 0xff, bytes[1] == 0xd8 else { return nil }
        var position = 2
        while position + 4 <= bytes.count {
            guard bytes[position] == 0xff else { return nil }
            let marker = bytes[position + 1]
            if marker == 0xda || marker == 0xd9 { return nil }
            if marker == 0xff { position += 1; continue }
            let length = Int(bytes[position + 2]) * 256 + Int(bytes[position + 3])
            guard length >= 2, position + 2 + length <= bytes.count else { return nil }
            let start = position + 4
            let end = position + 2 + length
            if marker == 0xe1, start + 6 <= end,
               Array(bytes[start..<start + 6]) == [69, 120, 105, 102, 0, 0],
               let thumbnail = tiffJPEG(Array(bytes[start + 6..<end])) { return thumbnail }
            position = end
        }
        return nil
    }

    private static func tiffJPEG(_ bytes: [UInt8]) -> Data? {
        guard bytes.count >= 8 else { return nil }
        let little = bytes[0] == 0x49 && bytes[1] == 0x49
        guard little || (bytes[0] == 0x4d && bytes[1] == 0x4d) else { return nil }
        func number(_ offset: Int, _ length: Int) -> Int? {
            guard offset >= 0, length <= bytes.count, offset <= bytes.count - length else { return nil }
            var result = 0
            for index in 0..<length {
                result = (result << 8) | Int(bytes[offset + (little ? length - 1 - index : index)])
            }
            return result
        }
        guard number(2, 2) == 42, let first = number(4, 4), first >= 8,
              let entries = number(first, 2), entries <= (bytes.count - min(first + 2, bytes.count)) / 12,
              let second = number(first + 2 + entries * 12, 4), second > 0,
              let count = number(second, 2), count <= (bytes.count - min(second + 2, bytes.count)) / 12 else { return nil }
        var offset: Int?
        var length: Int?
        for index in 0..<count {
            let entry = second + 2 + index * 12
            guard number(entry + 2, 2) == 4, number(entry + 4, 4) == 1 else { continue }
            if number(entry, 2) == 0x0201 { offset = number(entry + 8, 4) }
            if number(entry, 2) == 0x0202 { length = number(entry + 8, 4) }
        }
        guard let offset, let length, length >= 4, length <= bytes.count,
              offset >= 0, offset <= bytes.count - length,
              bytes[offset] == 0xff, bytes[offset + 1] == 0xd8,
              bytes[offset + length - 2] == 0xff, bytes[offset + length - 1] == 0xd9 else { return nil }
        return Data(bytes[offset..<offset + length])
    }
}
