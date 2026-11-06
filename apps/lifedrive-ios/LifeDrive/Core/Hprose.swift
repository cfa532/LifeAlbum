import Foundation

/// Hprose 2.0 serialization, which is how Leither speaks.
///
/// This is written out here rather than taken from the `hprose` CocoaPod that
/// the sibling Tweet app uses. The pod is an Objective-C library built around a
/// blocking API and deprecated SSL calls, and LifeDrive needs a very small part
/// of it: one `RunMApp` call shape, plus the three session methods. A few
/// hundred lines of Swift with no dependency is easier to keep correct than a
/// pod wrapped in an actor to hide its threading model.
///
/// The format is taken from the reference implementation this project already
/// ships in the browser (`hprose-html5`, `src/Writer.js` and `src/Reader.js`),
/// so the two clients agree by construction.
enum HproseValue: Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case bytes(Data)
    case list([HproseValue])
    case map([String: HproseValue])

    var stringValue: String? {
        switch self {
        case .string(let value): return value
        case .int(let value): return String(value)
        case .double(let value): return String(value)
        case .bool(let value): return value ? "true" : "false"
        default: return nil
        }
    }

    var intValue: Int64? {
        switch self {
        case .int(let value): return value
        case .double(let value): return Int64(value)
        // Every size and offset the MApp reports travels as a string, because
        // the request map it answers is a map of strings. Parsing here keeps
        // that detail out of every call site.
        case .string(let value): return Int64(value)
        default: return nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let value): return value
        case .string(let value): return value == "true" ? true : value == "false" ? false : nil
        default: return nil
        }
    }

    var listValue: [HproseValue]? { if case .list(let value) = self { return value }; return nil }
    var mapValue: [String: HproseValue]? { if case .map(let value) = self { return value }; return nil }

    subscript(key: String) -> HproseValue? { mapValue?[key] }
}

enum HproseError: LocalizedError {
    case malformedResponse
    case remote(String)
    case transport(String)
    /// The phone has no network at all. Distinct from `transport`, which is a
    /// call that left the phone and did not come back: nothing about the node
    /// is known when this happens, and nothing is worth retrying.
    case offline

    var errorDescription: String? {
        switch self {
        case .malformedResponse: return L("The node sent a reply LifeDrive could not read.")
        case .remote(let message): return message
        case .transport(let message): return message
        case .offline: return L("This phone is not connected to a network.")
        }
    }
}

// MARK: - Writing

struct HproseWriter {
    private(set) var stream = Data()

    /// Hprose lets a repeated string or container be written once and referred
    /// to afterwards. Writing every value in full is still valid -- the reader
    /// only has to keep its own reference list in step -- and a request whose
    /// values are a handful of short strings gains nothing from sharing them.
    mutating func writeCall(_ name: String, arguments: [HproseValue]) {
        stream.append(Tag.call)
        writeStringBody(name)
        if !arguments.isEmpty {
            writeList(arguments)
        }
        stream.append(Tag.end)
    }

    private mutating func serialize(_ value: HproseValue) {
        switch value {
        case .null:
            stream.append(Tag.null)
        case .bool(let flag):
            stream.append(flag ? Tag.trueTag : Tag.falseTag)
        case .int(let number):
            writeInteger(number)
        case .double(let number):
            stream.append(Tag.double)
            stream.append(contentsOf: Array(String(number).utf8))
            stream.append(Tag.semicolon)
        case .string(let text):
            // The reference writer spells the empty string and the single
            // character as their own tags, and the reader expects them.
            if text.isEmpty {
                stream.append(Tag.empty)
            } else if text.unicodeScalars.count == 1 && text.utf16.count == 1 {
                stream.append(Tag.utf8Char)
                stream.append(contentsOf: Array(text.utf8))
            } else {
                writeStringBody(text)
            }
        case .bytes(let data):
            writeBytes(data)
        case .list(let items):
            writeList(items)
        case .map(let fields):
            writeMap(fields)
        }
    }

    private mutating func writeInteger(_ number: Int64) {
        if (0...9).contains(number) {
            stream.append(UInt8(0x30 + number))
            return
        }
        stream.append(number < -2147483648 || number > 2147483647 ? Tag.long : Tag.integer)
        stream.append(contentsOf: Array(String(number).utf8))
        stream.append(Tag.semicolon)
    }

    /// The declared length is in UTF-16 code units -- JavaScript's `str.length`,
    /// which is what the reference writer emits -- while the bytes on the wire
    /// are UTF-8. Sending the byte count instead works for ASCII and silently
    /// corrupts anything else, which is the sort of thing a file named in
    /// Chinese finds immediately.
    private mutating func writeStringBody(_ text: String) {
        stream.append(Tag.string)
        stream.append(contentsOf: Array(String(text.utf16.count).utf8))
        stream.append(Tag.quote)
        stream.append(contentsOf: Array(text.utf8))
        stream.append(Tag.quote)
    }

    private mutating func writeBytes(_ data: Data) {
        stream.append(Tag.bytes)
        if !data.isEmpty {
            stream.append(contentsOf: Array(String(data.count).utf8))
        }
        stream.append(Tag.quote)
        stream.append(data)
        stream.append(Tag.quote)
    }

    private mutating func writeList(_ items: [HproseValue]) {
        stream.append(Tag.list)
        if !items.isEmpty {
            stream.append(contentsOf: Array(String(items.count).utf8))
        }
        stream.append(Tag.openBrace)
        for item in items { serialize(item) }
        stream.append(Tag.closeBrace)
    }

    private mutating func writeMap(_ fields: [String: HproseValue]) {
        stream.append(Tag.map)
        if !fields.isEmpty {
            stream.append(contentsOf: Array(String(fields.count).utf8))
        }
        stream.append(Tag.openBrace)
        // Sorted so one request serializes identically every time, which makes
        // a captured frame comparable against another run.
        for key in fields.keys.sorted() {
            serialize(.string(key))
            serialize(fields[key] ?? .null)
        }
        stream.append(Tag.closeBrace)
    }
}

// MARK: - Reading

struct HproseReader {
    private let bytes: [UInt8]
    private var offset = 0
    /// Hprose numbers every string and container it has seen so a later
    /// occurrence can be a back-reference. A reader that does not keep this
    /// list cannot decode a reply that repeats a key, which the MApp's own
    /// envelope does on every call.
    private var references: [HproseValue] = []
    /// Class definitions arrive once, ahead of the objects that use them.
    private var classFields: [[String]] = []

    init(_ data: Data) {
        bytes = [UInt8](data)
    }

    /// Reads one `R`esult frame, or raises the `E`rror the node reported.
    static func result(from data: Data) throws -> HproseValue {
        var reader = HproseReader(data)
        let tag = try reader.readByte()
        switch tag {
        case Tag.result:
            return try reader.readValue()
        case Tag.error:
            let message = try reader.readValue().stringValue ?? L("unknown node error")
            throw HproseError.remote(message)
        case Tag.end:
            return .null
        default:
            throw HproseError.malformedResponse
        }
    }

    private mutating func readByte() throws -> UInt8 {
        guard offset < bytes.count else { throw HproseError.malformedResponse }
        defer { offset += 1 }
        return bytes[offset]
    }

    private mutating func readUntil(_ terminator: UInt8) throws -> String {
        var collected: [UInt8] = []
        while true {
            let byte = try readByte()
            if byte == terminator { break }
            collected.append(byte)
        }
        return String(decoding: collected, as: UTF8.self)
    }

    private mutating func readValue() throws -> HproseValue {
        let tag = try readByte()
        switch tag {
        case 0x30...0x39:
            return .int(Int64(tag - 0x30))
        case Tag.integer, Tag.long:
            return .int(Int64(try readUntil(Tag.semicolon)) ?? 0)
        case Tag.double:
            return .double(Double(try readUntil(Tag.semicolon)) ?? 0)
        case Tag.null:
            return .null
        case Tag.empty:
            return .string("")
        case Tag.trueTag:
            return .bool(true)
        case Tag.falseTag:
            return .bool(false)
        case Tag.nan:
            return .double(.nan)
        case Tag.infinity:
            return .double(try readByte() == Tag.negative ? -.infinity : .infinity)
        case Tag.date, Tag.time:
            // Dates arrive as their own tags. LifeDrive stores every timestamp
            // as an RFC 3339 string in its own records, so the raw form is kept
            // as text rather than parsed into a Date nothing would read.
            return .string(try readUntil(Tag.semicolon))
        case Tag.utf8Char:
            return .string(try readUTF8Character())
        case Tag.string:
            return try reference(.string(try readStringBody()))
        case Tag.guid:
            _ = try readByte()
            let value = try readUntil(Tag.closeBrace)
            return try reference(.string(value))
        case Tag.bytes:
            return try reference(.bytes(try readBytesBody()))
        case Tag.list:
            return try readList()
        case Tag.map:
            return try readMap()
        case Tag.classDefinition:
            try readClassDefinition()
            return try readValue()
        case Tag.object:
            return try readObject()
        case Tag.ref:
            let index = Int(try readUntil(Tag.semicolon)) ?? -1
            guard references.indices.contains(index) else { throw HproseError.malformedResponse }
            return references[index]
        default:
            throw HproseError.malformedResponse
        }
    }

    private mutating func reference(_ value: HproseValue) throws -> HproseValue {
        references.append(value)
        return value
    }

    private mutating func readUTF8Character() throws -> String {
        let first = try readByte()
        let extra = first < 0xC0 ? 0 : first < 0xE0 ? 1 : first < 0xF0 ? 2 : 3
        var scalarBytes = [first]
        for _ in 0..<extra { scalarBytes.append(try readByte()) }
        return String(decoding: scalarBytes, as: UTF8.self)
    }

    /// The declared count is UTF-16 code units, so the bytes are consumed one
    /// character at a time rather than by a byte length that is not on the wire.
    private mutating func readStringBody() throws -> String {
        var declared = 0
        var byte = try readByte()
        while byte != Tag.quote {
            declared = declared * 10 + Int(byte - 0x30)
            byte = try readByte()
        }
        var text = ""
        var units = 0
        while units < declared {
            // Sealed file replies are mostly long ASCII/base64 runs. Decode
            // those together instead of allocating a String for every byte;
            // each ASCII byte is exactly one UTF-16 code unit on the wire.
            let start = offset
            while units < declared, offset < bytes.count, bytes[offset] < 0x80 {
                offset += 1
                units += 1
            }
            if offset > start { text += String(decoding: bytes[start..<offset], as: UTF8.self) }
            if units == declared { break }
            let character = try readUTF8Character()
            text += character
            units += character.utf16.count
        }
        guard try readByte() == Tag.quote else { throw HproseError.malformedResponse }
        return text
    }

    private mutating func readBytesBody() throws -> Data {
        var count = 0
        var byte = try readByte()
        while byte != Tag.quote {
            count = count * 10 + Int(byte - 0x30)
            byte = try readByte()
        }
        guard offset + count <= bytes.count else { throw HproseError.malformedResponse }
        let data = Data(bytes[offset..<(offset + count)])
        offset += count
        guard try readByte() == Tag.quote else { throw HproseError.malformedResponse }
        return data
    }

    private mutating func readCount(_ opener: UInt8) throws -> Int {
        var count = 0
        var byte = try readByte()
        while byte != opener {
            count = count * 10 + Int(byte - 0x30)
            byte = try readByte()
        }
        return count
    }

    private mutating func readList() throws -> HproseValue {
        let count = try readCount(Tag.openBrace)
        // Registered before the elements are read, because an element may refer
        // back to the list that contains it.
        let slot = references.count
        references.append(.null)
        var items: [HproseValue] = []
        items.reserveCapacity(count)
        for _ in 0..<count { items.append(try readValue()) }
        guard try readByte() == Tag.closeBrace else { throw HproseError.malformedResponse }
        references[slot] = .list(items)
        return .list(items)
    }

    private mutating func readMap() throws -> HproseValue {
        let count = try readCount(Tag.openBrace)
        let slot = references.count
        references.append(.null)
        var fields: [String: HproseValue] = [:]
        for _ in 0..<count {
            let key = try readValue().stringValue ?? ""
            fields[key] = try readValue()
        }
        guard try readByte() == Tag.closeBrace else { throw HproseError.malformedResponse }
        references[slot] = .map(fields)
        return .map(fields)
    }

    /// A Go struct crosses as a class definition followed by objects that name
    /// it. Leither returns those from `GetVar` -- mimei info, for one -- so the
    /// reader has to understand them even though the MApp's own entries answer
    /// with plain maps.
    private mutating func readClassDefinition() throws {
        _ = try readStringBody()
        let count = try readCount(Tag.openBrace)
        var names: [String] = []
        for _ in 0..<count {
            names.append(try readValue().stringValue ?? "")
        }
        guard try readByte() == Tag.closeBrace else { throw HproseError.malformedResponse }
        classFields.append(names)
    }

    private mutating func readObject() throws -> HproseValue {
        let index = try readCount(Tag.openBrace)
        guard classFields.indices.contains(index) else { throw HproseError.malformedResponse }
        let names = classFields[index]
        let slot = references.count
        references.append(.null)
        var fields: [String: HproseValue] = [:]
        for name in names { fields[name] = try readValue() }
        guard try readByte() == Tag.closeBrace else { throw HproseError.malformedResponse }
        references[slot] = .map(fields)
        return .map(fields)
    }
}

private enum Tag {
    static let integer: UInt8 = 0x69, long: UInt8 = 0x6C, double: UInt8 = 0x64
    static let null: UInt8 = 0x6E, empty: UInt8 = 0x65
    static let trueTag: UInt8 = 0x74, falseTag: UInt8 = 0x66
    static let nan: UInt8 = 0x4E, infinity: UInt8 = 0x49
    static let date: UInt8 = 0x44, time: UInt8 = 0x54
    static let bytes: UInt8 = 0x62, utf8Char: UInt8 = 0x75, string: UInt8 = 0x73, guid: UInt8 = 0x67
    static let list: UInt8 = 0x61, map: UInt8 = 0x6D
    static let classDefinition: UInt8 = 0x63, object: UInt8 = 0x6F, ref: UInt8 = 0x72
    static let negative: UInt8 = 0x2D, semicolon: UInt8 = 0x3B
    static let openBrace: UInt8 = 0x7B, closeBrace: UInt8 = 0x7D, quote: UInt8 = 0x22
    static let call: UInt8 = 0x43, result: UInt8 = 0x52, error: UInt8 = 0x45, end: UInt8 = 0x7A
}
