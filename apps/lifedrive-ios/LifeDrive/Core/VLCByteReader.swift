#if DEBUG
import Foundation

/// Bridges libVLC's synchronous decoder thread to the authenticated async
/// range readers. Cancellation wakes the decoder before the player stops.
final class VLCByteReader: NSObject, @unchecked Sendable {
    typealias ReadRange = @MainActor @Sendable (Int64, Int) async throws -> Data

    let size: UInt64
    private let readRange: ReadRange
    private let condition = NSCondition()
    private var position: Int64 = 0
    private var buffer = Data()
    private var bufferStart: Int64 = 0
    private var pending: Task<Void, Never>?
    private var cancelled = false

    init(size: Int64, read: @escaping ReadRange) {
        self.size = UInt64(max(size, 0))
        readRange = read
    }

    func seek(to offset: UInt64) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard !cancelled, offset <= size else { return false }
        position = Int64(offset)
        return true
    }

    func read(_ output: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        // libVLC calls read and seek serially on its input thread.
        condition.lock()
        defer { condition.unlock() }
        guard !cancelled, !Thread.isMainThread else { return -1 }
        guard count > 0, position < Int64(size) else { return 0 }
        if position < bufferStart || position - bufferStart >= Int64(buffer.count) {
            let offset = position
            let length = Int(min(524_288, Int64(size) - offset))
            pending = Task { [self] in
                let bytes = try? await readRange(offset, length)
                condition.withLock {
                    bufferStart = offset
                    buffer = bytes.flatMap { $0.count <= length ? $0 : nil } ?? Data()
                    pending = nil
                    condition.signal()
                }
            }
            while pending != nil && !cancelled { condition.wait() }
            guard !cancelled, !buffer.isEmpty else { return -1 }
        }
        let start = buffer.startIndex + Int(position - bufferStart)
        let length = min(count, buffer.endIndex - start)
        buffer.copyBytes(to: output, from: start..<(start + length))
        position += Int64(length)
        return length
    }

    func cancel() {
        condition.withLock {
            cancelled = true
            pending?.cancel()
            condition.broadcast()
        }
    }
}
#endif
