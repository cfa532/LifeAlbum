import Foundation
import ImageIO
import UIKit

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

    // MARK: - RAW containers

    private struct RawPreview { let offset: Int, length: Int }
    private static let maxDirectories = 32
    private static let maxPreviewBytes = 16 * 1024 * 1024

    /// The camera's own rendered JPEG from a complete RAW container held in
    /// memory — the same preview the node's cover generator uses. ImageIO does
    /// not decode every camera's RAW (some Sony ARW variants arrive complete
    /// but undecodable), so the fullscreen viewer falls back to this.
    /// TIFF-based containers (ARW, DNG, NEF, CR2, RW2…) and Fuji RAF walk
    /// their directories; Canon CR3 is left to ImageIO, which decodes it.
    static func containerPreview(in data: Data, pixels: Int) -> UIImage? {
        var orientation = 1
        var candidates: [RawPreview] = []
        let bytes = [UInt8](data.prefix(256))
        if bytes.count >= 92, String(bytes: bytes[0..<15], encoding: .ascii) == "FUJIFILMCCD-RAW" {
            var value: UInt32 = 0
            for index in 0..<4 where bytes.count >= 88 + index + 1 {
                value = (value << 8) | UInt32(bytes[84 + index])
            }
            var length: UInt32 = 0
            for index in 0..<4 where bytes.count >= 92 + index + 1 {
                length = (length << 8) | UInt32(bytes[88 + index])
            }
            candidates = [RawPreview(offset: Int(value), length: Int(length))]
            orientation = orientationOf(jpegAt: Int(value), length: Int(length), in: data)
        } else if bytes.count >= 8, bytes[0] == 0x49 && bytes[1] == 0x49 || bytes[0] == 0x4d && bytes[1] == 0x4d {
            (candidates, orientation) = tiffPreviews(in: data, base: 0)
        } else {
            return nil
        }
        var small: UIImage?
        let sorted = candidates.sorted { $0.length < $1.length }
        for (index, candidate) in sorted.enumerated() {
            guard candidate.length >= 4, candidate.length <= maxPreviewBytes,
                  candidate.offset >= 0, candidate.offset + candidate.length <= data.count else { continue }
            let blob = data.subdata(in: candidate.offset..<candidate.offset + candidate.length)
            guard blob.count >= 2, blob[blob.startIndex] == 0xff, blob[blob.startIndex + 1] == 0xd8,
                  let image = decoded(blob, pixels: pixels) else { continue }
            if max(image.size.width, image.size.height) * image.scale < 320 && index < sorted.count - 1 {
                small = image
                continue
            }
            return oriented(image, orientation)
        }
        return small.map { oriented($0, orientation) }
    }

    /// A decoded JPEG from the container, before the parent's orientation is applied.
    private static func decoded(_ blob: Data, pixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(blob as CFData, nil),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: pixels,
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    private static func orientationOf(jpegAt offset: Int, length: Int, in data: Data) -> Int {
        guard offset >= 0, length > 0, offset + length <= data.count,
              let source = CGImageSourceCreateWithData(data.subdata(in: offset..<offset + length) as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let value = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue, value >= 1, value <= 8 else { return 1 }
        return value
    }

    private static func oriented(_ image: UIImage, _ orientation: Int) -> UIImage {
        let orientations: [UIImage.Orientation] = [.up, .upMirrored, .down, .downMirrored, .leftMirrored, .right, .rightMirrored, .left]
        guard orientation >= 2, orientation <= 8, let pixels = image.cgImage else { return image }
        return UIImage(cgImage: pixels, scale: 1, orientation: orientations[orientation - 1])
    }

    /// Walk IFD0, its chain and SubIFDs of a TIFF-based RAW, collecting every
    /// embedded JPEG the directories name. Port of the identity service's
    /// container walk so the phone and the node pick the same previews.
    private static func tiffPreviews(in data: Data, base: Int) -> ([RawPreview], Int) {
        let size = data.count
        func at(_ offset: Int, _ length: Int) -> [UInt8]? {
            guard offset >= 0, length > 0, offset + length <= size else { return nil }
            return [UInt8](data.subdata(in: offset..<offset + length))
        }
        guard let head = at(base, 8) else { return ([], 1) }
        let big = head[0] == 0x4d && head[1] == 0x4d
        func u16(_ b: [UInt8], _ i: Int) -> Int { big ? Int(b[i]) << 8 | Int(b[i + 1]) : Int(b[i + 1]) << 8 | Int(b[i]) }
        func u32(_ b: [UInt8], _ i: Int) -> Int {
            (0..<4).reduce(0) { result, k in big ? result << 8 | Int(b[i + k]) : result << 8 | Int(b[i + 3 - k]) }
        }
        var previews: [RawPreview] = []
        var orientation = 1
        var seen = Set<Int>()
        var pending = [u32(head, 4)]
        var first = true
        while !pending.isEmpty, seen.count < maxDirectories {
            let ifd = pending.removeFirst()
            guard ifd >= 8, !seen.contains(ifd), base + ifd + 2 <= size else { first = false; continue }
            seen.insert(ifd)
            guard let countBytes = at(base + ifd, 2) else { first = false; continue }
            let count = u16(countBytes, 0)
            guard let entries = at(base + ifd + 2, min(count * 12 + 4, size - base - ifd - 2)), entries.count >= count * 12 else { first = false; continue }
            var compression = 0, photometric = 0, stripOffset = 0, stripLength = 0, jpegOffset = 0, jpegLength = 0
            for index in 0..<count {
                let entry = (index * 12)..<(index * 12 + 12)
                let tag = u16(entries, entry.lowerBound), kind = u16(entries, entry.lowerBound + 2)
                let n = u32(entries, entry.lowerBound + 4)
                var value = u32(entries, entry.lowerBound + 8)
                if kind == 3 { value = u16(entries, entry.lowerBound + 8) }
                switch tag {
                case 0x0112: if first, value >= 1, value <= 8 { orientation = value }
                case 0x0103: compression = value
                case 0x0106: photometric = value
                case 0x0111: if n == 1 { stripOffset = value }
                case 0x0117: if n == 1 { stripLength = value }
                case 0x0201: jpegOffset = value
                case 0x0202: jpegLength = value
                case 0x014a:
                    if n == 1 {
                        pending.append(value)
                    } else if n > 1, n <= maxDirectories, kind == 4 || kind == 13, let list = at(base + value, n * 4) {
                        for item in 0..<n { pending.append(u32(list, item * 4)) }
                    }
                default: break
                }
            }
            if jpegOffset > 0, jpegLength > 0 { previews.append(RawPreview(offset: base + jpegOffset, length: jpegLength)) }
            // A JPEG-compressed strip that is not sensor data (CFA or linear raw) is a rendered preview.
            if (compression == 6 || compression == 7), photometric != 32803, photometric != 34892, stripOffset > 0, stripLength > 0 {
                previews.append(RawPreview(offset: base + stripOffset, length: stripLength))
            }
            if entries.count >= count * 12 + 4 {
                pending.append(u32(entries, count * 12))
            }
            first = false
        }
        return (previews, orientation)
    }
}
