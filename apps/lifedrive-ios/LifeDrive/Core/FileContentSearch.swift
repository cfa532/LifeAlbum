import Foundation
import PDFKit

/// Reads complete documents away from the UI actor. Preview snippets are not
/// suitable for search: a match can occur anywhere in a file.
actor FileContentSearch {
    static let shared = FileContentSearch()
    nonisolated static let maximumBytes: Int64 = 20 * 1024 * 1024

    nonisolated static func supports(_ object: DriveObject) -> Bool {
        guard !object.isFolder else { return false }
        if isPDF(object) || TextPeek.reads(object) { return true }
        let extensions = ["html", "htm", "css", "js", "jsx", "ts", "tsx", "swift", "go",
                          "py", "rb", "rs", "c", "h", "cpp", "hpp", "java", "kt", "sh",
                          "sql", "toml", "svg", "srt", "vtt"]
        return extensions.contains((object.displayName as NSString).pathExtension.lowercased())
    }

    nonisolated private static func isPDF(_ object: DriveObject) -> Bool {
        object.mediaType == "application/pdf"
            || (object.displayName as NSString).pathExtension.lowercased() == "pdf"
    }

    /// nil means the file could not be searched, rather than a confirmed miss.
    func contains(_ query: String, in object: DriveObject, at url: URL) throws -> Bool? {
        try Task.checkCancellation()
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= Self.maximumBytes else { return nil }
        if Self.isPDF(object) {
            guard let document = PDFDocument(url: url), !document.isLocked else { return nil }
            var hasText = false
            for index in 0..<document.pageCount {
                try Task.checkCancellation()
                guard let text = document.page(at: index)?.string else { continue }
                hasText = hasText || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if text.localizedStandardContains(query) { return true }
            }
            // Image-only PDFs need OCR, which this search does not perform.
            return hasText ? false : nil
        }

        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let encoding: String.Encoding
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            encoding = .utf16
        } else {
            encoding = .utf8
        }
        guard let text = String(data: data, encoding: encoding), !text.contains("\0") else { return nil }
        try Task.checkCancellation()
        return text.localizedStandardContains(query)
    }
}
