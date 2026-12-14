import Foundation

/**
 An encoding that represents messages using Google Protocol Buffers.

 Messages are encoded as `soil.PbMessage`, as defined in the
 [SOIL protobuf encoding](https://github.com/DLR-RB/soil-documentation/blob/main/Docs/Encodings/protobuf/Protobuf.md).
 The wire format is implemented directly, so no protobuf library or generated code is required,
 and the data is compatible with any protobuf implementation using `soil.proto`.

 ### Implementation details

 The specification leaves some behaviour to the implementation. This encoding behaves as follows:

 - **Timestamps:** Decoded timestamps are rounded to whole microseconds,
   so that the timestamps of this component survive an encoding round trip (see ``Timestamp``).
   Timestamps of other components with a higher precision are therefore rounded, and `-0` becomes `0`.
 - **Equivalent strings:** Child names and map keys are compared using Unicode canonical equivalence.
   Equivalent names with different bytes are treated as duplicates, and the last entry is used.
 - **Strings:** Messages containing invalid UTF-8 are rejected.
 - **Duplicate fields:** Duplicate scalar fields use the last occurrence.
   Duplicate message fields (`data`, and the path, list or map of a value) are merged, as specified by protobuf.
 - **Deterministic encoding:** Fields are written in the order of their field numbers,
   children and map entries are sorted by name (using the ordering of `String`), and varints use the shortest form.
   Samples are not sorted, and are written in the order of the tree.
   The `type` is omitted for data messages, and the `data` field is always written for data messages, even if the tree is empty.
 - **Nesting:** Trees, lists and maps share one nesting counter, where the root tree counts as the first level.
   Messages with more than 50 levels are rejected.
   This is approximately the default recursion limit of 100 messages of the official protobuf libraries,
   since each level of a tree consists of two protobuf messages (`PbTree` and the map entry of the child).
 - **Integers:** Negative counts and depths are encoded as zero, and decoded counts and depths are clamped to `Int.max`.
   Ids and integer values are converted to `Int` by truncation, which only affects platforms where `Int` has less than 64 bits.
 - **Null values:** A `null` field with an unknown enum value is decoded as `null`.
 */
public final class ProtobufMessageEncoding: Sendable {

    /// Create a protobuf encoding layer.
    public init() {

    }
}

extension ProtobufMessageEncoding: MessageEncoding {

    /**
     Convert a message to binary data for transmission.
     - Parameter message: The message to encode
     - Returns: The binary data of the encoded message
     - Throws: `EncodingError.invalidValue`, if a timestamp is not finite
     */
    public func encode(_ message: Message) throws -> Data {
        var writer = ProtobufWriter()
        try writer.prepend(message)
        return writer.data
    }

    /**
     Extract a message from binary data.
     - Parameter data: The encoded message
     - Returns: The decoded message
     - Throws: `DecodingError.dataCorrupted`, if the data is not a valid message
     */
    public func decode(_ data: Data) throws -> Message {
        try data.withUnsafeBytes { bytes in
            var reader = ProtobufReader(bytes: bytes)
            return try reader.readMessage()
        }
    }
}

extension MessageType {

    /// The value of `PbMessageType`
    var protobufCode: UInt64 {
        switch self {
        case .data: 0
        case .request: 1
        case .deletionRequest: 2
        case .subscriptionInclusion: 3
        case .subscriptionExclusion: 4
        case .subscriptionDeletion: 5
        }
    }

    init?(protobufCode: UInt64) {
        switch protobufCode {
        case 0: self = .data
        case 1: self = .request
        case 2: self = .deletionRequest
        case 3: self = .subscriptionInclusion
        case 4: self = .subscriptionExclusion
        case 5: self = .subscriptionDeletion
        default: return nil
        }
    }
}

/// The field numbers of `PbMessage`
private enum MessageField {
    static let type: UInt64 = 1
    static let path: UInt64 = 2
    static let startTime: UInt64 = 3
    static let endTime: UInt64 = 4
    static let count: UInt64 = 5
    static let depth: UInt64 = 6
    static let id: UInt64 = 7
    static let data: UInt64 = 8
}

// MARK: Encoding

extension ProtobufWriter {

    /// Write a message, with the fields in reverse order (see ``ProtobufWriter``)
    fileprivate mutating func prepend(_ message: Message) throws {
        // Only data messages contain data
        if message.type == .data {
            let start = position
            try prepend(tree: message.data)
            prependLengthPrefix(since: start, field: MessageField.data)
        }
        if let id = message.id {
            prepend(varint: UInt64(bitPattern: Int64(id)))
            prepend(tag: MessageField.id, .varint)
        }
        // Negative values are treated as zero
        if let depth = message.depth {
            prepend(varint: UInt64(max(0, depth)))
            prepend(tag: MessageField.depth, .varint)
        }
        if let count = message.count {
            prepend(varint: UInt64(max(0, count)))
            prepend(tag: MessageField.count, .varint)
        }
        if let end = message.end {
            try prepend(timestamp: end, field: MessageField.endTime)
        }
        if let time = message.time {
            try prepend(timestamp: time, field: MessageField.startTime)
        }
        prepend(path: message.path.components, field: MessageField.path)
        // The enum has implicit presence, so the default value (data) is not written
        let type = message.type.protobufCode
        if type != 0 {
            prepend(varint: type)
            prepend(tag: MessageField.type, .varint)
        }
    }
}

// MARK: Decoding

extension ProtobufReader {

    fileprivate mutating func readMessage() throws -> Message {
        var typeCode: UInt64 = 0
        var path: [PathComponent] = []
        var time: Double?
        var end: Double?
        var count: UInt64?
        var depth: UInt64?
        var id: UInt64?
        // The data is only decoded for data messages, once the type is known
        var dataRanges: [Range<Int>] = []

        while let tag = try readTag() {
            switch (tag.field, tag.wireType) {
            case (MessageField.type, .varint):
                // Enums are `int32`, so the upper bits are discarded
                typeCode = UInt64(UInt32(truncatingIfNeeded: try readVarint()))
            case (MessageField.path, .lengthDelimited):
                path.append(try readString())
            case (MessageField.startTime, .fixed64):
                time = try readDouble()
            case (MessageField.endTime, .fixed64):
                end = try readDouble()
            case (MessageField.count, .varint):
                count = try readVarint()
            case (MessageField.depth, .varint):
                depth = try readVarint()
            case (MessageField.id, .varint):
                id = try readVarint()
            case (MessageField.data, .lengthDelimited):
                dataRanges.append(try readLengthDelimitedRange())
            default:
                try skip(tag)
            }
        }
        guard let type = MessageType(protobufCode: typeCode) else {
            throw error("Unknown message type \(Int32(truncatingIfNeeded: typeCode))")
        }
        var data = SampleTree()
        if type == .data {
            // Repeated occurrences of the data are merged
            for range in dataRanges {
                try read(in: range) { try $0.readTree(into: &data) }
            }
        }
        return Message(
            type: type,
            path: Path(path),
            time: try time.map(timestamp(from:)),
            data: data,
            count: count.map { Int(clamping: $0) },
            depth: depth.map { Int(clamping: $0) },
            end: try end.map(timestamp(from:)),
            id: id.map { Int(truncatingIfNeeded: Int64(bitPattern: $0)) }
        )
    }
}
