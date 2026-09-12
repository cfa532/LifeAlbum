import Foundation

@main enum EmbeddedImagePreviewChecks {
    static func main() {
        let thumbnail: [UInt8] = [0xff, 0xd8, 0x12, 0x34, 0xff, 0xd9]
        func fixture(little: Bool) -> Data {
            var tiff: [UInt8] = little ? [0x49, 0x49] : [0x4d, 0x4d]
            func append(_ value: Int, count: Int) {
                for index in 0..<count {
                    let shift = (little ? index : count - index - 1) * 8
                    tiff.append(UInt8((value >> shift) & 0xff))
                }
            }
            append(42, count: 2); append(8, count: 4)
            append(0, count: 2); append(14, count: 4)
            append(2, count: 2)
            append(0x0201, count: 2); append(4, count: 2); append(1, count: 4); append(44, count: 4)
            append(0x0202, count: 2); append(4, count: 2); append(1, count: 4); append(thumbnail.count, count: 4)
            append(0, count: 4)
            tiff += thumbnail
            let payload: [UInt8] = [69, 120, 105, 102, 0, 0] + tiff
            let length = payload.count + 2
            return Data([0xff, 0xd8, 0xff, 0xe1, UInt8(length >> 8), UInt8(length & 255)] + payload + [0xff, 0xda])
        }
        for little in [true, false] {
            let data = fixture(little: little)
            precondition(EmbeddedImagePreview.jpeg(in: data) == Data(thumbnail), "EXIF byte order extraction failed")
            for size in 0..<(data.count - 2) {
                precondition(EmbeddedImagePreview.jpeg(in: data.prefix(size)) == nil, "Accepted a truncated APP1")
            }
            var invalid = data
            invalid[40] = 0xff; invalid[41] = 0xff; invalid[42] = 0xff; invalid[43] = 0xff
            precondition(EmbeddedImagePreview.jpeg(in: invalid) == nil, "Accepted an out-of-bounds thumbnail")
        }
        precondition(EmbeddedImagePreview.jpeg(in: Data([0xff, 0xd8, 0xff, 0xda, 0, 8])) == nil)
        precondition(EmbeddedImagePreview.jpeg(in: Data([137, 80, 78, 71, 13, 10, 26, 10])) == nil)
        var seed: UInt64 = 73
        for length in 0..<1024 {
            let bytes = (0..<length).map { _ -> UInt8 in
                seed = seed &* 6364136223846793005 &+ 1
                return UInt8(truncatingIfNeeded: seed >> 32)
            }
            precondition(EmbeddedImagePreview.jpeg(in: Data(bytes)) == nil)
        }
        print("Embedded preview checks passed: both byte orders, every truncation, invalid offsets, non-EXIF images, and 1,024 malformed inputs.")
    }
}
