#if DEBUG
import Foundation
import ImageIO
import UIKit

/// Read-only device diagnostic: existing media only, no uploads or folders.
enum PreviewChecks {
    static func run(identity: DeviceIdentity, heicOnly: Bool = false) async {
        let report = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(heicOnly ? "heic-preview-checks.json" : "preview-checks.json")
        var rows: [[String: Any]] = []
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cold-preview-checks-\(UUID())")
        let store = ThumbnailStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        func record(_ status: String) {
            let value: [String: Any] = ["status": status, "rows": rows]
            if let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: report, options: .atomic)
            }
        }
        record("running")
        for backups in heicOnly ? [true] : [false, true] {
            let client = DriveClient(identity: identity, backups: backups)
            do {
                let objects = try await client.list(requireComplete: true)
                let media = objects.filter { ["image", "video"].contains($0.previewKind) }
                let selected = heicOnly
                    ? Array(media.filter { ["heic", "heif"].contains(($0.displayName as NSString).pathExtension.lowercased()) }.prefix(3))
                    : Array(media.prefix(8)) + Array(media.filter { $0.previewKind == "image" && $0.size > 2 * 1024 * 1024 }.prefix(5))
                for object in selected {
                    var row: [String: Any] = ["name": object.displayName, "backups": backups, "size": object.size, "kind": object.previewKind]
                    do {
                        let bytes = try await client.readPreviewRange(object.readPath, offset: 0, count: min(131072, object.size))
                        row["rangeBytes"] = bytes.count
                        row["imageType"] = CGImageSourceCreateWithData(bytes as CFData, nil).flatMap { CGImageSourceGetType($0) } as String? ?? "none"
                    } catch { row["rangeError"] = error.localizedDescription }
                    row["cachedBefore"] = await store.readyCover(for: object) != nil
                    let duringBackup = !backups && ["21715.mp4", "upload-test.png"].contains(object.displayName)
                    await store.setTransfersActive(duringBackup)
                    row["duringBackup"] = duringBackup
                    let start = Date()
                    let bytesBefore = await client.previewReadBytes
                    let image = await store.thumbnail(for: object, at: nil, client: client)
                    row["preview"] = image != nil
                    row["previewBytes"] = await client.previewReadBytes - bytesBefore
                    row["seconds"] = Date().timeIntervalSince(start)
                    row["cachedAfter"] = await store.readyCover(for: object) != nil
                    // Catch a successful but blank/partially decoded result,
                    // not just an API that returned a non-nil image.
                    if object.previewKind == "image", object.size < 5 * 1024 * 1024,
                       (heicOnly || object.displayName == "upload-test.png" || object.size > 2 * 1024 * 1024) {
                        do { row["matchesOriginal"] = try await matchesOriginal(image, object: object, client: client) }
                        catch { row["referenceError"] = error.localizedDescription }
                    }
                    rows.append(row)
                    record("running")
                }
            } catch {
                rows.append(["backups": backups, "listError": error.localizedDescription])
            }
        }
        record("complete")
    }

    private static func matchesOriginal(_ thumbnail: UIImage?, object: DriveObject, client: DriveClient) async throws -> Bool {
        guard let thumbnail else { return false }
        var data = Data()
        while data.count < object.size {
            let chunk = try await client.readPreviewRange(object.readPath, offset: Int64(data.count), count: min(524288, object.size - Int64(data.count)))
            guard !chunk.isEmpty else { return false }
            data.append(chunk)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let reference = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 160,
              ] as CFDictionary), let actual = thumbnail.cgImage else { return false }
        func pixels(_ image: CGImage) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 16 * 16 * 4)
            bytes.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
            }
            return bytes
        }
        let first = pixels(reference), second = pixels(actual)
        let difference = zip(first, second).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return Double(difference) / Double(first.count) < 12
    }
}
#endif
