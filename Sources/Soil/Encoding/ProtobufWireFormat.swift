import Foundation

/// The wire types of the protobuf encoding
enum ProtobufWireType: UInt8 {
    case varint = 0
    case fixed64 = 1
    case lengthDelimited = 2
    case startGroup = 3
    case endGroup = 4
    case fixed32 = 5
}

/// The key of a protobuf field, consisting of the field number and the wire type
struct ProtobufFieldTag {
    let field: UInt64
    let wireType: ProtobufWireType
}

/// The field numbers of the `value` oneof, identical in `PbValue` and `PbSample`
enum ProtobufValueField {
    static let integer: UInt64 = 2
    static let double: UInt64 = 3
    static let string: UInt64 = 4
    static let data: UInt64 = 5
    static let path: UInt64 = 6
    static let list: UInt64 = 7
    static let map: UInt64 = 8
    static let null: UInt64 = 9
}

/// The field number of the repeated element in `PbPath`, `PbList` and `PbMap`
private let elementField: UInt64 = 1

/// The field numbers of the key and value in a map entry
private let mapKeyField: UInt64 = 1
private let mapValueField: UInt64 = 2

/// The field numbers of `PbSample`, besides the value
private let sampleTimeField: UInt64 = 1

/// The field numbers of `PbTree`
private let treeSamplesField: UInt64 = 8
private let treeChildrenField: UInt64 = 9

// MARK: - Writing

/**
 Writes protobuf data back to front.

 Writing in reverse allows each length prefix to be written after the content of the nested message,
 when its size is known, without computing sizes in advance or moving bytes.
 The bytes are stored in reverse order, and must be prepended in the reverse order of the final data,
 i.e. the last field first, and the content of a field before its tag.
 */
struct ProtobufWriter {

    /// The written bytes, in reverse order
    private var reversedBytes: [UInt8] = []

    /// The encoded data
    var data: Data {
        Data(reversedBytes.reversed())
    }

    mutating func prepend(varint value: UInt64) {
        // The number of 7-bit groups, at least one
        let count = max(1, (UInt64.bitWidth - value.leadingZeroBitCount + 6) / 7)
        // Append the last byte first, which has no continuation bit
        reversedBytes.append(UInt8(truncatingIfNeeded: value >> (7 * (count - 1))))
        for index in stride(from: count - 2, through: 0, by: -1) {
            reversedBytes.append(UInt8(truncatingIfNeeded: value >> (7 * index)) & 0x7F | 0x80)
        }
    }

    mutating func prepend(tag field: UInt64, _ wireType: ProtobufWireType) {
        prepend(varint: field << 3 | UInt64(wireType.rawValue))
    }

    /// Prepend a 64-bit value in little endian byte order
    mutating func prepend(fixed64 value: UInt64) {
        // In reverse, the bytes are appended in big endian order
        withUnsafeBytes(of: value.bigEndian) { reversedBytes.append(contentsOf: $0) }
    }

    mutating func prepend<C: BidirectionalCollection>(bytes: C) where C.Element == UInt8 {
        reversedBytes.append(contentsOf: bytes.reversed())
    }

    /// The current position, used to prepend the length of a field with ``prependLengthPrefix(since:field:)``
    var position: Int {
        reversedBytes.count
    }

    /**
     Prepend the tag and length of a length-delimited field, after its content was prepended.
     - Parameter start: The ``position`` before the content was prepended
     - Parameter field: The field number
     */
    mutating func prependLengthPrefix(since start: Int, field: UInt64) {
        prepend(varint: UInt64(reversedBytes.count - start))
        prepend(tag: field, .lengthDelimited)
    }

    mutating func prepend(string: String, field: UInt64) {
        let start = position
        prepend(bytes: string.utf8)
        prependLengthPrefix(since: start, field: field)
    }

    /// Prepend a timestamp as a `double` field
    mutating func prepend(timestamp: Timestamp, field: UInt64) throws {
        let seconds = timestamp.timeIntervalSince1970
        guard seconds.isFinite else {
            throw nonFiniteTimestamp(timestamp)
        }
        prepend(fixed64: seconds.bitPattern)
        prepend(tag: field, .fixed64)
    }

    /// The error for a non-finite timestamp, separate from the recursive functions to keep their stack frames small
    private func nonFiniteTimestamp(_ timestamp: Timestamp) -> EncodingError {
        .invalidValue(timestamp, .init(codingPath: [], debugDescription: "Unable to encode non-finite timestamp \(timestamp.timeIntervalSince1970)"))
    }

    /// Prepend a value as the field of the `value` oneof (a serialized `PbValue`)
    mutating func prependTagged(_ value: Value) {
        switch value {
        case .null:
            prepend(varint: 0)
            prepend(tag: ProtobufValueField.null, .varint)
        case .integer:
            prependContent(of: value)
            prepend(tag: ProtobufValueField.integer, .varint)
        case .double:
            prependContent(of: value)
            prepend(tag: ProtobufValueField.double, .fixed64)
        case .string, .data, .path, .list, .map:
            let start = position
            prependContent(of: value)
            prependLengthPrefix(since: start, field: value.protobufField)
        }
    }

    /// Prepend the payload of the oneof field of a value, without tag and length
    mutating func prependContent(of value: Value) {
        switch value {
        case .null:
            break
        case .integer(let value):
            // ZigZag encoding (`sint64`)
            let value = Int64(value)
            prepend(varint: UInt64(bitPattern: (value << 1) ^ (value >> 63)))
        case .double(let value):
            prepend(fixed64: value.bitPattern)
        case .string(let value):
            prepend(bytes: value.utf8)
        case .data(let value):
            prepend(bytes: value)
        case .path(let path):
            prepend(path: path.components, field: elementField)
        case .list(let values):
            for element in values.reversed() {
                let start = position
                prependTagged(element)
                prependLengthPrefix(since: start, field: elementField)
            }
        case .map(let values):
            // Sort keys for a deterministic encoding (reversed, since the data is written back to front)
            for key in values.keys.sorted().reversed() {
                let entryStart = position
                let valueStart = position
                prependTagged(values[key]!)
                prependLengthPrefix(since: valueStart, field: mapValueField)
                prepend(string: key, field: mapKeyField)
                prependLengthPrefix(since: entryStart, field: elementField)
            }
        }
    }

    /// Prepend the components of a path as a repeated string field
    mutating func prepend(path components: [PathComponent], field: UInt64) {
        for component in components.reversed() {
            prepend(string: component, field: field)
        }
    }

    /// Prepend the fields of a `PbTree`
    mutating func prepend(tree: SampleTree) throws {
        // Sort names for a deterministic encoding (reversed, since the data is written back to front)
        for name in tree.children.keys.sorted().reversed() {
            let entryStart = position
            let valueStart = position
            try prepend(tree: tree.children[name]!)
            prependLengthPrefix(since: valueStart, field: mapValueField)
            prepend(string: name, field: mapKeyField)
            prependLengthPrefix(since: entryStart, field: treeChildrenField)
        }
        for sample in tree.samples.reversed() {
            let start = position
            prependTagged(sample.value)
            if let timestamp = sample.timestamp {
                try prepend(timestamp: timestamp, field: sampleTimeField)
            }
            prependLengthPrefix(since: start, field: treeSamplesField)
        }
    }
}

extension Value {

    /// The field number of the value in the `value` oneof
    fileprivate var protobufField: UInt64 {
        switch self {
        case .null: ProtobufValueField.null
        case .integer: ProtobufValueField.integer
        case .double: ProtobufValueField.double
        case .string: ProtobufValueField.string
        case .data: ProtobufValueField.data
        case .path: ProtobufValueField.path
        case .list: ProtobufValueField.list
        case .map: ProtobufValueField.map
        }
    }
}

// MARK: - Reading

/**
 Reads protobuf data.

 Nested messages are read by limiting the reader to the length of the nested message (see ``beginNested()``),
 so that the fields of the message are read until ``readTag()`` returns `nil`.
 */
struct ProtobufReader {

    /**
     The maximum nesting depth of trees, lists and maps, to prevent stack overflows on malicious input.

     Each level of a tree, list or map is two levels of protobuf messages (`PbTree` and the map entry, or `PbValue` and `PbList`).
     The limit therefore approximately corresponds to the default recursion limit of 100 message levels of the official protobuf libraries
     (e.g. for Java, Python and C++), so that this encoding doesn't accept messages that other implementations using these libraries can't decode.
     The correspondence is not exact, since protobuf libraries also count the message itself and `PbSample`.
     Groups in unknown fields also count as one level.
     */
    static let maximumDepth = 50

    private let bytes: UnsafeRawBufferPointer

    /// The position of the next byte to read
    private var offset = 0

    /// The end of the current (nested) message
    private var end: Int

    /// The current nesting depth
    private var depth = 0

    init(bytes: UnsafeRawBufferPointer) {
        self.bytes = bytes
        self.end = bytes.count
    }

    /// Indicate that all bytes of the current message have been read
    var isAtEnd: Bool {
        offset == end
    }

    func error(_ description: String) -> DecodingError {
        .dataCorrupted(.init(codingPath: [], debugDescription: "\(description) (at offset \(offset))"))
    }

    // MARK: Primitives

    /// Read the next field key, or return `nil` at the end of the current message
    mutating func readTag() throws -> ProtobufFieldTag? {
        guard offset < end else {
            return nil
        }
        let key = try readVarint()
        let field = key >> 3
        guard field > 0, field <= 0x1FFF_FFFF else {
            throw error("Invalid field number \(field)")
        }
        guard let wireType = ProtobufWireType(rawValue: UInt8(key & 0b111)) else {
            throw error("Invalid wire type \(key & 0b111)")
        }
        return ProtobufFieldTag(field: field, wireType: wireType)
    }

    private mutating func readByte() throws -> UInt8 {
        guard offset < end else {
            throw error("Unexpected end of data")
        }
        defer { offset += 1 }
        return bytes[offset]
    }

    private mutating func readBytes(_ count: Int) throws -> UnsafeRawBufferPointer {
        guard count <= end - offset else {
            throw error("Unexpected end of data")
        }
        defer { offset += count }
        return UnsafeRawBufferPointer(rebasing: bytes[offset..<offset + count])
    }

    mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        // A varint has at most 10 bytes, bits beyond 64 are discarded
        for shift in stride(from: UInt64(0), to: 70, by: 7) {
            let byte = try readByte()
            result |= UInt64(byte & 0x7F) << shift
            if byte < 0x80 {
                return result
            }
        }
        throw error("Varint exceeds 10 bytes")
    }

    /// Read a `sint64` varint
    mutating func readZigZag() throws -> Int64 {
        let raw = try readVarint()
        return Int64(bitPattern: (raw >> 1) ^ (0 &- (raw & 1)))
    }

    /// Read a 64-bit little endian value
    mutating func readFixed64() throws -> UInt64 {
        UInt64(littleEndian: try readBytes(MemoryLayout<UInt64>.size).loadUnaligned(as: UInt64.self))
    }

    mutating func readDouble() throws -> Double {
        Double(bitPattern: try readFixed64())
    }

    /// Read a timestamp from a `double`, rounded to whole microseconds (see ``Timestamp``)
    func timestamp(from seconds: Double) throws -> Timestamp {
        guard seconds.isFinite else {
            throw error("Invalid timestamp \(seconds)")
        }
        return Timestamp(roundingSecondsSince1970: seconds)
    }

    /// Read the length of a length-delimited field
    private mutating func readLength() throws -> Int {
        let length = try readVarint()
        guard length <= UInt64(end - offset) else {
            throw error("Invalid length \(length)")
        }
        return Int(length)
    }

    /// Read the content of a length-delimited field
    mutating func readLengthDelimited() throws -> UnsafeRawBufferPointer {
        try readBytes(try readLength())
    }

    /// Read all remaining bytes of the current message
    mutating func readRemaining() throws -> UnsafeRawBufferPointer {
        try readBytes(end - offset)
    }

    /// Read the range of a length-delimited field, without decoding the content
    mutating func readLengthDelimitedRange() throws -> Range<Int> {
        let length = try readLength()
        defer { offset += length }
        return offset..<offset + length
    }

    mutating func readString() throws -> String {
        try string(from: try readLengthDelimited())
    }

    /// Convert UTF-8 bytes to a string, rejecting invalid UTF-8
    func string(from raw: UnsafeRawBufferPointer) throws -> String {
        var iterator = raw.makeIterator()
        var decoder = UTF8()
        while true {
            switch decoder.decode(&iterator) {
            case .scalarValue:
                continue
            case .emptyInput:
                return String(decoding: raw, as: UTF8.self)
            case .error:
                throw error("Invalid UTF-8 string")
            }
        }
    }

    // MARK: Structure

    /**
     Limit the reader to the content of a length-delimited field.
     - Returns: The end of the outer message, which must be passed to ``endNested(_:)``
     */
    private mutating func beginNested() throws -> Int {
        let length = try readLength()
        let outerEnd = end
        end = offset + length
        return outerEnd
    }

    /// Restore the end of the outer message, after all fields of the nested message were read
    private mutating func endNested(_ outerEnd: Int) {
        end = outerEnd
    }

    /// Read a range of the data, which was previously obtained using ``readLengthDelimitedRange()``
    mutating func read<T>(in range: Range<Int>, _ body: (inout ProtobufReader) throws -> T) rethrows -> T {
        let (outerOffset, outerEnd) = (offset, end)
        (offset, end) = (range.lowerBound, range.upperBound)
        let result = try body(&self)
        (offset, end) = (outerOffset, outerEnd)
        return result
    }

    /// Increase the nesting depth, ensuring that the maximum depth is not exceeded
    private mutating func enterNested() throws {
        depth += 1
        guard depth <= Self.maximumDepth else {
            throw error("Maximum nesting depth exceeded")
        }
    }

    private mutating func leaveNested() {
        depth -= 1
    }

    /// Skip an unknown field
    mutating func skip(_ tag: ProtobufFieldTag) throws {
        switch tag.wireType {
        case .varint:
            _ = try readVarint()
        case .fixed64:
            _ = try readBytes(8)
        case .lengthDelimited:
            _ = try readLengthDelimited()
        case .fixed32:
            _ = try readBytes(4)
        case .startGroup:
            try skipGroup(tag.field)
        case .endGroup:
            throw error("Unexpected end of group \(tag.field)")
        }
    }

    /// Skip the fields of a (deprecated) group, up to the matching end tag
    private mutating func skipGroup(_ field: UInt64) throws {
        try enterNested()
        while let tag = try readTag() {
            if tag.wireType == .endGroup {
                guard tag.field == field else {
                    throw error("Mismatched end of group \(tag.field), expected \(field)")
                }
                leaveNested()
                return
            }
            try skip(tag)
        }
        throw error("Missing end of group \(field)")
    }

    // MARK: Values

    /**
     Read a field of the `value` oneof, which is shared by `PbValue` and `PbSample`.

     Repeated occurrences of the same message field (path, list, map) are merged, as specified by protobuf.
     Any other field of the oneof replaces the current value.
     - Parameter tag: The tag of the field
     - Parameter value: The current value, which is updated
     - Returns: `false`, if the field is not part of the oneof, and was not read
     */
    mutating func readValueField(_ tag: ProtobufFieldTag, into value: inout Value?) throws -> Bool {
        switch (tag.field, tag.wireType) {
        case (ProtobufValueField.integer, .varint):
            value = .integer(Int(truncatingIfNeeded: try readZigZag()))
        case (ProtobufValueField.double, .fixed64):
            value = .double(try readDouble())
        case (ProtobufValueField.string, .lengthDelimited):
            value = .string(try readString())
        case (ProtobufValueField.data, .lengthDelimited):
            value = .data(Data(try readLengthDelimited()))
        case (ProtobufValueField.path, .lengthDelimited):
            try readPath(merging: &value)
        case (ProtobufValueField.list, .lengthDelimited):
            try readList(merging: &value, isNested: true)
        case (ProtobufValueField.map, .lengthDelimited):
            try readMap(merging: &value, isNested: true)
        case (ProtobufValueField.null, .varint):
            // Unknown enum values are treated as `NULL_VALUE`, since the oneof field is set
            _ = try readVarint()
            value = .null
        default:
            return false
        }
        return true
    }

    /// The error for a value without a known type, separate from the recursive functions to keep their stack frames small
    func missingValue() -> DecodingError {
        error("Missing or unknown value type")
    }

    /// Read the content of the oneof field of a value with a known type, up to the end of the current message
    mutating func readContent(as type: ValueType) throws -> Value {
        switch type {
        case .null:
            return .null
        case .integer:
            return .integer(Int(truncatingIfNeeded: try readZigZag()))
        case .double:
            return .double(try readDouble())
        case .string:
            return .string(try string(from: try readRemaining()))
        case .data:
            return .data(Data(try readRemaining()))
        case .path:
            var components: [PathComponent] = []
            try readPath(into: &components)
            return .path(Path(components))
        case .list:
            var value: Value?
            try readList(merging: &value, isNested: false)
            return value ?? .list([])
        case .map:
            var value: Value?
            try readMap(merging: &value, isNested: false)
            return value ?? .map([:])
        }
    }

    /// Read a length-delimited `PbPath`, merging it into the current value if it is also a path
    private mutating func readPath(merging value: inout Value?) throws {
        var components = value?.pathValue?.components ?? []
        value = nil // Release the old value to prevent a copy
        let outerEnd = try beginNested()
        try readPath(into: &components)
        endNested(outerEnd)
        value = .path(Path(components))
    }

    /// Read the fields of a `PbPath`, or the path of a message
    mutating func readPath(into components: inout [PathComponent]) throws {
        while let tag = try readTag() {
            guard tag.field == elementField, tag.wireType == .lengthDelimited else {
                try skip(tag)
                continue
            }
            components.append(try readString())
        }
    }

    /**
     Read the fields of a `PbList`, merging them into the current value if it is also a list.

     The functions for lists and maps contain the nesting, so that the recursion uses as few stack frames as possible.
     - Parameter value: The current value, which is replaced by the list
     - Parameter isNested: `true`, if the list is a length-delimited field, or `false` if it extends to the end of the current message
     */
    private mutating func readList(merging value: inout Value?, isNested: Bool) throws {
        var elements = value?.listValue ?? []
        value = nil // Release the old value to prevent a copy
        let listEnd = isNested ? try beginNested() : nil
        try enterNested()
        while let tag = try readTag() {
            guard tag.field == elementField, tag.wireType == .lengthDelimited else {
                try skip(tag)
                continue
            }
            let outerEnd = try beginNested()
            var element: Value?
            // The fields are read here instead of in a separate function, to save a stack frame per nesting level
            while let tag = try readTag() {
                if try !readValueField(tag, into: &element) {
                    try skip(tag)
                }
            }
            guard let element else {
                throw missingValue()
            }
            elements.append(element)
            endNested(outerEnd)
        }
        leaveNested()
        if let listEnd {
            endNested(listEnd)
        }
        value = .list(elements)
    }

    /// Read the fields of a `PbMap`, merging them into the current value if it is also a map (see ``readList(merging:isNested:)``)
    private mutating func readMap(merging value: inout Value?, isNested: Bool) throws {
        var entries = value?.mapValue ?? [:]
        value = nil // Release the old value to prevent a copy
        let mapEnd = isNested ? try beginNested() : nil
        try enterNested()
        while let tag = try readTag() {
            guard tag.field == elementField, tag.wireType == .lengthDelimited else {
                try skip(tag)
                continue
            }
            let outerEnd = try beginNested()
            var key = ""
            var entryValue: Value?
            while let tag = try readTag() {
                switch (tag.field, tag.wireType) {
                case (mapKeyField, .lengthDelimited):
                    key = try readString()
                case (mapValueField, .lengthDelimited):
                    // Repeated occurrences of the value are merged
                    let valueEnd = try beginNested()
                    while let tag = try readTag() {
                        if try !readValueField(tag, into: &entryValue) {
                            try skip(tag)
                        }
                    }
                    endNested(valueEnd)
                default:
                    try skip(tag)
                }
            }
            endNested(outerEnd)
            guard let entryValue else {
                throw missingValue()
            }
            // Duplicate (or canonically equivalent) keys: The last entry is used
            entries[key] = entryValue
        }
        leaveNested()
        if let mapEnd {
            endNested(mapEnd)
        }
        value = .map(entries)
    }

    // MARK: Trees

    /// Read the fields of a `PbTree`, merging them into an existing tree
    mutating func readTree(into tree: inout SampleTree) throws {
        try enterNested()
        while let tag = try readTag() {
            switch (tag.field, tag.wireType) {
            case (treeSamplesField, .lengthDelimited):
                let outerEnd = try beginNested()
                tree.samples.append(try readSample())
                endNested(outerEnd)
            case (treeChildrenField, .lengthDelimited):
                let outerEnd = try beginNested()
                var name = ""
                var child = SampleTree()
                while let tag = try readTag() {
                    switch (tag.field, tag.wireType) {
                    case (mapKeyField, .lengthDelimited):
                        name = try readString()
                    case (mapValueField, .lengthDelimited):
                        // Repeated occurrences of the value are merged
                        let childEnd = try beginNested()
                        try readTree(into: &child)
                        endNested(childEnd)
                    default:
                        try skip(tag)
                    }
                }
                endNested(outerEnd)
                // Duplicate (or canonically equivalent) names: The last child is used
                tree.children[name] = child
            default:
                try skip(tag)
            }
        }
        leaveNested()
    }

    /// Read the fields of a `PbSample`
    private mutating func readSample() throws -> Sample {
        var time: Double?
        var value: Value?
        while let tag = try readTag() {
            if tag.field == sampleTimeField, tag.wireType == .fixed64 {
                time = try readDouble()
            } else if try !readValueField(tag, into: &value) {
                try skip(tag)
            }
        }
        guard let value else {
            throw missingValue()
        }
        return Sample(value: value, timestamp: try time.map(timestamp(from:)))
    }
}
