import FileProvider
import Foundation
import UniformTypeIdentifiers

final class ProviderItem: NSObject, NSFileProviderItem {
    let object: DriveObject?
    init(_ object: DriveObject? = nil) { self.object = object }

    static func identifier(_ path: String) -> NSFileProviderItemIdentifier {
        path == "/" ? .rootContainer : NSFileProviderItemIdentifier("path:" + encodeBase64URL(Data(path.utf8)))
    }

    static func path(_ identifier: NSFileProviderItemIdentifier) throws -> String {
        if identifier == .rootContainer { return "/" }
        guard identifier.rawValue.hasPrefix("path:"),
              let bytes = decodeBase64URL(String(identifier.rawValue.dropFirst(5))),
              let path = String(data: bytes, encoding: .utf8), path.hasPrefix("/"),
              path != "/", !path.hasSuffix("/"), !path.contains("//"), !path.contains("\0"),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw NSFileProviderError(.noSuchItem)
        }
        return path
    }

    var itemIdentifier: NSFileProviderItemIdentifier { Self.identifier(object?.path ?? "/") }
    var parentItemIdentifier: NSFileProviderItemIdentifier { Self.identifier(object?.parentPath ?? "/") }
    var filename: String { object?.displayName ?? L("LifeDrive") }
    var contentType: UTType {
        if object == nil || object?.isFolder == true { return .folder }
        return UTType(mimeType: object!.mediaType) ?? UTType(filenameExtension: (filename as NSString).pathExtension) ?? .data
    }
    var documentSize: NSNumber? { object.map { NSNumber(value: $0.size) } }
    var capabilities: NSFileProviderItemCapabilities {
        if object == nil || object?.isFolder == true {
            return [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems]
        }
        return [.allowsReading, .allowsWriting]
    }
    var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(contentVersion: Data((object?.contentID ?? "root").utf8),
                                  metadataVersion: Data("\(filename):\(object?.size ?? 0)".utf8))
    }
}
